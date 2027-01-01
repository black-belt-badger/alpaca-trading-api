module Lifecycle
  ( Run, run, initialize, Coordinator, OpenFailure(..), withCoordinator
  , WritePermit, ReadPermit, grantWrite, grantRead, revoke
  , Mode(..), Boundary(..), write, reconcile, result, exposure, fillFloor
  , tick, streamFrame, gapFrame, Kind(..), Policy(..), fixturePolicy
  ) where

import qualified Alpaca.Trading.Decimal as Decimal
import Alpaca.Trading.OrderLifecycle
import Alpaca.Trading.Orders (clientOrderId, order, orderByClientId, orderId, updatedAt)
import Alpaca.Trading.Read (Outcome(..), Rates(..), Token(..), decodeResponse, target)
import qualified Alpaca.Trading.TradeUpdates as Updates
import Control.Concurrent.MVar
import Control.Exception (finally, mask, onException, uninterruptibleMask_)
import Control.Monad (foldM, guard, when)
import Data.Aeson (object, (.=))
import qualified Data.ByteString as B
import Data.ByteString (ByteString)
import qualified Data.Map.Strict as M
import Data.Maybe (catMaybes, fromMaybe)
import qualified Data.Set as S
import Data.Set (Set)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Unique (Unique, newUnique)
import qualified Journal as Journal
import Ledger
import Peer (Call(..), Peer, Reply(..), dispatch)

data Run = Run Journal.Store Peer
data Coordinator = Coordinator Run Unique (MVar Bool) (MVar ())
data OpenFailure = OwnerUnavailable | InvalidJournal deriving (Eq, Show)
data WritePermit = WritePermit Unique Integer Tick (Set Kind) (Set Text)
newtype ReadPermit = ReadPermit Unique
data Mode = Dry | Execute deriving Eq

-- Fixture scheduling points, outside the serialized peer boundary.
data Boundary = BeforeMarker | BeforeCall | BeforeReceipt | DuringRead
  deriving (Eq, Show)

run :: FilePath -> String -> Peer -> Run
run directory identity = Run (Journal.store directory identity)

initialize :: Run -> Policy -> [(Text, Terms, ByteString)] -> IO Bool
initialize (Run db _) limits seeds = case candidate of
  Just l | validPolicy limits && hold l <= maxExposure limits -> True <$ Journal.create db l
  _ -> pure False
  where
    candidate = foldM seed (empty limits) seeds
    seed l (cid, t, body) = do
      guard (validTerms limits fixtureSymbols t && all ((/= cid) . client) (entries l))
      raw <- decodeEvidence body
      uid <- matchingOrder cid t raw
      guard (M.notMember uid (entries l) && predecessor raw == Nothing && successor raw == Nothing)
      proof <- stableProof uid t raw 0 l
      guard (observedStatus (stableView proof) `elem` [Accepted, PendingNew, New, PartiallyFilled])
      let seeded = l { entries = M.insert uid (Entry cid t Nothing 0 True Nothing Nothing S.empty Nothing Nothing) (entries l) }
      pure (confirm Nothing uid proof False seeded)

withCoordinator :: Run -> (Coordinator -> IO a) -> IO (Either OpenFailure a)
withCoordinator source@(Run db _) action = do
  opened <- Journal.open db $ do
    stored <- Journal.load db
    case stored of
      Just l | validPolicy (policy l) -> do
        Journal.save db (recover l)
        cell <- newMVar True
        reader <- newMVar ()
        identity <- newUnique
        Right <$> (action (Coordinator source identity cell reader)
          `finally` uninterruptibleMask_ (modifyMVar_ cell (const (pure False))))
      _ -> pure (Left InvalidJournal)
  pure (maybe (Left OwnerUnavailable) id opened)

transaction :: Coordinator -> (Ledger -> (Ledger, a)) -> IO (Maybe a)
transaction coordinator step = transactionIO coordinator (pure . step)

transactionIO :: Coordinator -> (Ledger -> IO (Ledger, a)) -> IO (Maybe a)
transactionIO (Coordinator (Run db _) _ cell _) step = withMVar cell $ \active ->
  if not active then pure Nothing else do
    stored <- Journal.load db
    case stored of
      Just l | validPolicy (policy l) -> do
        (updated, value) <- step l
        when (updated /= l) (Journal.save db updated)
        pure (Just value)
      _ -> pure Nothing

inspect :: Coordinator -> (Ledger -> a) -> IO (Maybe a)
inspect coordinator f = transaction coordinator (\l -> (l, f l))

fixtureSymbols :: Set Text
fixtureSymbols = S.fromList ["FIXTURE-A", "FIXTURE-B"]

grantWrite :: Coordinator -> Bool -> Tick -> [Kind] -> [Text] -> IO (Maybe WritePermit)
grantWrite coordinator@(Coordinator _ identity _ _) enabled lifetime allowed symbols
  | enabled && lifetime > 0 && lifetime <= 30000 && not (null allowed)
  , not (S.null scope) && scope `S.isSubsetOf` fixtureSymbols =
      inspect coordinator $ \l ->
        WritePermit identity (permitVersion l) (clock l + lifetime) (S.fromList allowed) scope
  | otherwise = pure Nothing
  where scope = S.fromList symbols

grantRead :: Coordinator -> Bool -> Maybe ReadPermit
grantRead (Coordinator _ identity _ _) enabled
  | enabled = Just (ReadPermit identity)
  | otherwise = Nothing

revoke :: Coordinator -> IO ()
revoke coordinator = ignore $ transaction coordinator $ \l ->
  (l { permitVersion = permitVersion l + 1 }, ())

tick :: Coordinator -> Tick -> IO ()
tick coordinator now = ignore $ transaction coordinator $ \l ->
  (l { clock = max now (clock l) }, ())

ignore :: IO a -> IO ()
ignore action = () <$ action

result :: Coordinator -> Text -> IO (Maybe (Admission, Settlement))
result coordinator key = fmap (>>= id) $ inspect coordinator $ \l -> do
  op <- M.lookup key (ops l)
  pure (receipt op, resolution op)

exposure :: Coordinator -> IO (Maybe Integer)
exposure coordinator = inspect coordinator hold

fillFloor :: Coordinator -> Text -> IO (Maybe Integer)
fillFloor coordinator uid = fmap (>>= id) $ inspect coordinator $
  fmap floorFill . lookupEntry uid

receipt :: Op -> Admission
receipt op = case phase op of
  Finished response -> Recorded response
  _ -> Pending

validTerms :: Policy -> Set Text -> Terms -> Bool
validTerms limits symbols t =
  S.member (symbol t) symbols && shares t > 0 && shares t <= maxShares limits
  && cents t > 0 && cents t <= maxPrice limits && orderCost t <= maxOrder limits

permit :: Coordinator -> Maybe WritePermit -> Kind -> Ledger -> Either Refusal (Tick, Set Text)
permit (Coordinator _ identity _ _) supplied verb l = case supplied of
  Just (WritePermit issuer version expires verbs symbols)
    | issuer == identity && version == permitVersion l && clock l < expires && S.member verb verbs ->
      Right (expires, symbols)
  _ -> Left PermissionDenied

canonical :: Intent -> Intent
canonical (ReplaceLimitPrice cid uid price) = ReplaceLimitPrice cid (T.toLower uid) price
canonical (CancelOrder uid) = CancelOrder (T.toLower uid)
canonical request = request

write :: Coordinator -> Maybe WritePermit -> Mode -> Text -> Intent -> (Boundary -> IO ()) -> IO Admission
write coordinator@(Coordinator (Run _ peer) _ _ _) supplied mode key draft pause =
  mask $ \restore -> do
    admitted <- transaction coordinator $ \l -> case prepare coordinator supplied mode key (canonical draft) l of
      Left response -> (l, Left response)
      Right op -> (admit key op l, Right ())
    case admitted of
      Nothing -> pure (Refused JournalUnavailable)
      Just (Left response) -> pure response
      Just (Right ()) -> (do
        restore (pause BeforeMarker)
        marked <- transaction coordinator (mark key)
        case marked of
          Just True -> restore handoff
          Just False -> pure (Recorded NotDispatched)
          Nothing -> pure (Refused JournalUnavailable))
        `onException` recordInterrupted
  where
    recordInterrupted = ignore $ transaction coordinator $ \l ->
      (case phase (lookupOp key l) of
         Admitted -> finish key NotDispatched l
         Marked _ -> finish key OutcomeUnknown l
         _ -> l, ())
    handoff = do
      pause BeforeCall
      started <- transactionIO coordinator $ \l -> do
        let op = lookupOp key l
        if clock l >= sendBy op || permitVersion l /= reservedPermit op
          || not (targetCurrent key l op) || stopped l
          then pure (finish key OutcomeUnknown l, Nothing)
          else do
            response <- dispatch peer (wire op)
            let handedOff = case phase op of
                  Marked at -> at
                  _ -> clock l
            pure (l, Just (handedOff, clock l, response))
      case started of
        Just (Just (handedOff, began, response)) -> do
          pause BeforeReceipt
          committed <- transaction coordinator $ \l ->
            let deadline = min (handedOff + writeTime (policy l)) (capExpiry supplied)
                (finished, reply) = complete began deadline response l
                updated = if permitVersion finished == reservedPermit (lookupOp key finished)
                          then acknowledge key reply finished
                          else finish key OutcomeUnknown finished
            in (updated, receipt (lookupOp key updated))
          pure (maybe (Recorded OutcomeUnknown) id committed)
        _ -> pure (Recorded OutcomeUnknown)
    capExpiry (Just (WritePermit _ _ expiry _ _)) = expiry
    capExpiry Nothing = 0

prepare :: Coordinator -> Maybe WritePermit -> Mode -> Key -> Intent -> Ledger -> Either Admission Op
prepare coordinator supplied mode key request l = do
  require InvalidIntent (validFixtureId key)
  -- Replaying an existing Execute records no admission and needs no permit.
  when (mode == Execute) checkBinding
  (expires, symbols) <- either (Left . Refused) Right (permit coordinator supplied (kind request) l)
  when (mode == Dry) checkBinding
  let limits = policy l
      make uid entry expOrder =
        let evidenceEnd = maybe expires ((+ maxAge limits) . observedAt) (entry >>= stable)
            deadline = minimum [expires, clock l + sendTime limits, evidenceEnd]
        in Op request uid expOrder Nothing (maybe 0 (orderCost . snd) expOrder)
             Admitted Unresolved Nothing deadline (maybe 0 (`generation` l) uid)
             (epoch l) (permitVersion l) Nothing 0 ReadIdle
      checkClient cid = do
        require InvalidIntent (validFixtureId cid)
        require IdentityConflict $
          all ((/= cid) . client) (entries l) &&
          all ((/= Just cid) . fmap fst . expected) (ops l)
      targetEntry uid allowed = do
        require InvalidIntent (validOrderId uid)
        entry <- maybe (Left (Refused TargetIneligible)) Right (lookupEntry uid l)
        require PermissionDenied (S.member (symbol (terms entry)) symbols)
        require TargetLocked (S.null (targetLocks entry))
        proof <- maybe (Left (Refused StaleEvidence)) Right (stable entry)
        require StaleEvidence (clock l < observedAt proof + maxAge limits && observedAt proof <= clock l)
        require TargetIneligible (allowed entry (stableView proof))
        pure entry
  op <- case request of
    SubmitLimit cid t -> do
      checkClient cid
      require InvalidIntent (validTerms limits symbols t)
      pure (make Nothing Nothing (Just (cid, t)))
    ReplaceLimitPrice cid uid price -> do
      checkClient cid
      entry <- targetEntry uid $ \e v ->
        parent e == Nothing && observedStatus v == New && cumulativeFill v == 0
      let t = (terms entry) { cents = price }
      require InvalidIntent (validTerms limits symbols t)
      pure (make (Just uid) (Just entry) (Just (cid, t)))
    CancelOrder uid -> do
      entry <- targetEntry uid $ \_ v -> observedStatus v `elem` [New, PartiallyFilled]
      pure (make (Just uid) (Just entry) Nothing)
  require WritesStopped (not (stopped l))
  require ExposureLimit (hold l + reservation op <= maxExposure limits)
  require DispatchLimit (debits l < maxDispatch limits)
  require UnresolvedLimit (length (filter unresolved (M.elems (ops l))) < maxUnresolved limits)
  if mode == Dry then Left DryRun else Right op
  where
    require reason ok = if ok then Right () else Left (Refused reason)
    checkBinding = case M.lookup key (ops l) of
      Just old | intent old /= request -> Left (Refused IdentityConflict)
               | mode == Execute -> Left (receipt old)
      _ -> pure ()

admit :: Key -> Op -> Ledger -> Ledger
admit key op l = locked { ops = M.insert key op (ops l), debits = debits l + 1 }
  where
    locked = maybe l (\uid -> claimTarget key uid l) (original op)

mark :: Key -> Ledger -> (Ledger, Bool)
mark key l
  | phase op == Admitted && clock l < sendBy op && permitVersion l == reservedPermit op
  , targetCurrent key l op && not (stopped l) =
      (updateOp key (\old -> old { phase = Marked (clock l) }) l, True)
  | otherwise = (finish key NotDispatched l, False)
  where op = lookupOp key l

targetCurrent :: Key -> Ledger -> Op -> Bool
targetCurrent key l op = case original op of
  Nothing -> True
  Just uid -> targetVersion op == generation uid l && admittedEpoch op == epoch l
    && case lookupEntry uid l of
      Just e | targetLocks e == S.singleton key, Just proof <- stable e ->
        case kind (intent op) of
          Replace -> parent e == Nothing && observedStatus (stableView proof) == New
            && cumulativeFill (stableView proof) == 0
          Cancel -> observedStatus (stableView proof) `elem` [New, PartiallyFilled]
          Submit -> False
      _ -> False

wire :: Op -> Call
wire op = case intent op of
  SubmitLimit cid t -> Call "POST" "/v2/orders" (Just (object
    [ "symbol" .= symbol t, "qty" .= decimal (shares t), "limit_price" .= dollars (cents t)
    , "side" .= ("buy" :: Text), "type" .= ("limit" :: Text), "time_in_force" .= ("day" :: Text)
    , "order_class" .= ("simple" :: Text), "extended_hours" .= False, "client_order_id" .= cid
    ]))
  ReplaceLimitPrice cid uid price -> Call "PATCH" (orderPath uid) $ Just $
    object ["limit_price" .= dollars price, "client_order_id" .= cid]
  CancelOrder uid -> Call "DELETE" (orderPath uid) Nothing
  where
    decimal = T.pack . show
    dollars n = let (whole, fraction) = n `divMod` 100
                in decimal whole <> "." <> T.justifyRight 2 '0' (decimal fraction)
    orderPath uid = "/v2/orders/" <> uid

-- An exchange is a single scripted completion event owned by the caller.
-- Taking the timeout discards that event; no worker can deliver it later.
complete :: Tick -> Tick -> (Tick, Reply) -> Ledger -> (Ledger, Reply)
complete began deadline (delay, reply) l =
  let arrival = began + delay
      now = max (clock l) (min deadline arrival)
  in case reply of
    IncompleteStatus status | delay >= 0 && arrival < deadline ->
      (l { clock = max deadline now }, IncompleteStatus status)
    _ -> (l { clock = now }, if now < deadline && delay >= 0 then reply else Lost)

acknowledge :: Key -> Reply -> Ledger -> Ledger
acknowledge key response l = case (intent op, response) of
  (_, CompleteWithHeaders status _ body) -> acknowledge key (Complete status body) l
  (CancelOrder uid, Complete 204 body) | B.null body -> finish key (CancelAcknowledged uid) l
  (CancelOrder uid, Complete 422 body) | refusalBody 422 body ->
      finish key (RequestRejected 422) (invalidate uid l)
  (SubmitLimit _ _, Complete status body) | status `elem` [403, 422], refusalBody status body ->
      finish key (RequestRejected status) l
  (_, Complete 200 body) | Just (cid, terms') <- expected op
    , Just raw <- decodeEvidence body
    , Just uid <- matchingOrder cid terms' raw
    , unusedOrBound key uid l, Just uid /= original op
    , successor raw == Nothing
    , predecessor raw == Nothing || predecessor raw == original op ->
      let response' = maybe (SubmitAcknowledged uid) (\old -> ReplaceAcknowledged old uid) (original op)
          installed = install key uid l
          provisional = case observation uid terms' (evidenceOrder raw) of
            Nothing -> installed
            Just view -> stream uid (Just cid) (Just (orderTime view)) (Just view) installed
      in finish key response' provisional
  _ -> finish key OutcomeUnknown l
  where op = lookupOp key l

-- Definitive refusal is independently scripted as a typed, complete
-- response. Arbitrary bytes with a plausible status remain ambiguous.
refusalBody :: Int -> ByteString -> Bool
refusalBody = refusalEvidence

streamFrame :: Coordinator -> ByteString -> IO ()
streamFrame coordinator frame = ignore $ transaction coordinator $ \l ->
  let changed = case Updates.decodeMessage frame of
        Right (Updates.TradeUpdate (Just uid) (Just (Updates.Update (Known _) value execution))) ->
          let view = lookupEntry uid l >>= \e -> observation uid (terms e) value
              time = Updates.snapshotTime <$> Updates.snapshot uid value
              observed = stream uid (clientOrderId value) (maybe (updatedAt value) Just time) view l
          in recordExecution uid execution observed
        Right (Updates.TradeUpdate attribution _) -> gap attribution l
        Left _ -> gap Nothing l
        _ -> l
  in (changed, ())

-- Match the existing replay's execution-ID handling without adding an
-- event quantity to the cumulative order tuple.
recordExecution :: Key -> Updates.Execution -> Ledger -> Ledger
recordExecution _ Updates.NonExecution l = l
recordExecution uid (Updates.Execution (Updates.Fill fillKind at qty price (Just identifier))) l =
  case lookup identifier history of
    Nothing -> l { executions = M.insert uid ((identifier, tuple) : take 127 history) (executions l) }
    Just (oldKind, oldAt, oldQty, oldPrice)
      | full == oldKind && at == oldAt && same qty oldQty && same price oldPrice -> l
    _ -> gap (Just uid) l
  where
    history = M.findWithDefault [] uid (executions l)
    full = fillKind == Updates.FullFill
    tuple = (full, at, Decimal.decimalText qty, Decimal.decimalText price)
    same amount raw = maybe False ((== EQ) . Updates.compareDecimal amount) (Decimal.decimal raw)
recordExecution uid _ l = gap (Just uid) l

gapFrame :: Coordinator -> Maybe Text -> IO ()
gapFrame coordinator uid = ignore $ transaction coordinator (\l -> (gap (T.toLower <$> uid) l, ()))

data Lookup = ById Key | ByClient Key
data ReadSpec = ReadSpec Lookup Key Terms
data Ticket = Ticket ReadSpec Tick Ledger
data Candidate = Candidate Ticket Key Stable ByteString

reconcile :: Coordinator -> Maybe ReadPermit -> Text -> (Boundary -> IO ()) -> IO Settlement
reconcile coordinator@(Coordinator _ identity _ reader) supplied key pause =
  case supplied of
    Just (ReadPermit issuer) | issuer == identity -> mask $ \restore -> do
      available <- tryTakeMVar reader
      case available of
        Nothing -> pure Unresolved
        Just () -> restore reconcileOne `finally` putMVar reader ()
    _ -> pure Unresolved
  where
    reconcileOne = do
      routing <- inspect coordinator (reconciliationKey key)
      let selected = maybe key id routing
      specs <- inspect coordinator (readSpecs selected)
      case specs of
        Just [spec] ->
          fromMaybe Unresolved <$> readOne coordinator selected pause spec
            (endRead selected (applySingle selected))
        Just [next, old] -> do
          nextRead <- readOne coordinator selected pause next (observeSuccessor selected)
          fromMaybe Unresolved <$> readOne coordinator selected pause old
            (endRead selected (applyPair selected (nextRead >>= id)))
        _ -> maybe Unresolved snd <$> result coordinator selected
    endRead selected apply candidate l =
      let updated = updateOp selected (\op -> op { reading = ReadIdle }) (apply candidate l)
      in (updated, maybe Unresolved resolution (M.lookup selected (ops updated)))

-- Once a submitted order is known to have been replaced, only the
-- recorded pair owns its reconciliation and budget.
reconciliationKey :: Key -> Ledger -> Key
reconciliationKey key l = case M.lookup key (ops l) of
  Just op | kind (intent op) == Submit
    , Just uid <- discovered op
    , Just entry <- lookupEntry uid l
    , Just _ <- linked entry
    , Just pair <- authority entry -> pair
  _ -> key

readSpecs :: Key -> Ledger -> [ReadSpec]
readSpecs key l = maybe [] specs (M.lookup key (ops l))
  where
    dispatched (Finished response) = response /= NotDispatched
    dispatched _ = False
    specs op
      -- The coordinator's reader gate serializes live calls. The journal
      -- flag lets recovery exhaust a reconciliation that did not finish.
      | integrityStop l || readCount op >= 2 = []
      | not (dispatched (phase op)) = []
      | otherwise =
          let targetSpec = do
                uid <- original op
                entry <- lookupEntry uid l
                pure (ReadSpec (ById uid) (client entry) (terms entry))
              newSpec = do
                (cid, t) <- expected op
                guard (case phase op of Finished (RequestRejected _) -> False; _ -> True)
                pure (ReadSpec (maybe (ByClient cid) ById (discovered op)) cid t)
          in case kind (intent op) of
            Submit -> catMaybes [newSpec]
            Cancel -> catMaybes [targetSpec]
            Replace -> case (newSpec, targetSpec) of
              (Just new, Just old) -> [new, old]
              _ -> []

-- Validate the response and journal its eligible evidence in one transaction.
readOne :: Coordinator -> Key -> (Boundary -> IO ()) -> ReadSpec
  -> (Maybe Candidate -> Ledger -> (Ledger, a)) -> IO (Maybe a)
readOne coordinator@(Coordinator (Run _ peer) _ _ _) key pause spec@(ReadSpec lookupKey cid t) consume =
  runRead `onException` ignore (transaction coordinator (\l -> (abandonRead key l, ())))
  where
    consumeRead candidate = consume candidate . finishRead key
    runRead = do
      launched <- transaction coordinator $ \l ->
        let op = lookupOp key l
            window = maybe (clock l + 5000) id (readWindow op)
            deadline = min window (clock l + 1000)
            ticket = Ticket spec deadline l
        in if integrityStop l || readCount op >= 2 || clock l >= window
           then (l, Nothing)
           else (updateOp key (\old -> old
              { readWindow = Just window, readCount = readCount old + 1
              , reading = ReadInFlight (lookupStamp ticket) False }) l, Just ticket)
      case launched of
        Just (Just ticket@(Ticket _ deadline _)) -> do
          started <- transactionIO coordinator $ \l ->
            if clock l >= deadline || integrityStop l
            then pure (l, Nothing)
            else do
              let readRequest = case lookupKey of
                    ById uid -> order uid Nothing
                    ByClient expectedClient -> orderByClientId expectedClient
              case readRequest of
                Left _ -> pure (l { integrityStop = True }, Nothing)
                Right request -> do
                  answer <- dispatch peer (Call "GET" (target request) Nothing)
                  -- An immediately parsed status can survive interruption.
                  -- Its lookup-local 404 policy still needs freshness at use.
                  let updated = case answer of
                        (0, IncompleteStatus 404) -> updateOp key (\op ->
                          op { reading = ReadInFlight (lookupStamp ticket) True }) l
                        (0, IncompleteStatus status) -> stopRead key False status l
                        _ -> l
                  pure (updated, Just (request, clock l, answer))
          case started of
            Just (Just (request, began, answer)) -> do
              pause DuringRead
              transaction coordinator $ \l ->
                let (finished, reply) = complete began deadline answer l
                    stamp = lookupStamp ticket
                    proof bytes raw = do
                      uid <- matchingOrder cid t raw
                      guard (readCurrent ticket uid finished)
                      view <- stableProof uid t raw (clock finished) finished
                      pure (Candidate ticket uid view bytes)
                    matchesIdentity raw =
                      let value = evidenceOrder raw
                      in clientOrderId value == Just cid && case lookupKey of
                        ById uid -> (T.toLower <$> orderId value) == Just uid
                        ByClient _ -> True
                    superseded raw = case matchingOrder cid t raw of
                      Just uid -> not (readCurrent ticket uid finished)
                        || case (updatedAt (evidenceOrder raw), watermark uid finished) of
                          (Just timestamp, Just high) -> timestamp < high
                          _ -> False
                      Nothing -> False
                    identityCurrent = stampCurrent stamp finished
                    noEvidence = consumeRead Nothing . withdrawRead stamp
                    failedStatus status = noEvidence (stopRead key identityCurrent status finished)
                in case parts reply of
                  Just (200, headers, bytes) ->
                    let (quota, malformed) =
                          if B.length bytes > 64 * 1024 then (False, True)
                          else case decodeResponse request 200 headers bytes of
                            Success rates _ -> (remaining rates == Just 0, False)
                            Failure _ _ _ -> (False, True)
                        raw = decodeEvidence bytes
                        mismatch = identityCurrent && maybe False (not . matchesIdentity) raw
                        updated = finished { integrityStop = quota || malformed || mismatch || integrityStop finished }
                    in case raw >>= proof bytes of
                      Just valid | not mismatch -> consumeRead (Just valid) updated
                      _ | not mismatch, maybe False superseded raw -> consumeRead Nothing updated
                        | otherwise -> noEvidence updated
                  Just (status, _, _) -> failedStatus status
                  _ | IncompleteStatus status <- reply -> failedStatus status
                    | otherwise -> noEvidence finished
            _ -> transaction coordinator (consumeRead Nothing)
        _ -> transaction coordinator (consume Nothing)

parts :: Reply -> Maybe (Int, [(ByteString, ByteString)], ByteString)
parts (Complete status body) = Just (status, [], body)
parts (CompleteWithHeaders status headers body) = Just (status, headers, body)
parts _ = Nothing

lookupStamp :: Ticket -> ReadStamp
lookupStamp (Ticket (ReadSpec lookupKey cid _) _ before) =
  readStamp cid targetUid before
  where targetUid = case lookupKey of
          ById uid -> Just uid
          ByClient _ -> Nothing

readCurrent :: Ticket -> Key -> Ledger -> Bool
readCurrent (Ticket (ReadSpec lookupKey cid _) _ before) uid l =
  stampCurrent (readStamp cid (Just uid) before) l && case lookupKey of
    ById targetUid -> uid == targetUid
    ByClient _ -> True

-- Stable corrections may match the high-water timestamp. The generation
-- and both replacement tickets must still be current at commit.
current :: Candidate -> Ledger -> Bool
current (Candidate ticket uid proof _) l = readCurrent ticket uid l
  && maybe True (<= orderTime (stableView proof)) (watermark uid l)

applySingle :: Key -> Maybe Candidate -> Ledger -> Ledger
applySingle _ Nothing l = l
applySingle key (Just candidate@(Candidate _ uid proof _)) l
  | not (current candidate l) = l
  | kind (intent op) == Submit = case lookupEntry uid l of
      _ | not (unusedOrBound key uid l) -> l { integrityStop = True }
      existing
        | replaces proof == Nothing && replacedBy proof == Nothing
        , maybe True (`compatible` proof) existing
        , working || closed status ->
          let closes = closed status
              value = submitSettlement proof
              owner | value == Unresolved = Nothing
                    | Just e <- existing, not (S.null (targetLocks e)), not closes = Nothing
                    | otherwise = Just key
          in confirm owner uid proof closes (install key uid l)
      Just e | compatible e proof, linkedPredecessor e ->
        confirm Nothing uid proof False l
      Just e | not (S.null (targetLocks e)), not (closed status) ->
        observeLocked e working
      _ -> invalidate uid l
  | otherwise = case lookupEntry uid l of
      Just e | not (S.null (targetLocks e)), not (S.member key (targetLocks e)) ->
        observeLocked e (working || status `elem` [Filled, Canceled, Expired])
      Just e | compatible e proof && replacedBy proof == Nothing ->
        case (phase op, status) of
          (Finished (RequestRejected _), _) | status `elem` [New, PartiallyFilled] ->
            confirm Nothing uid proof False l
          (_, Canceled) ->
            settle key (CancelObserved fill) (confirm (Just key) uid proof True l)
          _ | status `elem` [Filled, Expired] ->
                settle key (TargetClosed status fill) (confirm (Just key) uid proof True l)
            | working ->
                confirm Nothing uid proof False l
          _ -> invalidate uid l
      _ -> invalidate uid l
  where
    op = lookupOp key l
    status = observedStatus (stableView proof)
    fill = cumulativeFill (stableView proof)
    working = status `elem` [Accepted, PendingNew, New, PartiallyFilled, PendingCancel, PendingReplace]
    observeLocked entry eligible
      | compatible entry proof
      , (eligible && replacedBy proof == Nothing) || linkedPredecessor entry =
          confirm Nothing uid proof False l
      | otherwise = invalidate uid l
    linkedPredecessor entry = status == Replaced && any matchesPair (targetLocks entry)
    matchesPair owner =
      let pair = lookupOp owner l
      in kind (intent pair) == Replace && original pair == Just uid && hasSuccessor pair proof

hasSuccessor :: Op -> Stable -> Bool
hasSuccessor op proof = maybe False (\uid -> replacedBy proof == Just uid) (discovered op)

-- A successor can supply durable fill evidence on its own, even when
-- terminal. Keep both orders charged and locked until pair settlement.
observeSuccessor :: Key -> Maybe Candidate -> Ledger -> (Ledger, Maybe Candidate)
observeSuccessor _ Nothing l = (l, Nothing)
observeSuccessor key (Just candidate@(Candidate (Ticket spec deadline _) uid proof bytes)) l
  | not (current candidate l) = (l, Nothing)
  | original op /= Just uid, unusedOrBound key uid l
  , replaces proof == original op, replacedBy proof == Nothing
  , maybe True (`compatible` proof) (lookupEntry uid l)
  , observedStatus (stableView proof) `elem`
      [Accepted, PendingNew, New, PartiallyFilled, PendingCancel, PendingReplace, Filled, Canceled, Expired, Rejected] =
      let updated = confirm Nothing uid proof False (install key uid l)
          -- Refresh the ticket for our own generation change. Any later
          -- invalidation still disqualifies this snapshot at pair commit.
          saved = Candidate (Ticket spec deadline updated) uid proof bytes
      in (updated, Just saved)
  | otherwise = (l, Just candidate)
  where op = lookupOp key l

applyPair :: Key -> Maybe Candidate -> Maybe Candidate -> Ledger -> Ledger
applyPair key next old l
  | Just a@(Candidate _ uid _ _) <- next, current a l
  , not (unusedOrBound key uid l) || original op == Just uid =
      (preserveOriginal l) { integrityStop = True }
  | otherwise = case (next, old) of
    (Just a@(Candidate _ newUid newProof newBytes), Just b@(Candidate _ oldUid oldProof oldBytes))
      | current a l, current b l, newUid /= oldUid
      , original op == Just oldUid
      , Just originalEntry <- lookupEntry oldUid l
      , compatible originalEntry oldProof
      , maybe True (`compatible` newProof) (lookupEntry newUid l)
      , replaces newProof == Just oldUid, replacedBy newProof == Nothing ->
        let newStatus = observedStatus (stableView newProof)
            oldStatus = observedStatus (stableView oldProof)
            decision = do
              buy <- either (const Nothing) Just (prepareDayLimitBuy
                (SubmitLimit (client originalEntry) (terms originalEntry)))
              replacementReadSettlement buy (intent op) oldBytes newBytes
            success = decision == Just (ReplacementObserved oldUid newUid)
            failure = decision == Just (ReplacementRejected oldUid newUid)
            closing resolution' closeOriginal =
              let confirmOriginal = if success
                    then confirmWithSubmitSettlement (Just key) oldUid oldProof closeOriginal resolution'
                    else confirm (Just key) oldUid oldProof closeOriginal
              in if maybe True (== resolution') (repaired op) then settle key resolution'
                   (confirmOriginal
                     (confirm (Just key) newUid newProof (closed newStatus) (install key newUid l)))
                 else preserveOriginal l
        in if success then closing (ReplacementObserved oldUid newUid) True
           else if failure then closing (ReplacementRejected oldUid newUid) (closed oldStatus)
           else preserveOriginal l
    _ -> preserveOriginal l
  where
    op = lookupOp key l
    preserveOriginal state = case old of
      Just candidate@(Candidate _ uid proof _) | current candidate l ->
        case lookupEntry uid l of
          Just entry | compatible entry proof, eligibleOriginal proof ->
            confirm Nothing uid proof False state
          _ -> invalidate uid state
      _ -> state
    eligibleOriginal proof = case observedStatus (stableView proof) of
      -- A known link can support the predecessor's fill independently.
      -- Pair settlement still requires a replaced predecessor with zero fill.
      Replaced -> hasSuccessor op proof
      status -> replacedBy proof == Nothing && status `elem`
        [Accepted, PendingNew, New, PartiallyFilled, PendingCancel, PendingReplace, Filled, Canceled, Expired, Rejected]
