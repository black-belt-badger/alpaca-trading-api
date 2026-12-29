-- | Asset directory and single-instrument lookup.
module Alpaca.Trading.Assets
  ( assets, asset, AssetFilters(..), noAssetFilters, Asset(..) ) where

import Data.Aeson (withObject, parseJSON)
import Data.Text (Text)
import Alpaca.Trading.Decimal
import Alpaca.Trading.Internal (TradingRead(Get))
import Alpaca.Trading.Wire
import Alpaca.Trading.Read (Token, Presence, Validation(..))

-- | Filter inputs, validated together by 'assets'. Lists use one CSV key.
data AssetFilters = AssetFilters -- ^ Status, class, exchanges and attributes, in wire order.
  { filterStatus :: Maybe Text -- ^ active or inactive. Omit for both.
  , filterClass :: Maybe Text -- ^ One AssetClass. Defaults to us_equity upstream.
  , filterExchanges :: [Text] -- ^ Equity or index venues. INDEX requires explicit us_index.
  , filterAttributes :: [Text] -- ^ Any-match AssetAttribute spellings.
  }

-- | Omit all filters, leaving provider defaults intact.
noAssetFilters :: AssetFilters
noAssetFilters = AssetFilters Nothing Nothing [] []

-- | GET @\/v2\/assets@ with validated choices in canonical order.
assets :: AssetFilters -> Either Validation (TradingRead [Asset])
assets f = do
  let venues = filterExchanges f
      cls = filterClass f
  require InvalidFilter $
    all (`elem` assetStatuses) (filterStatus f)
    && all (`elem` assetClasses) cls
    && all (`elem` exchanges) venues
    && (null venues || all (`elem` ["us_equity","us_index"]) cls)
    && ("INDEX" `notElem` venues || cls == Just "us_index")
    && all (`elem` attributes) (filterAttributes f)
  let pairs = param "status" (filterStatus f)
           ++ param "asset_class" cls
           ++ csv "exchange" venues
           ++ csv "attributes" (filterAttributes f)
  pure (Get "/v2/assets" pairs (array parseAsset))

-- | GET @\/v2\/assets\/{symbol_or_asset_id}@. A raw pair stays one segment.
asset :: Text -> Either Validation (TradingRead Asset)
asset raw = do
  segment <- identifier raw
  pure (Get ("/v2/assets/" <> segment) [] parseAsset)

-- | Asset projection. A directory match does not establish permission.
data Asset = Asset -- ^ Directory entry with identity, eligibility and trading increments.
  { assetId :: Text -- ^ Asset UUID.
  , assetClass :: Token -- ^ AssetClass as reported.
  , assetExchange :: Token -- ^ Exchange, including the empty spelling.
  , assetSymbol :: Text -- ^ Raw symbol, not a validated path.
  , assetName :: Text -- ^ Nonempty instrument name.
  , assetStatus :: Token -- ^ Active, inactive or a new status.
  , tradable :: Bool -- ^ Instrument can be traded according to the directory.
  , marginable :: Bool -- ^ Directory margin flag.
  , shortable :: Bool -- ^ Directory shorting flag.
  , fractionable :: Bool -- ^ Fractional trading flag.
  , minOrderSize :: Maybe Decimal -- ^ Minimum order size.
  , minTradeIncrement :: Maybe Decimal -- ^ Quantity step.
  , priceIncrement :: Maybe Decimal -- ^ Price step.
  , assetAttributes :: Maybe [Token] -- ^ Attributes, retaining unfamiliar members.
  , cusip :: Presence Text -- ^ Nullable security identifier.
  , marginRequirementLong :: Maybe Decimal -- ^ Long margin requirement.
  , marginRequirementShort :: Maybe Decimal -- ^ Short margin requirement.
  } deriving Eq

parseAsset :: Decoder Asset
parseAsset = withObject "Asset" $ \o ->
  Asset <$> required o "id" uuid
        <*> required o "class" (token assetClasses)
        <*> required o "exchange" exchange
        <*> required o "symbol" parseJSON
        <*> required o "name" nonempty
        <*> required o "status" (token assetStatuses)
        <*> required o "tradable" parseJSON
        <*> required o "marginable" parseJSON
        <*> required o "shortable" parseJSON
        <*> required o "fractionable" parseJSON
        <*> optional o "min_order_size" amount
        <*> optional o "min_trade_increment" amount
        <*> optional o "price_increment" amount
        <*> optional o "attributes" (array (token attributes))
        <*> presence o "cusip" parseJSON
        <*> optional o "margin_requirement_long" amount
        <*> optional o "margin_requirement_short" amount
