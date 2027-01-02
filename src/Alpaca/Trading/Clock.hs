-- | The US v2 session flag and the v3 multi-market clock snapshots.
module Alpaca.Trading.Clock
  ( clock, Clock(..), marketClocks, MarketClock(..), Market(..)
  , ClockTimestamp, clockTimestamp, clockTimestampText ) where

import Data.Aeson (withObject, withText, parseJSON)
import Data.Char (isAsciiUpper, isDigit)
import Data.Foldable (traverse_)
import Data.Text (Text)
import qualified Data.Text as T
import Alpaca.Trading.Read (Token, Validation(..))
import Data.Time (UTCTime(..), Day, toModifiedJulianDay, timeToTimeOfDay, TimeOfDay(..))
import Alpaca.Trading.Internal
import Alpaca.Trading.Wire

-- | Server observations, normalized to UTC with picosecond precision.
data Clock = Clock -- ^ The three instants and reported session flag.
  { timestamp :: UTCTime -- ^ Server time at observation.
  , isOpen :: Bool -- ^ Reported session state.
  , nextOpen :: UTCTime -- ^ Next scheduled opening.
  , nextClose :: UTCTime -- ^ Next scheduled close.
  } deriving Eq

-- | GET @\/v2\/clock@ without consulting local wall time.
clock :: TradingRead Clock
clock = Get "/v2/clock" [] $ withObject "Clock" $ \o ->
  Clock <$> required o "timestamp" instant
        <*> required o "is_open" parseJSON
        <*> required o "next_open" instant
        <*> required o "next_close" instant

-- | The venue or banking calendar reported by the provider.
data Market = Market -- ^ Market metadata supplied with a clock.
  { marketAcronym :: Text -- ^ Provider acronym, which can differ from the requested alias.
  , marketName :: Text -- ^ Display name.
  , marketTimezone :: Text -- ^ Provider timezone label. No local timezone lookup is performed.
  , marketMic :: Maybe Text -- ^ Optional four-character market identifier code.
  , marketBic :: Maybe Text -- ^ Optional eleven-character business identifier code.
  } deriving Eq

-- | An RFC 3339 clock timestamp. Equality compares wire spellings.
-- The original offset, leap-second spelling and fractional digits survive.
newtype ClockTimestamp = ClockTimestamp Text deriving Eq

-- | Exact validated timestamp as returned or supplied.
clockTimestampText :: ClockTimestamp -> Text
clockTimestampText (ClockTimestamp raw) = raw

-- | Validate an explicitly zoned instant. Leap seconds must fall in the
-- last UTC minute of an announced positive leap-second day in the pinned
-- IANA table. Later insertions need a table update. Any number of
-- fractional digits is accepted.
clockTimestamp :: Text -> Either Validation ClockTimestamp
clockTimestamp raw = do
  let (whole, suffix) = T.splitAt 19 raw
      leap = T.takeEnd 2 whole == "60"
      seconds = if leap then T.take 17 whole <> "59" else whole
      -- The calendar check needs only the integral second. Check the
      -- fraction's grammar separately and retain its full text in raw.
      zone = case T.stripPrefix "." suffix of
        Nothing -> Just suffix
        Just part -> case T.span isDigit part of
          (digits, z) | not (T.null digits) -> Just z
          _ -> Nothing
      withZone z = case T.uncons z of
        Just (c, _) | c `elem` ("Zz+-" :: String) -> parseInstant (seconds <> z)
        _ -> Nothing
  case zone >>= withZone of
    Just t | not leap || leapMinute t -> Right (ClockTimestamp raw)
    _ -> Left InvalidTime
  where
    leapMinute (UTCTime day dt) =
      let TimeOfDay h m _ = timeToTimeOfDay dt
      in h == 23 && m == 59 && positiveLeapDay day

-- Positive leap-second dates in Modified Julian Days, from the IANA
-- tzdb leapseconds file updated 2026-07-06. See FIXTURES.md for the source.
positiveLeapDay :: Day -> Bool
positiveLeapDay day = toModifiedJulianDay day `elem`
  [ 41498, 41682, 42047, 42412, 42777, 43143, 43508
  , 43873, 44238, 44785, 45150, 45515, 46246, 47160
  , 47891, 48256, 48803, 49168, 49533, 50082, 50629
  , 51178, 53735, 54831, 56108, 57203, 57753 ]

-- | Clock for one market. All four timestamps retain their wire precision.
data MarketClock = MarketClock -- ^ One observation from the ordered clocks array.
  { clockMarket :: Market -- ^ Market described by this entry.
  , clockTime :: ClockTimestamp -- ^ Observation instant.
  , marketDay :: Bool -- ^ Whether the observed date is a market day, including closed phases.
  , marketOpenNext :: ClockTimestamp -- ^ Next scheduled opening reported by the provider.
  , marketCloseNext :: ClockTimestamp -- ^ Next scheduled closing, including shortened sessions.
  , marketPhase :: Token -- ^ closed, overnight, pre, core, lunch or post. Future spellings survive.
  , phaseUntil :: ClockTimestamp -- ^ End of the current phase.
  } deriving Eq

-- | Build GET @\/v3\/clock@. An empty list omits the markets filter.
-- Supply uppercase ASCII alphanumeric market codes in the desired query
-- order. Unknown well-formed codes are left for the server to resolve.
-- Omit the observation time to request the current clock, or pass an
-- RFC 3339 timestamp with an explicit zone and optional fractional
-- digits. Invalid filters or times fail before a request is built.
-- A successful response preserves array order and may be empty. Use the
-- returned market identity rather than assuming input and output positions
-- correspond. Extra fields are ignored after JSON validation. Invalid UTF-8,
-- duplicate object keys (including nested keys) or a malformed entry fail the response.
marketClocks :: [Text] -> Maybe Text -> Either Validation (TradingRead [MarketClock])
marketClocks markets at = do
  require InvalidFilter (all validCode markets)
  traverse_ clockTimestamp at
  pure (UniqueGet "/v3/clock" (csv "markets" markets ++ param "time" at) decodeClocks)
  where
    decodeClocks = withObject "Market clocks" $ \o -> required o "clocks" (array decodeClock)

validCode :: Text -> Bool
validCode code = not (T.null code) && T.all (\c -> isAsciiUpper c || isDigit c) code

fixedCode :: Int -> Decoder Text
fixedCode width = withText "market identifier" $ \code ->
  if validCode code && T.length code == width then pure code else fail "invalid market identifier"

decodeMarket :: Decoder Market
decodeMarket = withObject "Market" $ \o -> Market
  <$> required o "acronym" parseJSON
  <*> required o "name" parseJSON
  <*> required o "timezone" parseJSON
  <*> optional o "mic" (fixedCode 4)
  <*> optional o "bic" (fixedCode 11)

decodeClock :: Decoder MarketClock
decodeClock = withObject "Market clock" $ \o -> MarketClock
  <$> required o "market" decodeMarket
  <*> required o "timestamp" readTime
  <*> required o "is_market_day" parseJSON
  <*> required o "next_market_open" readTime
  <*> required o "next_market_close" readTime
  <*> required o "phase" (token ["closed", "overnight", "pre", "core", "lunch", "post"])
  <*> required o "phase_until" readTime
  where
    readTime = withText "clock timestamp" $ either (const (fail "invalid clock timestamp")) pure . clockTimestamp
