-- | Inspect a validated relative target and interpret a final response.
-- No HTTP parsing, transport, retries or credential handling.
module Alpaca.Trading.Read
  ( TradingRead, method, path, query, target, Validation(..)
  , Token(..), Presence(..), Outcome(..), Failure(..), Rates(..), decodeResponse
  ) where

import Data.Aeson (decodeStrict')
import Data.Aeson.Types (parseMaybe)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Char8 as B
import Data.Char (isDigit)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Word (Word64)
import Alpaca.Trading.StrictJSON (decodeUnique)
import Alpaca.Trading.Internal

-- | Safe reasons for rejecting input before a request exists.
data Validation
  = InvalidIdentifier -- ^ Invalid asset or position segment.
  | InvalidOrderId -- ^ Expected a hyphenated ASCII UUID.
  | InvalidClientId -- ^ Expected 1–128 nonblank, control-free characters.
  | InvalidFilter -- ^ Unsupported spelling or combination of filter choices.
  | InvalidSymbols -- ^ Invalid CSV member or noncompact currency pair.
  | InvalidLimit -- ^ Outside the inclusive range 1–500.
  | InvalidTime -- ^ Invalid UTC bound or non-increasing interval.
  | InvalidCursor -- ^ Blank, control-bearing or conflicting pagination input.
  deriving (Eq, Show)

-- | Inbound vocabulary. Neither constructor is an outbound filter.
data Token
  = Known Text -- ^ Exact member of this field's pinned vocabulary.
  | Unknown Text -- ^ Other spelling retained for forward compatibility.
  deriving Eq

-- | States of an optional key whose value may explicitly be null.
data Presence a
  = Missing -- ^ Key omitted.
  | ExplicitNull -- ^ Key supplied with JSON null.
  | Present a -- ^ Successfully decoded non-null value.
  deriving Eq

-- | The constant GET. There is no body.
method :: TradingRead a -> Text
method _ = "GET"

-- | Absolute path only, with dynamic segments already escaped.
path :: TradingRead a -> Text
path = readPath

-- | Ordered wire pairs. Values already contain escapes and CSV separators.
query :: TradingRead a -> [(Text, Text)]
query = readQuery

-- | Origin-form target ready for inspection. Never escape it a second time.
target :: TradingRead a -> Text
target r = path r <> case query r of
  [] -> ""
  qs -> "?" <> T.intercalate "&" [k <> "=" <> v | (k,v) <- qs]

-- | Optional nonnegative quota hints. Never use these hints to authorize a retry.
data Rates = Rates -- ^ Independent optional counts and reset time.
  { perMinute :: Maybe Word64 -- ^ Advertised requests per minute.
  , remaining :: Maybe Word64 -- ^ Remaining within the advertised limit.
  , resetEpoch :: Maybe Word64 -- ^ UNIX seconds for the next quota change.
  } deriving (Eq, Show)

-- | Redacted classification. Never includes a body, message or raw header.
data Failure
  = MalformedSuccess -- ^ 200 with invalid JSON or projection.
  | UnexpectedSuccess -- ^ A different 2xx, including empty and multi-status.
  | Redirect -- ^ Any 3xx. Do not follow.
  | Authentication -- ^ HTTP 401, authentication failed.
  | Forbidden -- ^ HTTP 403, access refused.
  | NotFound -- ^ 404, without implying why the resource was absent.
  | Throttled -- ^ HTTP 429. Stop even if hints are absent.
  | ClientFailure -- ^ Other 4xx.
  | ServerFailure -- ^ 5xx.
  | UnexpectedStatus -- ^ Outside 2xx through 5xx, including informational input.
  deriving (Eq, Show)

-- | Result for one supplied status. Rendering omits data and rate values.
data Outcome a
  = Success Rates a -- ^ Final 200, validated hints and complete projection.
  | Failure Int Failure Rates -- ^ Original status, safe category and hints on 429.
  deriving Eq

instance Show (Outcome a) where
  show (Success _ _) = "Success 200"
  show (Failure n reason _) = "Failure " ++ show n ++ " " ++ show reason

-- | Interpret a final numeric status, raw header pairs (preserve duplicates)
-- and strict JSON bytes. Never parse an error body. Invalid or conflicting
-- hints are dropped individually. Callers must bound the input before use.
decodeResponse :: TradingRead a -> Int -> [(ByteString, ByteString)] -> ByteString -> Outcome a
decodeResponse request status headers body
  | status == 200 = case parsed >>= parseMaybe (readValue request) of
      Just value -> hints `seq` Success hints value
      Nothing -> reject MalformedSuccess
  | status == 429 = hints `seq` Failure status Throttled hints
  | status == 401 = reject Authentication
  | status == 403 = reject Forbidden
  | status == 404 = reject NotFound
  | otherwise = reject $ case status `div` 100 of
      2 -> UnexpectedSuccess
      3 -> Redirect
      4 -> ClientFailure
      5 -> ServerFailure
      _ -> UnexpectedStatus
  where
    parsed = case request of
      Get{} -> decodeStrict' body
      UniqueGet{} -> either (const Nothing) Just (decodeUnique body)
    reject reason = Failure status reason (Rates Nothing Nothing Nothing)
    hints = rates headers

rates :: [(ByteString, ByteString)] -> Rates
rates headers = cap `seq` left `seq` reset `seq` Rates cap left reset
  where
    reset = hint "x-ratelimit-reset"
    cap = hint "x-ratelimit-limit"
    left = do
      n <- hint "x-ratelimit-remaining"
      if maybe True (n <=) cap then Just n else Nothing
    hint key = case [count v | (k,v) <- headers, B.map lower k == key] of
      Just n : ns | all (== Just n) ns -> Just n
      _ -> Nothing
    lower c | c >= 'A' && c <= 'Z' = toEnum (fromEnum c + 32)
            | otherwise = c
    count raw =
      let value = B.dropWhileEnd space (B.dropWhile space raw)
          space c = c == ' ' || c == '\t'
      in if B.null value || not (B.all isDigit value) then Nothing
         else B.foldl' accumulate (Just 0) value
    accumulate acc c = do
      n <- acc
      let d = fromIntegral (fromEnum c - fromEnum '0')
      if n > (maxBound - d) `div` 10 then Nothing else Just $! (n*10 + d)
