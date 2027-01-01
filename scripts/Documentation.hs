{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Monad (forM, forM_, unless, when)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString as Bytes
import qualified Data.ByteString.Lazy as Lazy
import Data.Char (isAlphaNum)
import Data.List (sort)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust)
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Text.Encoding as UTF8
import qualified Data.Text.IO as TextIO
import GHC.IO.Encoding (setLocaleEncoding)
import System.Directory (copyFile, doesFileExist, withCurrentDirectory)
import System.Environment (getArgs)
import System.Exit (die)
import System.FilePath ((</>))
import System.IO (utf8)
import System.IO.Temp (withTempDirectory)
import System.Process (callProcess, readProcess)
import qualified Text.XML as XML

main :: IO ()
main = do
  setLocaleEncoding utf8
  args <- getArgs
  case args of
    ["--coverage-policy"] -> Lazy.putStr (encode coveragePolicy <> "\n")
    [checker, out, cabalDocs, stackDocs] -> do
      mapM_ (checkDocs checker out) [cabalDocs, stackDocs]
      checkGuide out (cabalDocs </> "GUIDE.md")
    _ -> die "Usage: Documentation.hs --coverage-policy | HADDOCK_BUNDLES OUTPUT CABAL_DOCS STACK_DOCS"

publicModules :: [Text.Text]
publicModules = ["Account", "Assets", "Clock", "Decimal", "OrderLifecycle", "Orders", "Positions", "Read", "TradeUpdates"]

coveragePolicy :: Value
coveragePolicy = object
  [ "pairedPrefix" .= ("alpaca-trading-" :: Text.Text)
  , "packages" .= [object
      [ "name" .= ("alpaca-trading-api" :: Text.Text)
      , "publicModules" .= map ("Alpaca.Trading." <>) publicModules
      , "pathsPage" .= ("" :: Text.Text)
      , "privateLink" .= object
          [ "file" .= ("" :: Text.Text), "page" .= ("" :: Text.Text)
          , "requiredLink" .= ("" :: Text.Text), "oldTarget" .= ("" :: Text.Text)
          ]
      , "crossLinks" .= ([] :: [Value])
      ]]
  , "requiredAssets" .= ([] :: [Text.Text])
  , "baseMethods" .= object []
  ]

checkDocs :: FilePath -> FilePath -> FilePath -> IO ()
checkDocs checker out root = do
  hoogle <- Text.lines . Text.replace "\r\n" "\n" <$> TextIO.readFile (root </> "alpaca-trading-api.txt")
  let modules = [name | line <- hoogle, Just name <- [Text.stripPrefix "module Alpaca.Trading." line]]
      signatures = [entry | line <- hoogle, Just entry <- [readSignature line]]
      expected = Map.fromList signatures
  require (sort modules == publicModules) (root ++ ": wrong Hoogle modules")
  require (length signatures == 268 && Map.size expected == 268)
    (root ++ ": expected 268 distinct Hoogle signatures")
  withTempDirectory out "doc-links-" $ \stage -> do
    -- Check the packaged pages in a separate tree. The raw Haddock outputs
    -- link to the source license, so stage that file beside the guides.
    callProcess "cp" ["-R", root </> ".", stage]
    copyFile "LICENSE" (stage </> "LICENSE")
    exports <- Set.unions <$> traverse (checkPage expected root stage) publicModules
    require (exports == Map.keysSet expected) (root ++ ": HTML export drift")
    forM_ ["README.md", "GUIDE.md", "CHANGELOG.md", "FIXTURES.md"] $ \name -> do
      original <- Bytes.readFile name
      packaged <- Bytes.readFile (root </> name)
      require (original == packaged) (root ++ ": documentation mismatch for " ++ name)
    callProcess checker ["check-markdown", stage]
  let written = zipWith signatureProbe [0 :: Int ..] signatures
      imports = ["module Signatures where", "import Prelude hiding (until)",
                 "import Data.Text (Text)", "import Data.ByteString (ByteString)",
                 "import Data.Time (UTCTime)", "import Data.Word (Word64)"]
                ++ map ("import Alpaca.Trading." <>) publicModules
  TextIO.writeFile (out </> "Signatures.hs") (Text.unlines (imports ++ written))
  withCurrentDirectory out $
    callProcess "ghc" (compilerArgs out ++ ["-fno-code", "Signatures.hs"])
  putStrLn ("PASS 268 signatures and public anchors in " ++ root)

readSignature :: Text.Text -> Maybe (Text.Text, Text.Text)
readSignature line = do
  let (raw, annotation) = Text.breakOn " :: " line
      withoutOpening = fromMaybe raw (Text.stripPrefix "[" raw)
      name = fromMaybe withoutOpening (Text.stripSuffix "]" withoutOpening)
  signature <- Text.stripPrefix " :: " annotation
  if validIdentifier name then Just (name, signature) else Nothing

validIdentifier :: Text.Text -> Bool
validIdentifier name =
  not (Text.null name) && Text.all (\char -> isAlphaNum char || char == '_') name

signatureProbe :: Int -> (Text.Text, Text.Text) -> Text.Text
signatureProbe index (name, signature) =
  let binding = "check" <> Text.pack (show index)
  in binding <> " :: " <> signature <> "\n" <> binding <> " = " <> name

checkPage :: Map.Map Text.Text Text.Text -> FilePath -> FilePath -> Text.Text -> IO (Set.Set Text.Text)
checkPage expected root stage name = do
  let page = "Alpaca-Trading-" ++ Text.unpack name ++ ".html"
  source <- TextIO.readFile (root </> page)
  let input = Lazy.fromStrict (UTF8.encodeUtf8 (Text.replace "&nbsp;" " " source))
  doc <- either (fail . ((page ++ ": ") ++) . show) pure (XML.parseLBS XML.def input)
  let elements = descendants (XML.documentRoot doc)
  forM_ elements $ \element ->
    when (attribute "class" element == "src" && any (isJust . definition) (children element)) $
      checkDeclaration expected page element
  links <- concat <$> forM elements (localLink root page)
  -- The shared tool accepts a Markdown link source. Project the legacy
  -- HTML link scope onto a page beside the original HTML and assets.
  TextIO.writeFile (stage </> ("links-" ++ Text.unpack name ++ ".md"))
    (Text.unlines (map markdownLink links))
  pure (Set.fromList [symbol | element <- elements, Just symbol <- [definition element]])

checkDeclaration :: Map.Map Text.Text Text.Text -> FilePath -> XML.Element -> IO ()
checkDeclaration expected page element = do
  let declaration = fst (Text.breakOn " Source" (elementText element))
      (name, suffix) = Text.breakOn " :: " declaration
  forM_ (Text.stripPrefix " :: " suffix) $ \signature -> do
    let rendered = Map.findWithDefault "" name expected
        wanted = if localName element == "dfn"
                   then Text.drop 4 (snd (Text.breakOn " -> " rendered))
                   else rendered
    require (wanted == signature) (page ++ ": HTML signature mismatch for " ++ Text.unpack declaration)

localLink :: FilePath -> FilePath -> XML.Element -> IO [Text.Text]
localLink root page element
  | Text.null url || any (`Text.isPrefixOf` url) ["/", "http:", "https:", "../", "#"] = pure []
  | otherwise = do
      exists <- doesFileExist (root </> Text.unpack file)
      require exists (page ++ ": missing Haddock file " ++ Text.unpack file)
      pure [if "Alpaca-Trading-" `Text.isPrefixOf` file then url else file]
  where
    href = attribute "href" element
    url = if Text.null href then attribute "src" element else href
    file = fst (Text.breakOn "#" url)

markdownLink :: Text.Text -> Text.Text
markdownLink url = "<a href=\"" <> Text.concatMap escape url <> "\">Haddock reference</a>"
  where
    escape '&' = "&amp;"
    escape '"' = "&quot;"
    escape '<' = "&lt;"
    escape '>' = "&gt;"
    escape char = Text.singleton char

definition :: XML.Element -> Maybe Text.Text
definition element
  | localName element == "a" && attribute "class" element == "def" =
      Text.stripPrefix "v:" (attribute "id" element)
  | otherwise = Nothing

localName :: XML.Element -> Text.Text
localName = XML.nameLocalName . XML.elementName

attribute :: Text.Text -> XML.Element -> Text.Text
attribute key = Map.findWithDefault "" (XML.Name key Nothing Nothing) . XML.elementAttributes

children :: XML.Element -> [XML.Element]
children element = [child | XML.NodeElement child <- XML.elementNodes element]

descendants :: XML.Element -> [XML.Element]
descendants element = element : concatMap descendants (children element)

elementText :: XML.Element -> Text.Text
elementText = foldMap nodeText . XML.elementNodes
  where
    nodeText (XML.NodeContent text) = text
    nodeText (XML.NodeElement element) = elementText element
    nodeText _ = ""

checkGuide :: FilePath -> FilePath -> IO ()
checkGuide out guide = do
  lines' <- Text.lines . Text.replace "\r\n" "\n" <$> TextIO.readFile guide
  case break (== "```haskell") lines' of
    (_, _ : rest) | (code, _ : trailing) <- break (== "```") rest
                  , "```haskell" `notElem` trailing ->
      TextIO.writeFile (out </> "Example.hs") (Text.unlines code)
    _ -> fail "Expected one complete Haskell example in the packaged guide"
  withCurrentDirectory out $
    callProcess "ghc" (compilerArgs out ++ ["-Werror", "-Wall", "Example.hs", "-o", "example"])
  output <- withCurrentDirectory (out </> "empty") (readProcess (out </> "example") [] "")
  require (output == "empty\n") "Guide example mismatch"
  putStrLn "PASS packaged guide example"

compilerArgs :: FilePath -> [String]
compilerArgs out =
  ["-i", "-no-user-package-db", "-package-db", out </> "package.db",
   "-package", "alpaca-trading-api", "-fforce-recomp"]

require :: Bool -> String -> IO ()
require ok message = unless ok (fail message)
