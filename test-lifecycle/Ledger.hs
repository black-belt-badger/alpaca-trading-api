module Ledger where

import Alpaca.Trading.OrderLifecycle
import Control.Monad (guard)
import qualified Data.Map.Strict as M
import Data.Map.Strict (Map)
import Data.Maybe (fromMaybe)
import qualified Data.Set as S
import Data.Text (Text)
import Data.Time (UTCTime)

type Tick = Integer
type Key = Text

data Kind = Submit | Replace | Cancel deriving (Eq, Ord, Read, Show)

data Policy = Policy
  { maxShares :: Integer, maxPrice :: Integer, maxOrder :: Integer
  , maxExposure :: Integer, maxDispatch :: Int, maxUnresolved :: Int
  , maxAge :: Tick, sendTime :: Tick, writeTime :: Tick
  } deriving (Eq, Read, Show)

fixturePolicy :: Policy
fixturePolicy = Policy 10 2000 15000 15000 8 4 30000 1000 2000

validPolicy :: Policy -> Bool
validPolicy p = and
  [ bounded maxShares, bounded maxPrice, bounded maxOrder, bounded maxExposure
  , bounded (toInteger . maxDispatch), bounded (toInteger . maxUnresolved)
  , bounded maxAge, bounded sendTime, bounded writeTime
  ]
  where bounded f = f p > 0 && f p <= f fixturePolicy

data Stable = Stable
  { stableView :: Observation, observedAt :: Tick, replaces :: Maybe Key, replacedBy :: Maybe Key
  } deriving (Eq, Read, Show)

data Entry = Entry
  { client :: Key, terms :: Terms, parent :: Maybe Key
  , floorFill :: Integer, fullHold :: Bool, stable :: Maybe Stable
  , terminal :: Maybe (Status, Integer), targetLock :: Maybe Key
  , authority :: Maybe Key, linked :: Maybe Key
  } deriving (Eq, Read, Show)

data Phase = Admitted | Marked Tick | Finished WriteReceipt deriving (Eq, Read, Show)

data Op = Op
  { intent :: Intent
  , original :: Maybe Key
  , expected :: Maybe (Key, Terms)
  , discovered :: Maybe Key
  , reservation :: Integer
  , phase :: Phase
  , resolution :: Settlement
  , repaired :: Maybe Settlement
  , sendBy :: Tick
  , targetVersion :: Integer
  , admittedEpoch :: Integer
  , reservedPermit :: Integer
  , readWindow :: Maybe Tick
  , readCount :: Int
  , reading :: Bool
  } deriving (Eq, Read, Show)

data Watermark = Watermark (Maybe UTCTime) (Maybe Observation) Integer
  deriving (Eq, Read, Show)

data Ledger = Ledger
  { policy :: Policy
  , clock :: Tick
  , ops :: Map Key Op
  , entries :: Map Key Entry
  , debits :: Int
  , marks :: Map Key Watermark
  , clientVersions :: Map Key Integer
  , executions :: Map Key [(Key, (Bool, UTCTime, Text, Text))]
  , epoch :: Integer
  , permitVersion :: Integer
  , integrityStop :: Bool
  } deriving (Eq, Read, Show)

empty :: Policy -> Ledger
empty p = Ledger p 0 M.empty M.empty 0 M.empty M.empty M.empty 0 0 False

hold :: Ledger -> Integer
hold ledger = sum (map reservation (M.elems (ops ledger)))
  + sum (map charge (M.elems (entries ledger)))
  where
    charge entry | fullHold entry = orderCost (terms entry)
                 | otherwise = floorFill entry * cents (terms entry)

unresolved :: Op -> Bool
unresolved op = resolution op == Unresolved && case phase op of
  Finished NotDispatched -> False
  Finished (RequestRejected _) -> False
  _ -> True

stopped :: Ledger -> Bool
stopped l = integrityStop l || any stops (M.elems (ops l))
  where
    stops op = resolution op == Unresolved
      && (maybe (phase op == Finished OutcomeUnknown) wasClosed (repaired op))
    wasClosed (OrderConfirmed status _) = status `elem` [Filled, Canceled, Expired, Rejected]
    wasClosed _ = True

kind :: Intent -> Kind
kind (SubmitLimit _ _) = Submit
kind (ReplaceLimitPrice _ _ _) = Replace
kind (CancelOrder _) = Cancel

generation :: Key -> Ledger -> Integer
generation uid = maybe 0 (\(Watermark _ _ gen) -> gen) . M.lookup uid . marks

watermark :: Key -> Ledger -> Maybe UTCTime
watermark uid l = M.lookup uid (marks l) >>= \(Watermark time _ _) -> time

lookupOp :: Key -> Ledger -> Op
lookupOp key l = ops l M.! key

updateOp :: Key -> (Op -> Op) -> Ledger -> Ledger
updateOp key f l = l { ops = M.adjust f key (ops l) }

updateEntry :: Key -> (Entry -> Entry) -> Ledger -> Ledger
updateEntry uid f l = l { entries = M.adjust f uid (entries l) }

unlock :: Key -> Op -> Ledger -> Ledger
unlock key op l = foldr release l (original op : [discovered op | kind (intent op) == Replace])
  where
    release = maybe id (\uid -> updateEntry uid (\e ->
      if targetLock e == Just key then e { targetLock = Nothing } else e))

finish :: Key -> WriteReceipt -> Ledger -> Ledger
finish key receipt l = updateOp key saveReceipt unlocked
  where
    old = lookupOp key l
    release = case receipt of
      NotDispatched -> True
      RequestRejected _ -> True
      _ -> False
    unlocked = if release then unlock key old l else l
    saveReceipt op = op { phase = Finished receipt, reservation = if release then 0 else reservation op }

recover :: Ledger -> Ledger
recover l = M.foldlWithKey' step fresh (ops l)
  where
    fresh = l { permitVersion = permitVersion l + 1 }
    step state key op =
      let recovered = case phase op of
            Admitted -> finish key NotDispatched state
            Marked _ -> finish key OutcomeUnknown state
            Finished _ -> state
      in if reading op
         then updateOp key (\old -> old { reading = False, readCount = 2 }) recovered
         else recovered

install :: Key -> Key -> Ledger -> Ledger
install key uid l = case expected op of
  Nothing -> l
  Just (cid, t) ->
    let lock = if kind (intent op) == Replace then Just key else Nothing
        entry = Entry cid t (original op) 0 True Nothing Nothing lock Nothing Nothing
        added = l { entries = M.insertWith (\_ old -> old) uid entry (entries l) }
    in updateOp key (\old -> old { discovered = Just uid, reservation = 0 }) added
  where op = lookupOp key l

-- UUID and client ID together bind a single intent. A reservation is
-- converted to an entry only after validating identity.
unusedOrBound :: Key -> Key -> Ledger -> Bool
unusedOrBound key uid l = case M.lookup uid (entries l) of
  Nothing -> discovered op == Nothing || discovered op == Just uid
  Just entry -> discovered op == Just uid && fmap fst (expected op) == Just (client entry)
  where op = lookupOp key l

-- Only a whole, eligible stable read can move the floor or close a hold.
confirm :: Maybe Key -> Key -> Stable -> Bool -> Ledger -> Ledger
confirm owner uid proof close l = (updateEntry uid update l)
  { marks = M.insert uid mark (marks l) }
  where
    view = stableView proof
    mark = Watermark (Just (orderTime view)) (Just view) (generation uid l + 1)
    update entry = entry
      { floorFill = max (floorFill entry) (cumulativeFill view)
      , stable = Just proof
      , fullHold = not close
      , authority = case owner of
          Nothing -> authority entry
          Just _ -> owner
      , linked = if close then replacedBy proof else linked entry
      , terminal = if close then Just (observedStatus view, cumulativeFill view) else terminal entry
      }

compatible :: Entry -> Stable -> Bool
compatible entry proof =
  replaces proof == parent entry
  && maybe True (\child -> replacedBy proof == Just child) (linked entry)
  && cumulativeFill view >= floorFill entry
  && maybe True (== (observedStatus view, cumulativeFill view)) (terminal entry)
  where view = stableView proof

settle :: Key -> Settlement -> Ledger -> Ledger
settle key value l = updateOp key save (unlock key (lookupOp key l) l)
  where save op = op { resolution = value, repaired = Nothing }

-- An invalidated settlement is remembered so evidence must restore a
-- compatible result before writes can resume. Restore all affected
-- charges even when they take the journal above its exposure ceiling.
invalidate :: Key -> Ledger -> Ledger
invalidate uid l = foldr reopen dirtied affected
  where
    dirtied = restore uid l
    affected =
      [ (key, op)
      | (key, op) <- M.toList (ops l)
      , (lookupEntry uid l >>= authority) == Just key || uid `elem` related op
        || (kind (intent op) == Submit && discovered op == Just uid)
      ]
    reopen (key, op) state
      | resolution op == Unresolved = state
      | otherwise =
          let charged = foldr restore state (filter (/= uid) (related op))
              targets = case kind (intent op) of
                Submit -> []
                Cancel -> maybe [] pure (original op)
                Replace -> related op
              relock target = updateEntry target (\e -> e
                { targetLock = case targetLock e of
                    Nothing -> Just key
                    occupied -> occupied })
              relocked = foldr relock charged targets
          in updateOp key (\old -> old { resolution = Unresolved, repaired = Just (resolution op) }) relocked
    restore target state = (updateEntry target (\e -> e { stable = Nothing, fullHold = True }) state)
      { marks = M.insert target (Watermark (watermark target state) Nothing (generation target state + 1)) (marks state) }
    related op = case resolution op of
      ReplacementObserved a b -> [a, b]
      ReplacementRejected a b -> [a, b]
      _ -> []

-- Duplicate or older views are provisional. A newer view or a conflict
-- advances the generation and invalidates overlapping reads and admissions.
stream :: Key -> Maybe Key -> Maybe UTCTime -> Maybe Observation -> Ledger -> Ledger
stream uid cid time seen l
  | Just t <- time, Just old <- watermark uid l, t < old = l
  | Just _ <- seen, Just (Watermark previous view _) <- M.lookup uid (marks l)
  , time == previous && seen == view = l
  | otherwise = (invalidate uid l)
      { marks = M.insert uid (Watermark high seen (generation uid l + 1)) (marks l)
      , clientVersions = maybe (clientVersions l) (\c -> M.insertWith (+) c 1 (clientVersions l)) cid
      }
  where high = max (watermark uid l) time

gap :: Maybe Key -> Ledger -> Ledger
gap (Just uid) = stream uid Nothing Nothing Nothing
gap Nothing = \l ->
  let dirtied = S.foldr invalidate l (M.keysSet (entries l))
  in dirtied { epoch = epoch l + 1 }

stableProof :: Key -> Terms -> Evidence -> Tick -> Ledger -> Maybe Stable
stableProof uid t raw received l = do
  view <- observation uid t (evidenceOrder raw)
  guard (maybe True (<= orderTime view) (watermark uid l))
  pure (Stable view received (predecessor raw) (successor raw))

lookupEntry :: Key -> Ledger -> Maybe Entry
lookupEntry uid = M.lookup uid . entries

clientVersion :: Key -> Ledger -> Integer
clientVersion cid = fromMaybe 0 . M.lookup cid . clientVersions
