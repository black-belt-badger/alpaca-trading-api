-- | One page of orders or a single lookup. No implicit pagination.
module Alpaca.Trading.Orders
  ( orders, order, orderByClientId, OrderFilters(..), noOrderFilters
  , Order(..), ParentField(..), OrderLeg(..) ) where

import Prelude hiding (until)
import Control.Monad (unless)
import Data.Aeson (Value(..), withArray, withObject, withText)
import Data.Char (isControl, isSeparator)
import Data.Maybe (catMaybes, isNothing)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time (UTCTime, defaultTimeLocale, formatTime)
import Alpaca.Trading.Decimal
import Alpaca.Trading.Internal (TradingRead(Get))
import Alpaca.Trading.Wire
import Alpaca.Trading.Read (Token(..), Presence, Validation(..))

-- | Draft query. Validation and serialization happen only in 'orders'.
data OrderFilters = OrderFilters -- ^ One page selection, validated before serialization.
  { status :: Maybe Text -- ^ open (default), closed or all.
  , limit :: Maybe Int -- ^ 1–500, default 50.
  , after :: Maybe Text -- ^ Exclusive RFC 3339 UTC lower bound.
  , until :: Maybe Text -- ^ Exclusive RFC 3339 UTC upper bound.
  , direction :: Maybe Text -- ^ asc or desc (default).
  , nested :: Maybe Bool -- ^ Request rolled-up legs.
  , symbols :: [Text] -- ^ Nonblank CSV members. Use compact crypto pairs.
  , side :: Maybe Text -- ^ buy or sell.
  , classes :: [Text] -- ^ AssetClass choices or all alone.
  , beforeOrderId :: Maybe Text -- ^ Exclusive opaque cursor, incompatible with all other bounds.
  , afterOrderId :: Maybe Text -- ^ Opposite exclusive cursor, same restrictions.
  }

-- | Omit every order filter.
noOrderFilters :: OrderFilters
noOrderFilters = OrderFilters Nothing Nothing Nothing Nothing Nothing Nothing [] Nothing [] Nothing Nothing

-- Unicode separators include line and paragraph breaks. Controls are invalid anywhere.
opaque :: Text -> Bool
opaque t = T.any (not . isSeparator) t && not (T.any isControl t)

bound :: Text -> Either Validation UTCTime
bound t
  | any (`T.isSuffixOf` t) ["Z","z","+00:00"]
  , Just time <- parseInstant t = Right time
  | otherwise = Left InvalidTime

boolean :: Bool -> Text
boolean b = if b then "true" else "false"

-- | GET @\/v2\/orders@. Both ID cursors exclude every time bound and each other.
orders :: OrderFilters -> Either Validation (TradingRead [Order])
orders f = do
  let validCursor = case catMaybes [beforeOrderId f, afterOrderId f] of
        [] -> True
        [cursor] -> opaque cursor && isNothing (after f) && isNothing (until f)
        _ -> False
      choices = classes f
      member t = opaque t && not (T.any (`elem` (",/" :: String)) t)
  require InvalidFilter $
    all (`elem` ["open","closed","all"]) (status f)
    && all (`elem` ["asc","desc"]) (direction f)
    && all (`elem` ["buy","sell"]) (side f)
    && (choices == ["all"] || all (`elem` assetClasses) choices)
  require InvalidLimit (all (\n -> n >= 1 && n <= 500) (limit f))
  require InvalidSymbols (all member (symbols f))
  require InvalidCursor validCursor
  start <- traverse bound (after f)
  end <- traverse bound (until f)
  require InvalidTime (and [a < b | Just a <- [start], Just b <- [end]])
  let render = T.pack . formatTime defaultTimeLocale "%04Y-%m-%dT%H:%M:%S%QZ"
      pairs = param "status" (status f)
           ++ param "limit" (T.pack . show <$> limit f)
           ++ param "after" (render <$> start)
           ++ param "until" (render <$> end)
           ++ param "direction" (direction f)
           ++ param "nested" (boolean <$> nested f)
           ++ csv "symbols" (symbols f)
           ++ param "side" (side f)
           ++ csv "asset_class" choices
           ++ param "before_order_id" (beforeOrderId f)
           ++ param "after_order_id" (afterOrderId f)
  pure (Get "/v2/orders" pairs (array parseOrder))

-- | GET @\/v2\/orders\/{order_id}@ by UUID with optional nested flag.
order :: Text -> Maybe Bool -> Either Validation (TradingRead Order)
order uid flag = do
  require InvalidOrderId (validUUID uid)
  pure (Get ("/v2/orders/" <> uid) (param "nested" (boolean <$> flag)) parseOrder)

-- | GET @\/v2\/orders:by_client_order_id@. Preserve nonblank opaque input.
orderByClientId :: Text -> Either Validation (TradingRead Order)
orderByClientId raw = do
  require InvalidClientId (opaque raw && T.compareLength raw 128 /= GT)
  pure (Get "/v2/orders:by_client_order_id" (param "client_order_id" (Just raw)) parseOrder)

-- | Explicit exception for four parent fields in multileg illustrations.
data ParentField a
  = Placeholder -- ^ Empty string on an mleg parent, unusable as a lookup key.
  | Reported a -- ^ Nonempty value satisfying the usual field rules.
  deriving Eq

-- | Sparse projection. Only notional, type and time in force are required.
data Order = Order -- ^ One potentially incomplete order snapshot.
  { notional :: Maybe Decimal -- ^ Required key. Nothing means explicit null.
  , orderType :: Token -- ^ Current type, never inferred from deprecated order_type.
  , timeInForce :: Token -- ^ Duration policy.
  , orderId :: Maybe Text -- ^ Order UUID, when identifiable.
  , clientOrderId :: Maybe Text -- ^ Client reference of at most 128 characters.
  , orderClass :: Maybe Token -- ^ Includes empty simple spelling and mleg.
  , orderAssetClass :: Maybe (ParentField Token) -- ^ Instrument class or placeholder.
  , orderAssetId :: Maybe (ParentField Text) -- ^ Asset UUID or placeholder.
  , orderSymbol :: Maybe (ParentField Text) -- ^ Instrument symbol or placeholder.
  , orderSide :: Maybe (ParentField Token) -- ^ Buy or sell side, possibly a placeholder.
  , orderStatus :: Maybe Token -- ^ Last reported lifecycle state.
  , qty :: Presence Decimal -- ^ Requested quantity.
  , filledQty :: Maybe Decimal -- ^ Cumulative fill quantity.
  , filledAvgPrice :: Presence Decimal -- ^ Average execution price.
  , limitPrice :: Presence Decimal -- ^ Limit price if applicable.
  , stopPrice :: Presence Decimal -- ^ Stop trigger if applicable.
  , submittedAt :: Maybe UTCTime -- ^ Submission instant.
  , updatedAt :: Maybe UTCTime -- ^ Last update.
  , filledAt :: Presence UTCTime -- ^ Completion instant.
  , groupId :: Maybe Text -- ^ Group UUID, independent of role.
  , groupRole :: Maybe Token -- ^ Function within the group.
  , legs :: Presence [OrderLeg] -- ^ At most one level of nested orders.
  } deriving Eq

-- | One child. Neither amount may be omitted, though both may be null.
data OrderLeg = OrderLeg -- ^ Child projection with required nullable amounts.
  { legSymbol :: Text -- ^ Nonempty symbol.
  , legType :: Token -- ^ Empty type is unknown only under mleg.
  , legTimeInForce :: Token -- ^ Child duration policy.
  , legNotional :: Maybe Decimal -- ^ Nullable notional.
  , legQty :: Maybe Decimal -- ^ Nullable quantity.
  , legSide :: Token -- ^ Child side.
  , legId :: Maybe Text -- ^ Child order UUID.
  , legStatus :: Maybe Token -- ^ Child lifecycle state.
  , legFilledQty :: Maybe Decimal -- ^ Cumulative child fill.
  , legGroupId :: Maybe Text -- ^ Child group UUID.
  , legGroupRole :: Maybe Token -- ^ Child group function.
  , legLimitPrice :: Presence Decimal -- ^ Child limit.
  , legStopPrice :: Presence Decimal -- ^ Child stop trigger.
  , legLegs :: Presence () -- ^ Present unit denotes an empty array.
  } deriving Eq

kind, duration, directionSide, role, lifecycle :: Decoder Token
kind = token ["market","limit","stop","stop_limit","trailing_stop"]
duration = token ["day","gtc","opg","cls","ioc","fok","gtd"]
directionSide = token ["buy","sell"]
role = token ["entry","take_profit","stop_loss"]
lifecycle = token
  [ "new", "partially_filled", "filled", "done_for_day", "canceled", "expired"
  , "replaced", "pending_cancel", "pending_replace", "accepted", "pending_new"
  , "accepted_for_bidding", "pending_review", "stopped", "rejected", "suspended"
  , "calculated", "held" ]

parseOrder :: Decoder Order
parseOrder = withObject "Order" $ \o -> do
  cls <- optional o "order_class" (token ["simple","bracket","oco","oto","mleg",""])
  let multi = cls == Just (Known "mleg")
      parent _ (String "") | multi = pure Placeholder
      parent parse v = Reported <$> parse v
      client = withText "client id" $ \t -> do
        unless (T.compareLength t 128 /= GT) (fail "client id")
        pure t
  Order <$> required o "notional" (nullable amount)
        <*> required o "type" kind
        <*> required o "time_in_force" duration
        <*> optional o "id" uuid
        <*> optional o "client_order_id" client
        <*> pure cls
        <*> optional o "asset_class" (parent (token assetClasses))
        <*> optional o "asset_id" (parent uuid)
        <*> optional o "symbol" (parent nonempty)
        <*> optional o "side" (parent directionSide)
        <*> optional o "status" lifecycle
        <*> presence o "qty" amount
        <*> optional o "filled_qty" amount
        <*> presence o "filled_avg_price" amount
        <*> presence o "limit_price" amount
        <*> presence o "stop_price" amount
        <*> optional o "submitted_at" instant
        <*> optional o "updated_at" instant
        <*> presence o "filled_at" instant
        <*> optional o "group_id" uuid
        <*> optional o "group_role" role
        <*> presence o "legs" (array (parseLeg multi))

parseLeg :: Bool -> Decoder OrderLeg
parseLeg multi = withObject "OrderLeg" $ \o ->
  OrderLeg <$> required o "symbol" nonempty
           <*> required o "type" childType
           <*> required o "time_in_force" duration
           <*> required o "notional" (nullable amount)
           <*> required o "qty" (nullable amount)
           <*> required o "side" directionSide
           <*> optional o "id" uuid
           <*> optional o "status" lifecycle
           <*> optional o "filled_qty" amount
           <*> optional o "group_id" uuid
           <*> optional o "group_role" role
           <*> presence o "limit_price" amount
           <*> presence o "stop_price" amount
           <*> presence o "legs" (withArray "empty" (\xs -> unless (null xs) (fail "depth")))
  where
    childType (String "") | multi = pure (Unknown "")
    childType v = kind v
