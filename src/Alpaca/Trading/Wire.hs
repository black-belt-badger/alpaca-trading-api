-- | Private validation, encoding and JSON field rules.
module Alpaca.Trading.Wire where

import Alpaca.Trading.Read (Presence(..), Token(..), Validation(..))
import Control.Monad (guard)
import Data.Aeson (Key, Object, Value(..), withArray, withText, (.:))
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser)
import qualified Data.ByteString as BS
import Data.Char (chr, isAlphaNum, isAscii, isDigit, isHexDigit)
import Data.Foldable (toList)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import Data.Time
import Alpaca.Trading.Decimal

type Decoder a = Value -> Parser a

require :: Validation -> Bool -> Either Validation ()
require failure ok = if ok then Right () else Left failure

-- Encode only dynamic values. Commas and static path punctuation are
-- supplied separately, never recovered by decoding input.
escape :: Text -> Text
escape = T.pack . concatMap (encodeByte . fromIntegral) . BS.unpack . encodeUtf8
  where
    encodeByte n
      | n < 128 && (isAlphaNum c || c `elem` ("-._~" :: String)) = [c]
      | otherwise = ['%', hex (n `div` 16), hex (n `mod` 16)]
      where c = chr n
    hex = T.index "0123456789ABCDEF"

identifier :: Text -> Either Validation Text
identifier t = do
  let parts = T.splitOn "/" t
      valid p = p `notElem` ["", ".", ".."] && T.all allowed p
      allowed c = isAscii c && (isAlphaNum c || c `elem` ("._-" :: String))
  require InvalidIdentifier (length parts <= 2 && all valid parts)
  pure (escape t)

param :: Text -> Maybe Text -> [(Text, Text)]
param k = maybe [] (\v -> [(k, escape v)])

csv :: Text -> [Text] -> [(Text, Text)]
csv _ [] = []
csv k vs = [(k, T.intercalate "," (map escape vs))]

assetClasses, exchanges, attributes, assetStatuses :: [Text]
assetClasses =
  [ "us_equity", "us_option", "crypto", "crypto_perp", "treasury", "event_contract"
  , "corporate", "global_equity", "us_index", "us_equity_chain", "ipo" ]
exchanges = ["AMEX","ARCA","BATS","NYSE","NASDAQ","NYSEARCA","OTC","TXSE","INDEX"]
attributes =
  [ "ptp_no_exception", "ptp_with_exception", "ipo", "has_options"
  , "options_late_close", "fractional_eh_enabled", "overnight_tradable", "overnight_halted" ]
assetStatuses = ["active", "inactive"]

exchange :: Decoder Token
exchange = token (exchanges ++ ["CRYPTO","ERSX","CRXL","ASCX","kalshi",""])

token :: [Text] -> Decoder Token
token vocabulary = withText "enum" $ \t ->
  if t `elem` vocabulary then pure (Known t)
  else if T.null t then fail "empty enum" else pure (Unknown t)

nonempty :: Decoder Text
nonempty = withText "string" $ \t ->
  if T.null t then fail "empty" else pure t

array :: Decoder a -> Decoder [a]
array parse = withArray "list" (traverse parse . toList)

required :: Object -> Key -> Decoder a -> Parser a
required obj k parse = obj .: k >>= parse

optional :: Object -> Key -> Decoder a -> Parser (Maybe a)
optional obj k parse = traverse parse (KM.lookup k obj)

nullable :: Decoder a -> Decoder (Maybe a)
nullable _ Null = pure Nothing
nullable parse v = Just <$> parse v

presence :: Object -> Key -> Decoder a -> Parser (Presence a)
presence obj k parse = case KM.lookup k obj of
  Nothing -> pure Missing
  Just Null -> pure ExplicitNull
  Just v -> Present <$> parse v

amount :: Decoder Decimal
amount = withText "decimal" (maybe (fail "decimal") pure . decimal)

validUUID :: Text -> Bool
validUUID t = map T.length (T.splitOn "-" t) == [8,4,4,4,12]
           && T.all (\c -> c == '-' || isHexDigit c) t

uuid :: Decoder Text
uuid = withText "uuid" $ \t -> if validUUID t then pure t else fail "uuid"

instant :: Decoder UTCTime
instant = withText "date-time" (maybe (fail "timestamp") pure . parseInstant)

-- Check the complete grammar before conversion. In particular, do not
-- let the time library truncate excess fractional digits or normalize
-- an invalid hour, date or offset.
parseInstant :: Text -> Maybe UTCTime
parseInstant input = do
  let (whole, suffix) = T.splitAt 19 input
      digits n t = T.length t == n && T.all isDigit t
      number = T.foldl' (\n c -> 10*n + fromEnum c - fromEnum '0') 0
      field i n = do
        let t = T.take n (T.drop i whole)
        guard (digits n t)
        pure (number t)
  guard (T.length whole == 19 && map (T.index whole) [4,7,13,16] == "--::"
         && T.index whole 10 `elem` ("Tt" :: String))
  y <- field 0 4
  m <- field 5 2
  d <- field 8 2
  day <- fromGregorianValid (fromIntegral y) m d
  h <- field 11 2
  mi <- field 14 2
  s <- field 17 2
  guard (h < 24 && mi < 60 && s < 60)
  (fraction, zone) <- case T.stripPrefix "." suffix of
    Nothing -> pure ("", suffix)
    Just rest -> do
      let (f, z) = T.span isDigit rest
      guard (not (T.null f) && T.length f <= 12)
      pure (f,z)
  offset <- case T.unpack zone of
    [z] | z == 'Z' || z == 'z' -> pure 0
    [sign,a,b,':',c,e] | sign `elem` ("+-" :: String) && all isDigit [a,b,c,e] -> do
      let hours = number (T.pack [a,b])
          minutes = number (T.pack [c,e])
      guard (hours < 24 && minutes < 60)
      pure ((if sign == '-' then negate else id) (hours*60 + minutes))
    _ -> Nothing
  let pico = T.foldl' (\n c -> n*10 + toInteger (fromEnum c - fromEnum '0'))
                      0 (T.justifyLeft 12 '0' fraction)
      seconds = (h*60 + mi - offset)*60 + s
  pure (addUTCTime (fromIntegral seconds) (UTCTime day (picosecondsToDiffTime pico)))
