-- | Current open holdings only. Values have no implicit USD conversion.
module Alpaca.Trading.Positions (positions, position, Position(..)) where

import Data.Aeson (withObject, parseJSON)
import Data.Text (Text)
import Alpaca.Trading.Decimal
import Alpaca.Trading.Internal (TradingRead(Get))
import Alpaca.Trading.Wire
import Alpaca.Trading.Read (Token, Validation)

-- | GET @\/v2\/positions@. An empty list is valid.
positions :: TradingRead [Position]
positions = Get "/v2/positions" [] (array parsePosition)

-- | GET @\/v2\/positions\/{symbol_or_asset_id}@. Pair support is unconfirmed.
position :: Text -> Either Validation (TradingRead Position)
position raw = do
  segment <- identifier raw
  pure (Get ("/v2/positions/" <> segment) [] parsePosition)

-- | Open position. All fields except available quantity are mandatory.
data Position = Position -- ^ Holding with valuation and availability.
  { positionAssetId :: Text -- ^ Asset UUID.
  , positionSymbol :: Text -- ^ Reported symbol.
  , positionExchange :: Token -- ^ ExchangeForPosition, possibly empty.
  , positionClass :: Token -- ^ Instrument class.
  , avgEntryPrice :: Decimal -- ^ Mean entry price.
  , positionQty :: Decimal -- ^ Held quantity.
  , positionSide :: Token -- ^ Long, short or an unfamiliar side.
  , marketValue :: Decimal -- ^ Current market value.
  , costBasis :: Decimal -- ^ Reported cost basis.
  , unrealizedPL :: Decimal -- ^ Unrealized profit or loss.
  , unrealizedPLPC :: Decimal -- ^ Relative unrealized return.
  , unrealizedIntradayPL :: Decimal -- ^ Intraday unrealized profit or loss.
  , unrealizedIntradayPLPC :: Decimal -- ^ Relative intraday return.
  , currentPrice :: Decimal -- ^ Current instrument price.
  , lastdayPrice :: Decimal -- ^ Prior closing price.
  , changeToday :: Decimal -- ^ Today's reported change.
  , assetMarginable :: Bool -- ^ Margin eligibility flag.
  , qtyAvailable :: Maybe Decimal -- ^ Available quantity when supplied.
  } deriving Eq

parsePosition :: Decoder Position
parsePosition = withObject "Position" $ \o ->
  Position <$> required o "asset_id" uuid
           <*> required o "symbol" parseJSON
           <*> required o "exchange" exchange
           <*> required o "asset_class" (token assetClasses)
           <*> required o "avg_entry_price" amount
           <*> required o "qty" amount
           <*> required o "side" (token ["long","short"])
           <*> required o "market_value" amount
           <*> required o "cost_basis" amount
           <*> required o "unrealized_pl" amount
           <*> required o "unrealized_plpc" amount
           <*> required o "unrealized_intraday_pl" amount
           <*> required o "unrealized_intraday_plpc" amount
           <*> required o "current_price" amount
           <*> required o "lastday_price" amount
           <*> required o "change_today" amount
           <*> required o "asset_marginable" parseJSON
           <*> optional o "qty_available" amount
