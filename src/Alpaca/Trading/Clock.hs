-- | The US v2 session flag and the v3 multi-market clock snapshots.
module Alpaca.Trading.Clock
  ( clock, Clock(..), marketClocks, MarketClock(..), Market(..) ) where

import Data.Aeson (withObject, withText, parseJSON)
import Data.Char (isAsciiUpper, isDigit)
import Data.Maybe (isJust)
import Data.Text (Text)
import qualified Data.Text as T
import Alpaca.Trading.Read (Token, Validation(..))
import Data.Time (UTCTime)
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

-- | Clock for one market. Times with explicit offsets are normalized to UTC.
data MarketClock = MarketClock -- ^ One observation from the ordered clocks array.
  { clockMarket :: Market -- ^ Market described by this entry.
  , clockTime :: UTCTime -- ^ Observation instant.
  , marketDay :: Bool -- ^ Whether the observed date is a market day, including closed phases.
  , marketOpenNext :: UTCTime -- ^ Next scheduled opening reported by the provider.
  , marketCloseNext :: UTCTime -- ^ Next scheduled closing, including shortened sessions.
  , marketPhase :: Token -- ^ closed, overnight, pre, core, lunch or post. Future spellings survive.
  , phaseUntil :: UTCTime -- ^ End of the current phase.
  } deriving Eq

-- | Build GET @\/v3\/clock@. An empty list omits the markets filter.
-- Supply uppercase ASCII alphanumeric market codes in the desired query
-- order. Unknown well-formed codes are left for the server to resolve.
-- Omit the observation time to request the current clock, or pass an
-- RFC 3339 timestamp with an explicit zone and at most twelve fractional
-- digits. Invalid filters or times fail before a request is built.
-- A successful response preserves array order and may be empty. Use the
-- returned market identity rather than assuming input and output positions
-- correspond. A malformed entry fails the response.
marketClocks :: [Text] -> Maybe Text -> Either Validation (TradingRead [MarketClock])
marketClocks markets at = do
  require InvalidFilter (all validCode markets)
  require InvalidTime (all (isJust . parseInstant) at)
  pure (Get "/v3/clock" (csv "markets" markets ++ param "time" at) decodeClocks)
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
  <*> required o "timestamp" instant
  <*> required o "is_market_day" parseJSON
  <*> required o "next_market_open" instant
  <*> required o "next_market_close" instant
  <*> required o "phase" (token ["closed", "overnight", "pre", "core", "lunch", "post"])
  <*> required o "phase_until" instant
