-- | US market clock from the four-field v2 contract.
module Alpaca.Trading.Clock (clock, Clock(..)) where

import Data.Aeson (withObject, parseJSON)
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
