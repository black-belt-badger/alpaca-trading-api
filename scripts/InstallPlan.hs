{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Monad (forM, forM_, unless, void)
import Data.Aeson (eitherDecodeStrict', withObject, (.:), (.:?))
import Data.Aeson.Types (parseEither)
import qualified Data.ByteString as Bytes
import Data.List (isPrefixOf)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Distribution.InstalledPackageInfo (installedUnitId, parseInstalledPackageInfo)
import Distribution.Types.UnitId (unUnitId)
import System.Directory (getCurrentDirectory)
import System.Environment (getArgs)
import System.Exit (die)
import System.FilePath (isAbsolute, (</>))
import System.Posix.Files (getSymbolicLinkStatus, isRegularFile)
import Verification.Cabal.Origin (Expected(FromCheckout), verifyOrigin)
import Verification.Cabal.Plan
  ( Origin(PreExisting), Plan, UnitId, compilerAbi, compilerId, componentName
  , components, decodePlan, depends, origin, select, storeUnit, unitId, units
  )

main :: IO ()
main = do
  args <- getArgs
  case args of
    [out, version] -> registerDependencies out version
    _ -> die "Usage: InstallPlan.hs OUTPUT EXPECTED_VERSION"

registerDependencies :: FilePath -> String -> IO ()
registerDependencies out version = do
  root <- getCurrentDirectory
  raw <- Bytes.readFile (out </> "archive-plan.json")
  plan <- either fail pure (decodePlan raw)
  (library, component) <- either fail pure (select plan "alpaca-trading-api" "lib")
  void (verifyOrigin library version (FromCheckout root))
  requireLocalStyle raw (unitId library)
  store <- readStore plan (out </> "paths.json")
  selected <- either fail pure (libraryDependencies plan (depends component))
  -- Check all selected registrations before copying any into the new database.
  registrations <- forM (Set.toAscList selected) $ \ident -> do
    let name = ident ++ ".conf"
        path = store </> "package.db" </> name
    status <- getSymbolicLinkStatus path
    unless (isRegularFile status) (fail ("Expected regular registration: " ++ path))
    bytes <- Bytes.readFile path
    (_, info) <- either (fail . ((path ++ ": ") ++) . show) pure (parseInstalledPackageInfo bytes)
    unless (unUnitId (installedUnitId info) == ident) $
      fail ("Registration unit ID mismatch: " ++ path)
    pure (name, bytes)
  forM_ registrations $ \(name, bytes) -> Bytes.writeFile (out </> "package.db" </> name) bytes
  putStrLn ("Registered " ++ show (length registrations) ++ " selected library dependencies")

-- cabal-origin represents both local and inplace directory sources as Checkout.
-- The installed replay specifically expects the local library of the extracted package.
requireLocalStyle :: Bytes.ByteString -> UnitId -> IO ()
requireLocalStyle raw expected = do
  rows <- either fail pure (eitherDecodeStrict' raw >>= parseEither styles)
  unless ([style | (ident, style) <- rows, ident == expected] == [Just ("local" :: String)]) $
    fail ("Expected a local library unit: " ++ expected)
  where
    styles = withObject "plan" $ \plan ->
      plan .: "install-plan" >>= mapM (withObject "unit" $ \row ->
        (,) <$> row .: "id" <*> row .:? "style")

readStore :: Plan -> FilePath -> IO FilePath
readStore plan path = do
  raw <- Bytes.readFile path
  (compiler, abiTag, store) <- either fail pure (eitherDecodeStrict' raw >>= parseEither compilerPaths)
  unless (compiler == compilerId plan && abiTag == compilerId plan ++ "-" ++ compilerAbi plan) $
    fail "Cabal store compiler or ABI does not match the archive plan"
  unless (isAbsolute store) (fail "Expected an absolute Cabal store path")
  pure store
  where
    compilerPaths = withObject "Cabal paths" $ \paths ->
      paths .: "compiler" >>= withObject "compiler paths" (\compiler ->
        (,,) <$> compiler .: "id" <*> compiler .: "abi-tag" <*> compiler .: "store-path")

-- Cabal Simple uses the global package database for pre-existing units. Only
-- follow library edges of the selected library, without build tools or tests.
libraryDependencies :: Plan -> Set.Set UnitId -> Either String (Set.Set UnitId)
libraryDependencies plan direct = walk Set.empty (Set.toList direct)
  where
    walk seen [] = Right seen
    walk seen (key : rest)
      | Set.member key seen = walk seen rest
      | otherwise = case Map.lookup key (units plan) of
          Nothing -> Left ("Missing library dependency: " ++ key)
          Just unit
            | origin unit == PreExisting -> walk seen rest
            | not (storeUnit unit) -> Left ("Expected a store library dependency: " ++ key)
            | otherwise -> walk (Set.insert key seen) (children unit ++ rest)
    children unit = [key | component <- components unit, isLibrary (componentName component),
                          key <- Set.toList (depends component)]
    isLibrary name = name == "lib" || "lib:" `isPrefixOf` name
