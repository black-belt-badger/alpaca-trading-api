-- | Pure order-lifecycle contracts and evidence checks. No execution,
-- credentials, capability constructors or transport are supplied.
module Alpaca.Trading.OrderLifecycle
  ( Intent(..), Terms(..), WriteReceipt(..), Refusal(..), Admission(..)
  , Settlement(..), Status(..), Observation(..)
  , DayLimitBuy, prepareDayLimitBuy, submissionBody, submissionLookup, submissionClientId
  , submissionEvidence, submissionDenied
  , TrackedOrder, trackOrder, trackedId, trackedObservation
  , Replacement, prepareReplacement, replacementBody, replacementOriginal
  , replacementId, confirmReplacement, replacementLookup, recoverReplacement, replacementReadSettlement
  , cancelEligible, cancellationEvidence, cancellationResult
  , Evidence, decodeEvidence, evidenceOrder, predecessor, successor
  , matchingOrder, observation, refusalEvidence, validFixtureId, validOrderId, orderCost
  ) where

import Alpaca.Trading.Decimal (Decimal, decimalText)
import Alpaca.Trading.Internal (TradingRead(Get))
import Alpaca.Trading.Orders hiding (status)
import Alpaca.Trading.Read (Presence(..), Token(..))
import Alpaca.Trading.StrictJSON (decodeBounded)
import qualified Alpaca.Trading.TradeUpdates as Updates
import Alpaca.Trading.Wire (instant, validUUID)
import Control.Monad (guard)
import Data.Aeson (Value(..))
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (parseMaybe)
import Data.ByteString (ByteString)
import Data.Char (isAscii, isAlphaNum, isAsciiUpper)
import Data.Int (Int64)
import Data.Ratio ((%))
import Data.Maybe (catMaybes, fromMaybe, listToMaybe)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time (UTCTime)
import Data.Text.Encoding (encodeUtf8)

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
decodeEvidence = fmap fst . decodeFields

decodeFields :: ByteString -> Maybe (Evidence, KM.KeyMap Value)
decodeFields bytes = do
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
  evidence <- Evidence parsed <$> link "replaces" <*> link "replaced_by"
  pure (evidence, fields)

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

-- | Validated regular-hours US equity buy. Only 'prepareDayLimitBuy' can
-- construct it. It conveys no permission to trade.
data DayLimitBuy = DayLimitBuy Text Terms (TradingRead Order)

-- | Accept a submit intent for a caller-verified US equity. The symbol
-- subset is uppercase ASCII letters with one optional dot or hyphen
-- between groups, at most 16 characters. The caller reserves a unique ID.
prepareDayLimitBuy :: Intent -> Either Refusal DayLimitBuy
prepareDayLimitBuy (SubmitLimit cid terms)
  | validFixtureId cid && ticker (symbol terms)
  , positive (shares terms) && positive (cents terms)
  , Right lookupRequest <- orderByClientId cid =
      Right (DayLimitBuy cid terms lookupRequest)
  where
    positive n = n > 0 && n <= toInteger (maxBound :: Int64)
    ticker s = T.compareLength s 16 /= GT &&
      case T.split (\c -> c == '.' || c == '-') s of
        [a] -> letters a
        [a,b] -> letters a && letters b
        _ -> False
    letters t = not (T.null t) && T.all isAsciiUpper t
prepareDayLimitBuy _ = Left InvalidIntent

-- | Exact JSON bytes for POST /v2/orders. The two variable strings have
-- restricted ASCII alphabets without JSON metacharacters.
submissionBody :: DayLimitBuy -> ByteString
submissionBody (DayLimitBuy cid terms _) = encodeUtf8 $ T.concat
  [ "{\"symbol\":\"", symbol terms, "\",\"qty\":\"", number (shares terms)
  , "\",\"limit_price\":\"", priceText terms
  , "\",\"side\":\"buy\",\"type\":\"limit\",\"time_in_force\":\"day\""
  , ",\"order_class\":\"simple\",\"extended_hours\":false,\"client_order_id\":\"", cid, "\"}"
  ]
  where
    number = T.pack . show

priceText :: Terms -> Text
priceText terms = T.pack (show dollars) <> "." <> T.justifyRight 2 '0' (T.pack (show fraction))
  where (dollars, fraction) = cents terms `divMod` 100

-- | Typed GET by the same client order ID, for ambiguous submission outcomes.
submissionLookup :: DayLimitBuy -> TradingRead Order
submissionLookup (DayLimitBuy _ _ request) = request

-- | The caller's exact, case-sensitive correlation ID.
submissionClientId :: DayLimitBuy -> Text
submissionClientId (DayLimitBuy cid _ _) = cid

-- | Validate an acknowledgement or lookup from the original response bytes.
-- Reject other orders, replacement lineage and inconsistent observations.
-- A matching observation describes state at the returned time only.
submissionEvidence :: DayLimitBuy -> ByteString -> Maybe (Text, Observation)
submissionEvidence buy bytes = do
  (tracked, next) <- inspectOrder buy (== Nothing) bytes
  guard (next == Nothing && observedStatus (trackedObservation tracked) /= Replaced)
  pure (trackedId tracked, trackedObservation tracked)

inspectOrder :: DayLimitBuy -> (Maybe Text -> Bool) -> ByteString -> Maybe (TrackedOrder, Maybe Text)
inspectOrder buy@(DayLimitBuy cid terms _) expectedParent bytes = do
  (evidence, fields) <- decodeFields bytes
  guard (expectedParent (predecessor evidence))
  let raw = evidenceOrder evidence
      simple = case orderClass raw of
        Just (Known "") -> raw {orderClass = Just (Known "simple")}
        _ -> raw
  uid <- matchingOrder cid terms evidence{evidenceOrder = simple}
  observed <- observation uid terms simple
  let at key = case KM.lookup key fields of
        Nothing -> Just Nothing
        Just Null -> Just Nothing
        Just value -> Just <$> parseMaybe instant value
      before a b = and [x <= y | Just x <- [a], Just y <- [b]]
      updated = Just (orderTime observed)
      submitted = submittedAt simple
  created <- at "created_at"
  -- Alpaca can stamp submission before creating its order record.
  expires <- at "expires_at"
  guard (before submitted updated && before created updated &&
         before submitted expires && before created expires)
  let consistent (key, expected) = do
        stamp <- at key
        guard (stamp == Nothing || (observedStatus observed == expected &&
          before created stamp && before submitted stamp && before stamp updated))
        pure stamp
  stamps <- mapM consistent [("filled_at",Filled),("canceled_at",Canceled),("expired_at",Expired),
                    ("failed_at",Rejected),("replaced_at",Replaced)]
  guard (filledAt simple /= ExplicitNull || observedStatus observed /= Filled)
  guard (KM.lookup "position_intent" fields `elem`
    [Nothing,Just Null,Just (String "buy_to_open"),Just (String "buy_to_close")])
  guard (KM.lookup "origin" fields `elem` [Nothing,Just Null,Just (String "client")])
  guard (KM.lookup "order_type" fields `elem` [Nothing,Just Null,Just (String "limit")])
  guard (all (\key -> KM.lookup key fields `elem` [Nothing,Just Null])
    ["trail_price","trail_percent","hwm","event_outcome","ratio_qty","broker_reason"])
  guard (observedStatus observed /= PendingReplace)
  guard (observedStatus observed /= PendingCancel || cumulativeFill observed < shares terms)
  Present capPrice <- pure (limitPrice simple)
  case filledAvgPrice simple of
    Present avg -> guard (Updates.compareDecimal avg capPrice /= GT)
    _ -> pure ()
  guard (case (cumulativeFill observed, fillAverage observed) of
    (0, Nothing) -> True
    (0, Just Nothing) -> True
    (0, _) -> False
    (_, Just (Just avg)) -> avg /= "0"
    _ -> False)
  let asset = case orderAssetId simple of
        Just (Reported ident) -> Just (T.toLower ident)
        _ -> Nothing
      position = case KM.lookup "position_intent" fields of
        Just (String value) -> Just value
        _ -> Nothing
      times = Times created submitted expires (listToMaybe (catMaybes stamps))
  pure (TrackedOrder buy uid (predecessor evidence) observed (Facts (asset,position) times), successor evidence)

-- | The exact paper insufficient-buying-power denial. Other errors,
-- including duplicate IDs, require reconciliation.
submissionDenied :: Int -> ByteString -> Bool
submissionDenied 403 bytes = case decodeBounded bytes of
  Right (Object fields) | Just (Number 40310000) <- KM.lookup "code" fields
    , Just (String "insufficient buying power") <- KM.lookup "message" fields ->
      KM.size fields == 2
  _ -> False
submissionDenied _ _ = False

-- | An observed original or a successor confirmed by both REST reads.
-- Retain this value to bind later evidence to the same terms and lineage.
data TrackedOrder = TrackedOrder DayLimitBuy Text (Maybe Text) Observation Facts

data Facts = Facts Identity Times
data Times = Times (Maybe UTCTime) (Maybe UTCTime) (Maybe UTCTime) (Maybe UTCTime)

type Identity = (Maybe Text, Maybe Text)

-- | Bind an original snapshot to the expected order UUID and client ID.
trackOrder :: DayLimitBuy -> Text -> ByteString -> Maybe TrackedOrder
trackOrder buy expected bytes = do
  (tracked,next) <- inspectOrder buy (== Nothing) bytes
  guard (validUUID expected && trackedId tracked == T.toLower expected &&
         next == Nothing && observedStatus (trackedObservation tracked) /= Replaced)
  pure tracked

-- | Canonical order UUID.
trackedId :: TrackedOrder -> Text
trackedId (TrackedOrder _ uid _ _ _) = uid

-- | Last verified snapshot, including the cumulative filled quantity.
trackedObservation :: TrackedOrder -> Observation
trackedObservation (TrackedOrder _ _ _ view _) = view

-- | A price-only change with a distinct client ID.
data Replacement = Replacement TrackedOrder DayLimitBuy

-- | Only one unfilled original in the new state is eligible.
prepareReplacement :: TrackedOrder -> Text -> Integer -> Either Refusal Replacement
prepareReplacement original@(TrackedOrder (DayLimitBuy cid terms _) _ parent view _) fresh price
  | parent /= Nothing || observedStatus view /= New = Left TargetIneligible
  | fresh == cid = Left IdentityConflict
  | price == cents terms = Left InvalidIntent
  | otherwise = Replacement original <$> prepareDayLimitBuy (SubmitLimit fresh terms{cents = price})

-- | Exact PATCH entity. Quantity and duration are unchanged.
replacementBody :: Replacement -> ByteString
replacementBody (Replacement _ (DayLimitBuy fresh terms _)) = encodeUtf8 $
  "{\"limit_price\":\"" <> priceText terms <> "\",\"client_order_id\":\"" <> fresh <> "\"}"

-- | Order whose price is being changed.
replacementOriginal :: Replacement -> TrackedOrder
replacementOriginal (Replacement original _) = original

-- | A matching PATCH response names a candidate only.
replacementId :: Replacement -> ByteString -> Maybe Text
replacementId change bytes = trackedId <$> candidate True change bytes

candidate :: Bool -> Replacement -> ByteString -> Maybe TrackedOrder
candidate isAck (Replacement original buy) bytes = do
  -- The initial PATCH may omit the link. The successor GET must provide it.
  let linked parent = parent == Just (trackedId original) || (isAck && parent == Nothing)
  (new,next) <- inspectOrder buy linked bytes
  guard (next == Nothing && trackedId new /= trackedId original &&
         orderTime (trackedObservation new) >= orderTime (trackedObservation original) &&
         observedStatus (trackedObservation new) /= Replaced)
  ident <- mergeIdentity [original,new]
  pure (retain ident new)

-- A missing field cannot erase an earlier observation. Merge independently
-- because the asset UUID and position intent may arrive in different reads.
mergeIdentity :: [TrackedOrder] -> Maybe (Identity, Maybe UTCTime)
mergeIdentity snapshots = do
  let identities = [ident | TrackedOrder _ _ _ _ (Facts ident _) <- snapshots]
      times = map timeline snapshots
      known [] = Just Nothing
      known (x:xs) = guard (all (== x) xs) >> pure (Just x)
  asset <- known (catMaybes (map fst identities))
  position <- known (catMaybes (map snd identities))
  expiry <- known [end | Times _ _ (Just end) _ <- times]
  guard (and [start <= end | Times created submitted _ _ <- times,
           start <- catMaybes [created,submitted], Just end <- [expiry]])
  pure ((asset,position),expiry)

retain :: (Identity, Maybe UTCTime) -> TrackedOrder -> TrackedOrder
retain (ident,expiry) (TrackedOrder buy uid parent view (Facts _ (Times a b _ d))) =
  TrackedOrder buy uid parent view (Facts ident (Times a b expiry d))

timeline :: TrackedOrder -> Times
timeline (TrackedOrder _ _ _ _ (Facts _ times)) = times

terminalTime :: TrackedOrder -> Maybe UTCTime
terminalTime orderView = case timeline orderView of Times _ _ _ stamp -> stamp

-- Keep immutable timestamps within a single order, never across UUIDs.
refresh :: TrackedOrder -> TrackedOrder -> Maybe TrackedOrder
refresh prior current@(TrackedOrder buy uid parent view (Facts ident _)) = do
  guard (advances prior current)
  let Times a b c d = timeline prior
      Times e f g h = timeline current
      merge Nothing y = Just y
      merge x Nothing = Just x
      merge x y = guard (x == y) >> pure x
  created <- merge a e
  submitted <- merge b f
  expires <- merge c g
  ended <- merge d h
  let previous = trackedObservation prior
      prevTime = orderTime previous
      earliest = case observedStatus previous of
        Filled -> Nothing
        Rejected -> Nothing
        Canceled -> Nothing
        Replaced -> Nothing
        Expired -> Nothing
        _ -> Just prevTime
  guard (and [start <= stop | start <- catMaybes [created,submitted],
                              stop <- prevTime : catMaybes [expires,ended]])
  guard (and [start <= stop | Just start <- [earliest], Just stop <- [ended]])
  guard (observedStatus previous /= observedStatus view || maybe True (<= prevTime) ended)
  pure (TrackedOrder buy uid parent view (Facts ident (Times created submitted expires ended)))

-- Require consistent cumulative evidence. Equal timestamps cannot order
-- conflicting events. Never promote a terminal observation to another state.
advances :: TrackedOrder -> TrackedOrder -> Bool
advances old@(TrackedOrder (DayLimitBuy _ terms _) _ _ _ _) new =
  trackedId old == trackedId new &&
  compatible && case compare (orderTime a) (orderTime b) of
    EQ -> observedStatus a == observedStatus b && extra == 0
    LT -> progress
    GT -> False
  where
    a = trackedObservation old
    b = trackedObservation new
    extra = cumulativeFill b - cumulativeFill a
    costDelta = executed b - executed a
    compatible
      | extra > 0 = costDelta > 0 && costDelta <= (extra * cents terms) % 100
      | otherwise = extra == 0 && average a == average b
    -- Exact decimal averages from the validated order projection.
    executed view = fromInteger (cumulativeFill view) * maybe 0 rationalPrice (average view)
    rationalPrice value =
      let (whole,point) = T.breakOn "." value
          fraction = T.drop 1 point
          digits = T.foldl' (\n c -> n * 10 + toInteger (fromEnum c - fromEnum '0')) 0
      in digits (whole <> fraction) % (10 ^ T.length fraction)
    average = (>>= id) . fillAverage
    progress = case observedStatus a of
      Accepted -> True
      PendingNew -> observedStatus b /= Accepted
      New -> observedStatus b `notElem` [Accepted, PendingNew]
      PartiallyFilled -> observedStatus b `elem` [PartiallyFilled, PendingCancel, Filled, Canceled, Expired]
      -- A cancellation can fail and leave the order open.
      PendingCancel -> observedStatus b `elem` [New, PartiallyFilled, PendingCancel, Filled, Canceled, Expired]
      terminal -> observedStatus b == terminal && cumulativeFill b == cumulativeFill a

-- | Check PATCH acknowledgement, predecessor GET and successor GET in
-- that order. Only reciprocal links and two compatible states settle a pair.
-- The original can remain partially filled when the successor is rejected.
-- A full fill that cannot be ordered before rejection returns 'Unresolved'
-- with both observations, without claiming a causal race.
confirmReplacement :: Replacement -> ByteString -> ByteString -> ByteString
                   -> Maybe (Settlement, TrackedOrder, TrackedOrder)
confirmReplacement change ack = settlePair change (Just ack)

-- | Locate a candidate after a lost PATCH reply using the reserved ID.
replacementLookup :: Replacement -> TradingRead Order
replacementLookup (Replacement _ buy) = submissionLookup buy

-- | Reconcile without a PATCH receipt, using the original GET and the
-- successor lookup by client ID. This does not reconstruct the receipt.
recoverReplacement :: Replacement -> ByteString -> ByteString
                   -> Maybe (Settlement, TrackedOrder, TrackedOrder)
recoverReplacement change = settlePair change Nothing

settlePair :: Replacement -> Maybe ByteString -> ByteString -> ByteString
           -> Maybe (Settlement, TrackedOrder, TrackedOrder)
settlePair change@(Replacement original@(TrackedOrder buy _ _ _ _) _) receipt oldBytes newBytes = do
  proposed <- traverse (candidate True change) receipt
  (first,next) <- inspectOrder buy (== Nothing) oldBytes
  old <- refresh original first
  latest <- candidate False change newBytes
  new <- maybe (Just latest) (\prior -> refresh prior latest) proposed
  let Times created submitted _ ended = timeline new
      priorTime = orderTime (trackedObservation original)
  guard (all (>= priorTime) (catMaybes [created,submitted,ended]))
  resolvePair (Just original) proposed old next new

-- | Verify just the two REST bodies against a journaled original buy
-- and price-change intent. For coordinators that check their own snapshot
-- versions and fill floors. No admission, dispatch or receipt inference.
replacementReadSettlement :: DayLimitBuy -> Intent -> ByteString -> ByteString -> Maybe Settlement
replacementReadSettlement buy@(DayLimitBuy clientId terms _) (ReplaceLimitPrice fresh uid price) beforeBytes afterBytes = do
  guard (validUUID uid && clientId /= fresh && price /= cents terms)
  updated <- either (const Nothing) Just (prepareDayLimitBuy (SubmitLimit fresh terms{cents = price}))
  (old,next) <- inspectOrder buy (== Nothing) beforeBytes
  guard (trackedId old == T.toLower uid)
  (new,link) <- inspectOrder updated (== Just (trackedId old)) afterBytes
  guard (trackedId old /= trackedId new && link == Nothing)
  (settled,_,_) <- resolvePair Nothing Nothing old next new
  pure settled
replacementReadSettlement _ _ _ _ = Nothing

resolvePair :: Maybe TrackedOrder -> Maybe TrackedOrder -> TrackedOrder -> Maybe Text -> TrackedOrder
            -> Maybe (Settlement, TrackedOrder, TrackedOrder)
resolvePair original proposed old next new = do
  -- If an event time is missing, use the snapshot that first established
  -- that state. Do not shift the bound forward on a later repeat GET.
  let effectiveAt orderView = fromMaybe (orderTime (trackedObservation orderView)) (terminalTime orderView)
      candidateBounds = effectiveAt new :
        [effectiveAt prior | Just prior <- [proposed], observedStatus (trackedObservation prior)
          `elem` [New, PartiallyFilled, Filled, Canceled, Expired, Rejected, PendingCancel]]
  -- A rejected successor leaves the original able to trade. Preserve a
  -- later full fill without asserting that it caused the rejection.
      ordered = all (effectiveAt old <=) candidateBounds
      -- An updated_at value bounds an observation, not the order of
      -- a fill and a rejection. Require both event times in either path.
      raceOrdered = case (terminalTime old,terminalTime new) of
        (Just fill,Just failure) -> fill < failure
        _ -> False
  ident <- mergeIdentity (old:new:catMaybes [original,proposed])
  let a = trackedObservation old
      b = trackedObservation new
      oldId = trackedId old
      newId = trackedId new
  result <- case (observedStatus a, observedStatus b) of
    (Replaced, state) | ordered && next == Just newId && cumulativeFill a == 0 &&
      state `elem` [New, PartiallyFilled, Filled, Canceled, Expired] ->
        Just (ReplacementObserved oldId newId)
    (Filled, Rejected) | next == Nothing && not raceOrdered -> Just Unresolved
    (state, Rejected) | next == Nothing &&
      state `elem` [New, PartiallyFilled, Filled, Canceled, Expired] ->
        Just (ReplacementRejected oldId newId)
    _ -> Nothing
  pure (result,retain ident old,retain ident new)

-- | Only currently open originals and confirmed successors can be canceled.
-- Pending cancellation can be observed but must not be sent again.
cancelEligible :: TrackedOrder -> Bool
cancelEligible target = observedStatus (trackedObservation target) `elem` [New, PartiallyFilled]

-- | Validate a fresh GET against the prior snapshot, including any
-- predecessor. Retain the known asset ID when a later read omits it.
cancellationEvidence :: TrackedOrder -> ByteString -> Maybe TrackedOrder
cancellationEvidence prior@(TrackedOrder buy _ parent view _) bytes = do
  guard (cancelEligible prior || observedStatus view == PendingCancel)
  (current@(TrackedOrder _ _ _ observed _),next) <- inspectOrder buy (== parent) bytes
  guard (next == Nothing)
  fresh <- refresh prior current
  guard (observedStatus observed `elem` [New, PartiallyFilled, PendingCancel, Canceled, Filled, Expired])
  ident <- mergeIdentity [prior,current]
  pure (retain ident fresh)

-- | Neither the DELETE receipt nor a pending status confirms cancellation.
cancellationResult :: TrackedOrder -> Settlement
cancellationResult target = case observedStatus view of
  Canceled -> CancelObserved quantity
  Filled -> TargetClosed Filled quantity
  Expired -> TargetClosed Expired quantity
  _ -> Unresolved
  where
    view = trackedObservation target
    quantity = cumulativeFill view
