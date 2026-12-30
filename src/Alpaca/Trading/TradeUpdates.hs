-- | Pure, bounded projection of assembled JSON trade-update messages.
-- Both WebSocket data opcodes use the same decoder. Frame assembly and
-- session policy belong to the caller.
module Alpaca.Trading.TradeUpdates
  ( decodeMessage, MessageError(..), Message(..), Authorization(..)
  , Update(..), Execution(..), Fill(..), FillKind(..)
  , Snapshot(..), snapshot, compareDecimal, equivalentSnapshot, messageBytes
  ) where

import Alpaca.Trading.Decimal (Decimal, decimalText)
import Alpaca.Trading.Internal (TradingRead(Get))
import Alpaca.Trading.Orders (Order, filledAvgPrice, filledQty, order, orderId, orderStatus, updatedAt)
import Alpaca.Trading.Read (Presence(..), Token(..))
import Alpaca.Trading.Wire (amount, instant, validUUID)
import Control.Monad (guard)
import Data.Aeson (Value(..))
import Data.Aeson.Decoding (toEitherValue)
import Data.Aeson.Decoding.Text (textToTokens)
import Data.Aeson.Decoding.Tokens
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (parseMaybe)
import qualified Data.ByteString as B
import Data.Char (isControl, isSeparator)
import Data.Foldable (toList)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8', encodeUtf8)
import Data.Time (UTCTime)

-- | Redacted wire failures.
data MessageError = MessageTooLarge | InvalidUtf8 | JsonTooDeep | DuplicateKey
                  | MalformedJson | MalformedEnvelope
  deriving (Eq, Show)

-- | A control, an attributable account update, or an ignorable stream.
-- A malformed control is represented within its own variant so the
-- coordinator can apply the appropriate phase policy.
data Message
  = AuthorizationReply (Maybe Authorization)
  | ListeningReply (Maybe [Text])
  | TradeUpdate (Maybe Text) (Maybe Update)
  | ProviderError
  | OtherStream
  deriving Eq

-- | Allowed authorization actions and states.
data Authorization = Authenticated | AuthenticateDenied | ListenDenied
  deriving (Eq, Show)

-- | A validated lifecycle event and its sparse embedded order. A fill
-- with invalid event fields remains distinguishable from a non-fill.
data Update = Update Token Order Execution deriving Eq

-- | An account update's execution fields are separate from its order.
data Execution = NonExecution | MalformedExecution | Execution Fill deriving Eq

-- | The event's individual execution fields. The ID is optional even
-- when the remaining fields are usable.
data Fill = Fill FillKind UTCTime Decimal Decimal (Maybe Text) deriving Eq

-- | The two events that report individual executions.
data FillKind = FullFill | PartialFill deriving (Eq, Show)

-- | Complete cumulative view with original decimal spellings.
data Snapshot = Snapshot
  { snapshotStatus :: Text
  , snapshotQuantity :: Decimal
  , snapshotAverage :: Presence Decimal
  , snapshotTime :: UTCTime
  } deriving Eq

-- | The inclusive size limit for an assembled message.
messageBytes :: Int
messageBytes = 64 * 1024

-- | Decode once as UTF-8. Reject duplicate keys after unescaping, even
-- for ignored objects. The envelope counts as depth one.
decodeMessage :: B.ByteString -> Either MessageError Message
decodeMessage bytes
  | B.length bytes > messageBytes = Left MessageTooLarge
  | otherwise = do
      input <- either (const (Left InvalidUtf8)) Right (decodeUtf8' bytes)
      let tokens = textToTokens input
      checkTokens 0 tokens >>= requireEnd
      (value, _) <- either (const (Left MalformedJson)) Right (toEitherValue tokens)
      project value
  where
    requireEnd end
      | T.all (`elem` (" \t\r\n" :: String)) end = Right ()
      | otherwise = Left MalformedJson

checkTokens :: Int -> Tokens k e -> Either MessageError k
checkTokens depth tokens = case tokens of
  TkLit _ next -> Right next
  TkText _ next -> Right next
  TkNumber _ next -> Right next
  TkErr _ -> Left MalformedJson
  TkArrayOpen xs -> enter >> items xs
  TkRecordOpen xs -> enter >> pairs Set.empty xs
  where
    enter = if depth < 16 then Right () else Left JsonTooDeep
    items (TkArrayEnd next) = Right next
    items (TkItem item) = checkTokens (depth + 1) item >>= items
    items (TkArrayErr _) = Left MalformedJson
    pairs _ (TkRecordEnd next) = Right next
    pairs keys (TkPair key value)
      | Set.member key keys = Left DuplicateKey
      | otherwise = checkTokens (depth + 1) value >>= pairs (Set.insert key keys)
    pairs _ (TkRecordErr _) = Left MalformedJson

project :: Value -> Either MessageError Message
project (Object envelope) = case (KM.lookup "stream" envelope, KM.lookup "action" envelope, KM.lookup "data" envelope) of
  (Just (String "authorization"), Nothing, body) ->
    Right (AuthorizationReply (body >>= authorization))
  (Just (String "listening"), Nothing, body) ->
    Right (ListeningReply (body >>= listening))
  (Just (String "trade_updates"), Nothing, body) ->
    Right (uncurry TradeUpdate (maybe (Nothing, Nothing) update body))
  (Just (String stream), Nothing, Just _) | not (T.null stream) -> Right OtherStream
  (Nothing, Just (String "error"), Just (Object body))
    | Just (String _) <- KM.lookup "error_message" body -> Right ProviderError
  _ -> Left MalformedEnvelope
project _ = Left MalformedEnvelope

authorization :: Value -> Maybe Authorization
authorization (Object body) = case (KM.lookup "action" body, KM.lookup "status" body) of
  (Just (String "authenticate"), Just (String "authorized")) -> Just Authenticated
  (Just (String "authenticate"), Just (String "unauthorized")) -> Just AuthenticateDenied
  (Just (String "listen"), Just (String "unauthorized")) -> Just ListenDenied
  _ -> Nothing
authorization _ = Nothing

listening :: Value -> Maybe [Text]
listening (Object body) = case KM.lookup "streams" body of
  Just (Array names) -> traverse text (toList names)
  _ -> Nothing
listening _ = Nothing

text :: Value -> Maybe Text
text (String t) = Just t
text _ = Nothing

update :: Value -> (Maybe Text, Maybe Update)
update (Object body)
  | Just embedded@(Object fields) <- KM.lookup "order" body
  , Just uid <- KM.lookup "id" fields >>= text
  , validUUID uid =
      (Just (T.toLower uid), do
        Get _ _ parseOrder <- either (const Nothing) Just (order uid Nothing)
        parsed <- parseMaybe parseOrder embedded
        event <- KM.lookup "event" body >>= text
        guard (not (T.null event))
        let known = if event `elem` lifecycleEvents then Known event else Unknown event
            execution = case event of
              "fill" -> maybe MalformedExecution Execution (fill FullFill body)
              "partial_fill" -> maybe MalformedExecution Execution (fill PartialFill body)
              _ -> NonExecution
        pure (Update known parsed execution))
update _ = (Nothing, Nothing)

lifecycleEvents :: [Text]
lifecycleEvents =
  [ "new", "fill", "partial_fill", "canceled", "expired", "done_for_day"
  , "replaced", "rejected", "pending_new", "pending_cancel", "pending_replace"
  , "accepted", "accepted_for_bidding", "stopped", "suspended", "calculated"
  , "order_replace_rejected", "order_cancel_rejected"
  ]

fill :: FillKind -> KM.KeyMap Value -> Maybe Fill
fill kind body = do
  time <- KM.lookup "timestamp" body >>= parseMaybe instant
  qty <- KM.lookup "qty" body >>= parseMaybe amount
  price <- KM.lookup "price" body >>= parseMaybe amount
  guard (sign qty == GT && sign price /= LT)
  let executionId = do
        key <- KM.lookup "execution_id" body >>= text
        guard (B.length (encodeUtf8 key) <= 128 && T.any (not . isSeparator) key
               && not (T.any isControl key))
        pure key
  pure (Fill kind time qty price executionId)

-- | Require a matching validated UUID, known status, time and usable
-- cumulative amounts. The supplied ID is compared case-insensitively.
snapshot :: Text -> Order -> Maybe Snapshot
snapshot uid value = do
  actual <- orderId value
  guard (validUUID actual && T.toLower uid == T.toLower actual)
  Known status <- orderStatus value
  time <- updatedAt value
  quantity <- filledQty value
  guard (sign quantity /= LT)
  let average = filledAvgPrice value
  case average of
    Present d -> guard (sign d /= LT)
    _ -> guard (sign quantity == EQ)
  pure (Snapshot status quantity average time)

-- | Compare exact numerical values, including signed zero and scale.
compareDecimal :: Decimal -> Decimal -> Ordering
compareDecimal left right =
  let (a, m) = coefficient left
      (b, n) = coefficient right
  in compare (a * 10 ^ n) (b * 10 ^ m)

sign :: Decimal -> Ordering
sign = flip compare 0 . fst . coefficient

coefficient :: Decimal -> (Integer, Int)
coefficient value =
  let raw = decimalText value
      (negative, unsigned) = maybe (False, raw) ((,) True) (T.stripPrefix "-" raw)
      (whole, point) = T.breakOn "." unsigned
      fraction = T.drop 1 point
      magnitude = T.foldl' (\n digit -> n * 10 + toInteger (fromEnum digit - fromEnum '0'))
                           0 (whole <> fraction)
  in (if negative then negate magnitude else magnitude, T.length fraction)

-- | Compare ordered tuple fields numerically. Time is ranked separately.
equivalentSnapshot :: Snapshot -> Snapshot -> Bool
equivalentSnapshot a b = snapshotStatus a == snapshotStatus b
  && compareDecimal (snapshotQuantity a) (snapshotQuantity b) == EQ
  && case (snapshotAverage a, snapshotAverage b) of
    (Missing, Missing) -> True
    (ExplicitNull, ExplicitNull) -> True
    (Present x, Present y) -> compareDecimal x y == EQ
    _ -> False
