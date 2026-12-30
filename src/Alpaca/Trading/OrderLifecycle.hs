-- | Pure order-lifecycle contracts and evidence checks. No execution,
-- credentials, capability constructors or transport are supplied.
module Alpaca.Trading.OrderLifecycle
  ( Intent(..), Terms(..), WriteReceipt(..), Refusal(..), Admission(..)
  , Settlement(..), Status(..), Observation(..)
  , Evidence, decodeEvidence, evidenceOrder, predecessor, successor
  , matchingOrder, observation, refusalEvidence, validFixtureId, validOrderId, orderCost
  ) where

import Alpaca.Trading.Decimal (Decimal, decimalText)
import Alpaca.Trading.Internal (TradingRead(Get))
import Alpaca.Trading.Orders hiding (status)
import Alpaca.Trading.Read (Presence(..), Token(..))
import Alpaca.Trading.StrictJSON (decodeBounded)
import qualified Alpaca.Trading.TradeUpdates as Updates
import Alpaca.Trading.Wire (validUUID)
import Control.Monad (guard)
import Data.Aeson (Value(..))
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (parseMaybe)
import Data.ByteString (ByteString)
import Data.Char (isAscii, isAlphaNum)
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time (UTCTime)

-- | Exact whole shares and cents. Validate against run policy at admission.
data Terms = Terms
  { symbol :: Text
  , shares :: Integer
  , cents :: Integer
  } deriving (Eq, Read, Show)

-- | Operation ID is provided separately from the canonical terms.
-- Submit and replace also name the reserved client ID.
data Intent
  = SubmitLimit Text Terms
  | ReplaceLimitPrice Text Text Integer
  | CancelOrder Text
  deriving (Eq, Read, Show)

data WriteReceipt
  = NotDispatched
  | OutcomeUnknown
  | RequestRejected Int
  | SubmitAcknowledged Text
  | ReplaceAcknowledged Text Text
  | CancelAcknowledged Text
  deriving (Eq, Read, Show)

data Refusal
  = PermissionDenied | InvalidIntent | IdentityConflict | TargetIneligible
  | TargetLocked | StaleEvidence | ExposureLimit | DispatchLimit
  | UnresolvedLimit | WritesStopped | JournalUnavailable
  deriving (Eq, Show)

data Admission = Refused Refusal | DryRun | Pending | Recorded WriteReceipt
  deriving (Eq, Show)

data Status
  = Accepted | PendingNew | New | PartiallyFilled | Filled
  | Canceled | Expired | Rejected | Replaced | PendingCancel | PendingReplace
  deriving (Eq, Read, Show)

-- | Confirmation at observation only. The fill is cumulative.
data Settlement
  = Unresolved
  | OrderConfirmed Status Integer
  | CancelObserved Integer
  | TargetClosed Status Integer
  | ReplacementObserved Text Text
  | ReplacementRejected Text Text
  deriving (Eq, Read, Show)

data Observation = Observation
  { observedStatus :: Status
  , cumulativeFill :: Integer
  , orderTime :: UTCTime
  , fillAverage :: Maybe (Maybe Text)
  } deriving (Eq, Read, Show)

-- | The public projection and mutation-only lineage from one raw object.
-- Construction requires explicit regular-hours-only evidence.
data Evidence = Evidence
  { evidenceOrder :: Order
  , predecessor :: Maybe Text
  , successor :: Maybe Text
  }

decodeEvidence :: ByteString -> Maybe Evidence
decodeEvidence bytes = do
  value@(Object fields) <- either (const Nothing) Just (decodeBounded bytes)
  guard (KM.lookup "extended_hours" fields == Just (Bool False))
  String uid <- KM.lookup "id" fields
  Get _ _ parseOrder <- either (const Nothing) Just (order uid Nothing)
  parsed <- parseMaybe parseOrder value
  let link key = case KM.lookup key fields of
        Nothing -> Just Nothing
        Just Null -> Just Nothing
        Just (String t) | validUUID t -> Just (Just (T.toLower t))
        _ -> Nothing
  Evidence parsed <$> link "replaces" <*> link "replaced_by"

-- | Check a complete definitive error envelope used by the fixture.
-- The status alone does not establish a definitive response.
refusalEvidence :: Int -> ByteString -> Bool
refusalEvidence status bytes = case decodeBounded bytes of
  Right (Object fields) | Just (Number code) <- KM.lookup "code" fields
    , Just (String message) <- KM.lookup "message" fields ->
      code == fromIntegral status && not (T.null message)
  _ -> False

validFixtureId :: Text -> Bool
validFixtureId t =
  T.compareLength t 64 /= GT && not (T.null t)
  && T.all (\c -> isAscii c && (isAlphaNum c || c == '-')) t
  && either (const False) (const True) (orderByClientId t)

validOrderId :: Text -> Bool
validOrderId = validUUID

orderCost :: Terms -> Integer
orderCost terms = shares terms * cents terms

-- | Require complete matching immutable terms. Return a canonical UUID.
matchingOrder :: Text -> Terms -> Evidence -> Maybe Text
matchingOrder client terms evidence = do
  let o = evidenceOrder evidence
  uid <- orderId o
  Present q <- pure (qty o)
  Present p <- pure (limitPrice o)
  guard (validFixtureId client && clientOrderId o == Just client
    && orderSymbol o == Just (Reported (symbol terms))
    && orderAssetClass o == Just (Reported (Known "us_equity"))
    && orderSide o == Just (Reported (Known "buy"))
    && orderType o == Known "limit" && timeInForce o == Known "day"
    && orderClass o == Just (Known "simple") && notional o == Nothing
    && noValue (stopPrice o)
    && groupId o == Nothing && groupRole o == Nothing
    && legs o `elem` [Missing, ExplicitNull, Present []]
    && shares terms > 0 && cents terms > 0
    && scaled 0 q == Just (shares terms) && scaled 2 p == Just (cents terms))
  pure (T.toLower uid)
  where
    noValue (Present _) = False
    noValue _ = True

-- | Reuse the read-replay snapshot requirements and tighten them for whole
-- shares and the supported status/quantity combinations.
observation :: Text -> Terms -> Order -> Maybe Observation
observation uid terms orderObject = do
  view <- Updates.snapshot uid orderObject
  status <- lookup (Updates.snapshotStatus view)
    [ ("accepted", Accepted), ("pending_new", PendingNew), ("new", New)
    , ("partially_filled", PartiallyFilled), ("filled", Filled)
    , ("canceled", Canceled), ("expired", Expired), ("rejected", Rejected)
    , ("replaced", Replaced), ("pending_cancel", PendingCancel), ("pending_replace", PendingReplace)
    ]
  fill <- scaled 0 (Updates.snapshotQuantity view)
  let quantity = shares terms
  guard (fill >= 0 && fill <= quantity && case status of
    Filled -> fill == quantity
    PartiallyFilled -> fill > 0 && fill < quantity
    Canceled -> fill < quantity
    Expired -> fill < quantity
    _ | status `elem` [Accepted, PendingNew, New, Rejected] -> fill == 0
      | otherwise -> True)
  let average = case Updates.snapshotAverage view of
        Missing -> Nothing
        ExplicitNull -> Just Nothing
        Present value -> Just (Just (normalized value))
  pure (Observation status fill (Updates.snapshotTime view) average)

scaled :: Int -> Decimal -> Maybe Integer
scaled places value = do
  let (whole, fraction) = T.breakOn "." (decimalText value)
      digits = T.drop 1 fraction
      (used, extra) = T.splitAt places digits
      count = T.foldl' (\n c -> n * 10 + toInteger (fromEnum c - fromEnum '0')) 0
  guard (T.all (== '0') extra)
  let unsigned = maybe whole id (T.stripPrefix "-" whole)
      result = count (unsigned <> T.justifyLeft places '0' used)
  guard ((unsigned == whole || result == 0) && result <= toInteger (maxBound :: Int64))
  pure result

normalized :: Decimal -> Text
normalized value =
  let (whole, point) = T.breakOn "." (decimalText value)
      integer = T.dropWhile (== '0') (maybe whole id (T.stripPrefix "-" whole))
      fraction = T.dropWhileEnd (== '0') (T.drop 1 point)
      rendered = (if T.null integer then "0" else integer)
        <> (if T.null fraction then "" else "." <> fraction)
  in if rendered == "0" then rendered
     else T.takeWhile (== '-') whole <> rendered
