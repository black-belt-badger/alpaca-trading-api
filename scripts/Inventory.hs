module Main (main) where

import qualified Data.ByteString as Bytes
import Data.List (stripPrefix)
import System.Directory (doesPathExist, listDirectory)
import System.Exit (exitFailure)
import System.FilePath.Posix ((</>))
import System.IO
  ( IOMode(ReadMode), hGetContents', hSetEncoding, hSetNewlineMode
  , stderr, universalNewlineMode, utf8, withFile
  )
import System.Posix.Files (getSymbolicLinkStatus, isDirectory, isRegularFile)
import Verification.Archive.Inventory
  ( Expected(..), Member(..), compareInventory, parseSHA256, renderReport
  , sha256, validPath
  )

main :: IO ()
main = do
  ledger <- withFile "FIXTURES.md" ReadMode $ \handle -> do
    hSetEncoding handle utf8
    hSetNewlineMode handle universalNewlineMode
    hGetContents' handle
  let expected = [entry | Just entry <- map ledgerEntry (lines ledger)]
  checkout <- doesPathExist ".git"
  paths <- listDirectory "."
  members <- concat <$> traverse (observe checkout) (filter (`notElem` ignored) paths)
  case compareInventory expected members of
    [] -> putStrLn ("PASS " ++ show (length expected) ++ " source hashes")
    problems -> Bytes.hPut stderr (renderReport problems) >> exitFailure
  where
    ignored = [".git", ".stack-work", "dist-newstyle", "dist", ".gitignore", "FIXTURES.md"]

ledgerEntry :: String -> Maybe Expected
ledgerEntry line = do
  let (hex, rest) = splitAt 64 line
  digest <- parseSHA256 hex
  path <- stripPrefix "  " rest
  -- The Markdown ledger uses lowercase GNU sha256sum rows.
  if null path || show digest /= hex
    then Nothing
    else Just (Expected path digest Nothing)

observe :: Bool -> FilePath -> IO [Member]
observe checkout path
  | checkout && path == ".github/workflows/ci.yml" = pure []
  | not (validPath path) = pure [Unsupported path]
  | otherwise = do
      status <- getSymbolicLinkStatus path
      if isDirectory status
        then do
          children <- listDirectory path
          concat <$> traverse (observe checkout . (path </>)) children
        else if isRegularFile status
          then do
            bytes <- Bytes.readFile path
            pure [Regular path (sha256 bytes) False]
          else pure [Unsupported path]
