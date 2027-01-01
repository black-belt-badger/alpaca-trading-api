module Main (main) where

import Alpaca.Trading.OrderLifecycle
import Alpaca.Trading.Orders (order)
import Alpaca.Trading.Read (Outcome(..), decodeResponse)
import qualified Alpaca.Trading.TradeUpdates as Updates
import Control.Concurrent
import Control.Exception (AsyncException(ThreadKilled), IOException, bracket, displayException, fromException, try)
import Control.Monad (forM_, unless, void, when)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Char8 as B
import Data.List (isInfixOf)
import qualified Data.Set as S
import Data.Text (Text)
import qualified Data.Text as T
import Fixtures
import qualified Journal
import qualified Ledger
import Lifecycle
import Peer
import System.Directory (getTemporaryDirectory, removePathForcibly)
import System.Environment (getArgs, getExecutablePath)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO (hFlush, hGetLine, stdout)
import System.Posix.Process (exitImmediately)
import System.Posix.Temp (mkdtemp)
import System.Process
import Text.Read (readMaybe)

main :: IO ()
main = do
  isolated
  args <- getArgs
  case args of
    [] -> scratch suite
    ["--ownership-fixture", path] -> ownershipChild path
    ["--interrupted-read-fixture", path, label] -> interruptedReadChild path label
    ["--negative-probe", verb] -> scratch (mutatedSender verb)
    _ -> fail "expected an isolated fixture invocation"
  where
    scratch action = do
      temporary <- getTemporaryDirectory
      bracket (mkdtemp (temporary </> "synthetic-lifecycle.")) removePathForcibly action

isolated :: IO ()
isolated = do
  devices <- drop 2 . lines <$> readFile "/proc/net/dev"
  ipv4 <- drop 1 . lines <$> readFile "/proc/net/route"
  ipv6 <- lines <$> readFile "/proc/net/ipv6_route"
  let names = map (takeWhile (/= ':') . dropWhile (== ' ')) devices
      loopback column row = case column (words row) of
        Just "lo" -> True
        _ -> False
  unless (names == ["lo"] && all (loopback (at 0)) ipv4
    && all (loopback (at 9)) ipv6) (fail "fixture requires a loopback-only network namespace")
  where at n values = case drop n values of x : _ -> Just x; [] -> Nothing

suite :: FilePath -> IO ()
suite root = do
  submitCases root
  replaceCases root
  cancelCases root
  refusalCases root
  permissionCases root
  raceCases root
  interruptCases root
  deadlineCases root
  recoveryCases root
  evidenceCases root
  ownershipCase root
  journalCases root
  reviewRegressions root
  negativeControls root
  putStrLn "PASS lifecycle suite (installed Demo and read-only compatibility run separately)"

submitAck :: WriteReceipt
submitAck = SubmitAcknowledged submitted

replaceAck :: WriteReceipt
replaceAck = ReplaceAcknowledged old replacement

cancelAck :: WriteReceipt
cancelAck = CancelAcknowledged old

goodSubmit, goodReplace :: ByteString
goodSubmit = submitBody "10.000" "new" "false"
goodReplace = newReplacement "new" "0" "false"

submitCases :: FilePath -> IO ()
submitCases root = do
  forM_
    [ ("01-submit", goodSubmit, OrderConfirmed New 0)
    , ("03-extended-rest", submitBody "10.000" "new" "true", Unresolved)
    , ("04-pending-new", submitBody "10" "pending_new" "false", OrderConfirmed PendingNew 0)
    , ("04-unlinked-replaced", submitBody "10.00" "replaced" "false", Unresolved)
    , ("wire-sub-cent-read", submitBody "10.001" "new" "false", Unresolved)
    ] $ \(label, rest, settled) ->
      scenario root label [] [ok post goodSubmit, ok getSubmit rest] (1,0,0,1) $ \r p ->
        withRun r $ \c -> do
          allow <- writable c
          expect "submit receipt" (Recorded submitAck) (writeOp c allow buy)
          checkHold c 10000
          checkResult c buy submitAck Unresolved
          expect "calls before explicit read" [post] (calls p)
          expect "REST settlement" settled (readOp c buy)
          checkResult c buy submitAck settled
          checkHold c 10000
  forM_ ["pending_cancel", "pending_replace"] $ \status -> do
    let pendingOrder = replyOrder submitted "fixture-submit" "10" "10.00" status "2" time2 "false" []
    scenario root ("confirmed-submit-then-" ++ B.unpack status) []
      [ok post goodSubmit, ok getSubmit goodSubmit, ok getSubmit pendingOrder] (1,0,0,2) $ \r _ -> do
        withRun r $ \c -> do
          allow <- writable c
          expect "submit receipt" (Recorded submitAck) (writeOp c allow buy)
          expect "first REST settlement" (OrderConfirmed New 0) (readOp c buy)
          expect "pending REST settlement" Unresolved (readOp c buy)
          checkResult c buy submitAck Unresolved
          checkFloor c submitted 2
          checkHold c 10000
        withRun r $ \c -> do
          checkResult c buy submitAck Unresolved
          checkFloor c submitted 2
          checkHold c 10000
  let extended = submitBody "10.000" "new" "true"
  request <- either (fail . show) pure (order submitted Nothing)
  case (decodeResponse request 200 [] goodSubmit, decodeResponse request 200 [] extended) of
    (Success _ regular, Success _ extra) -> eq "public projections equal" True (regular == extra)
    _ -> fail "public projection failed"
  forM_
    [ ("02-extended-ack", extended)
    , ("wire-missing-hours", submitBody "10" "new" "")
    , ("wire-null-hours", submitBody "10" "new" "null")
    , ("wire-string-hours", submitBody "10" "new" "\"false\"")
    , ("wire-duplicate-hours", B.init goodSubmit <> ",\"extended\\u005fhours\":false}")
    , ("wire-sub-cent-ack", submitBody "10.001" "new" "false")
    , ("wire-exponent", submitBody "1e1" "new" "false")
    , ("wire-overflow", submitBody "1000000000000000000000" "new" "false")
    , ("wire-number-price", replaceBytes "\"10.000\"" "10" goodSubmit)
    , ("wire-fractional-shares", replaceBytes "\"qty\":\"10\"" "\"qty\":\"10.5\"" goodSubmit)
    , ("wire-oversize-body", goodSubmit <> B.replicate 65536 ' ')
    ] $ \(label, body) ->
      scenario root label [] [ok post body] (1,0,0,0) $ \r _ -> withRun r $ \c -> do
        allow <- writable c
        expect "unusable 200" (Recorded OutcomeUnknown) (writeOp c allow buy)
        checkResult c buy OutcomeUnknown Unresolved
        checkHold c 10000
  scenario root "wire-inclusive-entity-cap" [] [ok post padded] (1,0,0,0) $ \r _ ->
    withRun r $ \c -> do
      allow <- writable c
      expect "exact 64 KiB" (Recorded submitAck) (writeOp c allow buy)
  where padded = goodSubmit <> B.replicate (65536 - B.length goodSubmit) ' '

replaceBytes :: ByteString -> ByteString -> ByteString -> ByteString
replaceBytes from to raw =
  let (before, after) = B.breakSubstring from raw
  in if B.null after then error "fixture substitution missing" else before <> to <> B.drop (B.length from) after

replaceCases :: FilePath -> IO ()
replaceCases root = do
  let (originalClient,originalTerms,initialBytes) = seed4
      rejectedBytes = replyOrder replacement "fixture-replace" "4" "15.0" "rejected" "0" time2 "false"
        [("replaces",uuid old),("failed_at",quote time2)]
      filledBytes = replyOrder old "fixture-original" "4" "10.00" "filled" "4" time1 "false"
        [("filled_at",quote time1)]
  initialBuy <- either (fail . show) pure (prepareDayLimitBuy (SubmitLimit originalClient originalTerms))
  initialOrder <- maybe (fail "initial order") pure (trackOrder initialBuy old initialBytes)
  priceChange <- either (fail . show) pure (prepareReplacement initialOrder "fixture-replace" 1500)
  forM_
    [ ("05-replace", goodReplace, oldReplacement "false", ReplacementObserved old replacement, 6000, 0)
    , ("06-rejected-full", rejectedBytes, filledBytes,
        ReplacementRejected old replacement, 4000, 4)
    , ("06-rejected-unordered", newReplacement "rejected" "0" "false", filledBytes,
        Unresolved, 10000, 4)
    , ("06-rejected-reversed", replaceBytes time2 time0 rejectedBytes, filledBytes,
        Unresolved, 10000, 4)
    , ("06-rejected-partial", rejectedBytes, targetBody "4" "partially_filled" "3" time1,
        ReplacementRejected old replacement, 4000, 3)
    , ("replace-successor-partial", newReplacement "partially_filled" "2" "false", oldReplacement "false",
        ReplacementObserved old replacement, 6000, 0)
    , ("replace-predecessor-fill-conflict", goodReplace,
        replaceBytes "\"filled_qty\":\"0\"" "\"filled_qty\":\"1\""
          (replaceBytes "\"filled_avg_price\":null" "\"filled_avg_price\":\"9.80\"" (oldReplacement "false")),
        Unresolved, 10000, 1)
    , ("replace-old-extended-hours", goodReplace, oldReplacement "true", Unresolved, 10000, 0)
    , ("replace-new-extended-hours", newReplacement "new" "0" "true", oldReplacement "false", Unresolved, 10000, 0)
    ] $ \(label, successorBody, predecessorBody, settled, finalHold, floor') ->
      scenario root label [seed4] [ok patch goodReplace, ok getReplacement successorBody, ok getOld predecessorBody]
        (0,1,0,2) $ \r _ -> withRun r $ \c -> do
          allow <- writable c
          -- Exercise the same wire evidence in the public API and the
          -- restartable simulator, independently of the simulator's ledger.
          case confirmReplacement priceChange goodReplace predecessorBody successorBody of
            Nothing -> expect "public unresolved pair" Unresolved (pure settled)
            Just (decision,observedOld,_) -> do
              expect "public pair" settled (pure decision)
              expect "public fills" floor' (pure (cumulativeFill (trackedObservation observedOld)))
          expect "replace receipt" (Recorded replaceAck) (writeOp c allow reprice)
          checkResult c reprice replaceAck Unresolved
          checkHold c 10000
          expect "replace settlement" settled (readOp c reprice)
          checkResult c reprice replaceAck settled
          checkHold c finalHold
          checkFloor c old floor'
  let originalBody = replyOrder old "fixture-submit" "4" "10" "new" "0" time0 "false" []
      replacedBody = replyOrder old "fixture-submit" "4" "10" "replaced" "0" time1 "false"
        [("replaced_by", uuid replacement)]
      originalBuy = (fst buy, SubmitLimit "fixture-submit" (Terms "FIXTURE-A" 4 1000))
      cancelSuccessor = ("cancel-successor", CancelOrder replacement)
      deleteSuccessor = Call "DELETE" "/v2/orders/00000000-0000-4000-8000-000000000003" Nothing
  scenario root "track-successor-with-recorded-pair" []
    [ok post4 originalBody, ok getOld originalBody, ok patch goodReplace, ok getReplacement goodReplace
    , ok getOld replacedBody, Expect deleteSuccessor 0 (Complete 204 "")
    , ok getReplacement (newReplacement "canceled" "2" "false")] (1,1,1,4) $
      \r _ -> withRun r $ \c -> do
        allow <- writable c
        expect "original submit receipt" (Recorded (SubmitAcknowledged old)) (writeOp c allow originalBuy)
        expect "original submit settlement" (OrderConfirmed New 0) (readOp c originalBuy)
        expect "replace receipt" (Recorded replaceAck) (writeOp c allow reprice)
        expect "replacement pair" (ReplacementObserved old replacement) (readOp c reprice)
        expect "submit lookup uses recorded pair and no new budget" (ReplacementObserved old replacement)
          (readOp c originalBuy)
        expect "successor cannot be replaced again" (Refused TargetIneligible)
          (writeOp c allow ("replace-again", ReplaceLimitPrice "second-replacement" replacement 2000))
        expect "successor is independently cancelable" (Recorded (CancelAcknowledged replacement))
          (writeOp c allow cancelSuccessor)
        expect "successor cancellation retains successor fills" (CancelObserved 2) (readOp c cancelSuccessor)
        checkFloor c old 0
        checkFloor c replacement 2
        checkHold c 3000

cancelCases :: FilePath -> IO ()
cancelCases root = do
  forM_ [("07-cancel-partial", "canceled", "3", CancelObserved 3, 3000),
         ("07-fill-wins", "filled", "10", TargetClosed Filled 10, 10000)] $
    \(label, status, qty, settled, finalHold) ->
      scenario root label [seed10] [ackCancel, ok getOld (targetBody "10" status qty time2)]
        (0,0,1,1) $ \r _ -> withRun r $ \c -> do
          allow <- writable c
          expect "cancel receipt" (Recorded cancelAck) (writeOp c allow cancel)
          checkResult c cancel cancelAck Unresolved
          checkHold c 10000
          let partial = frame "partial_fill" (targetBody "10" "partially_filled" "3" time1)
          streamFrame c partial
          streamFrame c partial
          checkHold c 10000
          checkFloor c old 0
          expect "cancel settlement" settled (readOp c cancel)
          checkResult c cancel cancelAck settled
          checkHold c finalHold
  forM_ [False, True] $ \restart ->
    let label = if restart then "08-fill-floor-restart" else "08-fill-floor"
        regression = targetBody "10" "canceled" "1" time1
    in scenario root label [seededPartial] [ackCancel, ok getOld regression]
      (0,0,1,1) $ \r _ -> do
        request <- either (fail . show) pure (order old Nothing)
        case decodeResponse request 200 [] regression of
          Success _ projected -> case Updates.snapshot old projected of
            Just snapshot -> eq "observation projection exposes canceled" "canceled" (Updates.snapshotStatus snapshot)
            Nothing -> fail "missing observation projection"
          _ -> fail "missing read projection"
        let acknowledge c = do
              allow <- writable c
              checkFloor c old 3
              expect "cancel receipt" (Recorded cancelAck) (writeOp c allow cancel)
            verify c = do
              allow <- writable c
              expect "fill floor regression" Unresolved (readOp c cancel)
              checkResult c cancel cancelAck Unresolved
              checkFloor c old 3
              checkHold c 10000
              expect "refuse follow-up buy" (Refused ExposureLimit)
                (writeOp c allow ("different", SubmitLimit "fixture-larger" (Terms "FIXTURE-B" 7 2000)))
        if restart then withRun r acknowledge >> withRun r verify
          else withRun r (\c -> acknowledge c >> verify c)

refusalCases :: FilePath -> IO ()
refusalCases root = do
  let rejectedCode status =
        if status == (403 :: Int) then "{\"code\":403,\"message\":\"fixture refusal\"}"
        else "{\"code\":422,\"message\":\"fixture refusal\"}"
  forM_ [403,422] $ \status ->
    scenario root ("09-submit-" ++ show status) [] [Expect post 0 (Complete status (rejectedCode status))]
      (1,0,0,0) $ \r _ -> withRun r $ \c -> do
        allow <- writable c
        expect "definitive refusal" (Recorded (RequestRejected status)) (writeOp c allow buy)
        checkResult c buy (RequestRejected status) Unresolved
        checkHold c 0
  scenario root "09-lifecycle-rejection" [] [ok post goodSubmit, ok getSubmit (submitBody "10" "rejected" "false")]
    (1,0,0,1) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "request acknowledged" (Recorded submitAck) (writeOp c allow buy)
      expect "later lifecycle rejection" (OrderConfirmed Rejected 0) (readOp c buy)
      checkResult c buy submitAck (OrderConfirmed Rejected 0)
      checkHold c 0
  scenario root "09-cancel-422" [seed10] [Expect delete 0 (Complete 422 (rejectedCode 422))]
    (0,0,1,0) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "cancel refused definitively" (Recorded (RequestRejected 422)) (writeOp c allow cancel)
      checkResult c cancel (RequestRejected 422) Unresolved
      expect "fresh cancel without a stable read" (Refused StaleEvidence) (writeOp c allow ("another-cancel", CancelOrder old))
      checkHold c 10000
  scenario root "cancel-422-separately-refresh" [seed10]
    [Expect delete 0 (Complete 422 (rejectedCode 422)), ok getOld (targetBody "10" "new" "0" time1), ackCancel]
    (0,0,2,1) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "cancel refusal" (Recorded (RequestRejected 422)) (writeOp c allow cancel)
      expect "refresh neither settles nor replays refused cancel" Unresolved (readOp c cancel)
      expect "new ID with refreshed target evidence" (Recorded cancelAck)
        (writeOp c allow ("new-cancel", CancelOrder old))
      checkHold c 10000
  scenario root "unexpected-patch-refusal" [seed4] [Expect patch 0 (Complete 422 (rejectedCode 422))]
    (0,1,0,0) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "unexpected PATCH error" (Recorded OutcomeUnknown) (writeOp c allow reprice)
      checkHold c 10000

permissionCases :: FilePath -> IO ()
permissionCases root =
  scenario root "10-permission-policy-dry" [seededPartial] [] (0,0,0,0) $ \r _ -> withRun r $ \c -> do
    case grantRead c True of
      Nothing -> fail "read-only permission missing"
      Just _ -> expect "read permission gives no write permission" (Refused PermissionDenied) (writeOp c Nothing buy)
    denied <- grantWrite c False 30000 [Submit] ["FIXTURE-A"]
    expect "disabled write permission" (Refused PermissionDenied) (writeOp c denied buy)
    allowed <- writable c
    let small = SubmitLimit "fixture-small" (Terms "FIXTURE-A" 1 1000)
    expect "dry preview" DryRun (write c allowed Dry "dry" small pending)
    expect "no durable operation for dry run" Nothing (result c "dry")
    let expired = 100
    short <- grantWrite c True expired [Submit] ["FIXTURE-A"]
    tick c expired
    expect "expired" (Refused PermissionDenied) (writeOp c short buy)
    onlySubmit <- grantWrite c True 2000 [Submit] ["FIXTURE-A"]
    expect "verb scope" (Refused PermissionDenied) (writeOp c onlySubmit cancel)
    let badTerms =
          [ Terms "OUTSIDE" 1 1000, Terms "FIXTURE-A" 0 1000, Terms "FIXTURE-A" (-1) 1000
          , Terms "FIXTURE-A" 11 1000, Terms "FIXTURE-A" 1 0, Terms "FIXTURE-A" 1 (-1000)
          , Terms "FIXTURE-A" 1 2001, Terms "FIXTURE-A" 1 (10 ^ (100 :: Int))
          , Terms "FIXTURE-A" 10 1600
          ]
    forM_ badTerms $ \t -> expect "invalid terms" (Refused InvalidIntent)
      (writeOp c allowed ("valid", SubmitLimit "fixture-client" t))
    eq "nonfinite cannot be expressed as a typed price" Nothing (readMaybe "Infinity" :: Maybe Integer)
    expect "ineligible partially-filled replace" (Refused TargetIneligible) (writeOp c allowed reprice)
    expect "unowned target" (Refused TargetIneligible) (writeOp c allowed ("unowned", CancelOrder submitted))
    expect "invalid operation ID" (Refused InvalidIntent) (writeOp c allowed ("has space", small))
    expect "invalid client ID" (Refused InvalidIntent)
      (writeOp c allowed ("client", SubmitLimit "Unicode-é" (Terms "FIXTURE-A" 1 1000)))
    checkHold c 10000

-- Caller threads enter the same journal while the first caller is paused
-- after admission, using MVars to establish the winning schedule exactly.
blocked :: Boundary -> ((Boundary -> IO ()) -> IO a)
  -> (ThreadId -> IO () -> IO (Either String a) -> IO b) -> IO b
blocked boundary action inspectRace = do
  reached <- newEmptyMVar
  resume <- newEmptyMVar
  done <- newEmptyMVar
  let pause point = if point == boundary then putMVar reached () >> takeMVar resume else pure ()
  worker <- forkFinally (action pause) $ \finished ->
    putMVar done (either interrupted Right finished)
  let interruptedError = takeMVar done
  takeMVar reached
  inspectRace worker (putMVar resume ()) interruptedError
  where
    interrupted err = Left $ case fromException err of
      Just ThreadKilled -> "thread killed"
      _ -> displayException err

raceCases :: FilePath -> IO ()
raceCases root = do
  forM_ [False, True] $ \identical ->
      scenario root (if identical then "11-same-identity" else "11-exposure-race")
      [] [ok post goodSubmit] (1,0,0,0) $ \r _ -> do
        withRun r $ \c -> do
          allow <- writable c
          let first = write c allow Execute (fst buy) (snd buy)
              other = ("other", SubmitLimit "fixture-other" (Terms "FIXTURE-A" 10 1000))
          blocked BeforeMarker first $ \_ resume finishFirst -> do
            expect "serialized admission"
              (if identical then Pending else Refused ExposureLimit)
              (writeOp c allow (if identical then buy else other))
            expect "client ID belonging to the pending intent" (Refused IdentityConflict)
              (writeOp c allow ("duplicate-client", snd buy))
            resume
            expect "winning submit" (Right (Recorded submitAck)) finishFirst
        withRun r $ \c -> do
          expect "idempotent receipt after restart without a permit" (Recorded submitAck)
            (writeOp c Nothing buy)
          let changed = (fst buy, SubmitLimit "fixture-submit" (Terms "FIXTURE-A" 9 1000))
          expect "permanent operation binding without a permit" (Refused IdentityConflict)
            (writeOp c Nothing changed)
          allow <- writable c
          tick c 30000
          expect "idempotent receipt after permit expiry" (Recorded submitAck) (writeOp c allow buy)
          expect "permanent operation binding after permit expiry" (Refused IdentityConflict)
            (writeOp c allow changed)
          expect "expired permit cannot admit a fresh intent" (Refused PermissionDenied)
            (writeOp c allow ("fresh-id", SubmitLimit "fresh-client" (Terms "FIXTURE-A" 1 1000)))
          checkHold c 10000
  scenario root "11-target-race" [seed4] [ok patch goodReplace] (0,1,0,0) $ \r _ -> withRun r $ \c -> do
    allow <- writable c
    blocked BeforeMarker (write c allow Execute (fst reprice) (snd reprice)) $ \_ resume finishReplace -> do
      expect "cancel blocked by replace lock" (Refused TargetLocked) (writeOp c allow cancel)
      resume
      expect "winning replace" (Right (Recorded replaceAck)) finishReplace
    checkHold c 10000

interruptCases :: FilePath -> IO ()
interruptCases root = do
  forM_
    [ ("12-interrupt-admitted", BeforeMarker, [], (0,0,0,0), NotDispatched, 0)
    , ("12-interrupt-marker", BeforeCall, [], (0,0,0,0), OutcomeUnknown, 10000)
    , ("12-interrupt-receipt", BeforeReceipt, [ok post goodSubmit], (1,0,0,0), OutcomeUnknown, 10000)
    ] $ \(label, boundary, script, counts, recovered, held) ->
      scenario root label [] script counts $ \r _ -> do
        withRun r $ \c -> do
          allow <- writable c
          blocked boundary (write c allow Execute (fst buy) (snd buy)) $ \worker _ finished -> do
            throwTo worker ThreadKilled
            expect "interruption reaches caller" (Left "thread killed") finished
        withRun r $ \c -> do
          allow <- writable c
          expect "recovered outcome without dispatch" (Recorded recovered) (writeOp c allow buy)
          checkResult c buy recovered Unresolved
          checkHold c held
  scenario root "12-revoked-before-marker" [seed4] [] (0,0,0,0) $ \r _ -> withRun r $ \c -> do
    allow <- writable c
    expect "pre-marker revocation" (Recorded NotDispatched)
      (write c allow Execute (fst reprice) (snd reprice) (atBoundary BeforeMarker (revoke c)))
    expect "pre-dispatch receipt survives revocation" (Recorded NotDispatched) (writeOp c allow reprice)
    expect "revocation preserves the binding for a changed intent" (Refused IdentityConflict)
      (writeOp c allow (fst reprice, ReplaceLimitPrice "fixture-replace" old 1400))
    checkHold c 4000
    checkResult c reprice NotDispatched Unresolved
    renewed <- writable c
    expect "target lock released" DryRun (write c renewed Dry (fst cancel) (snd cancel) pending)
  scenario root "dispatch-attributable-gap" [seed4] [] (0,0,0,0) $ \r _ -> withRun r $ \c -> do
    allow <- writable c
    expect "new generation prevents handoff" (Recorded NotDispatched)
      (write c allow Execute (fst reprice) (snd reprice) (atBoundary BeforeMarker (gapFrame c (Just old))))
    checkHold c 4000

atBoundary :: Boundary -> IO () -> Boundary -> IO ()
atBoundary boundary action point = if boundary == point then action else pure ()

deadlineCases :: FilePath -> IO ()
deadlineCases root = do
  forM_ [(BeforeMarker, 30000), (BeforeMarker, 30100), (BeforeCall, 30000), (BeforeCall, 30100)] $
    \(boundary, end) ->
      scenario root ("13-" ++ show boundary ++ "-" ++ show end) [seed4] [] (0,0,0,0) $ \r _ ->
        withRun r $ \c -> do
          tick c 1000
          allow <- writable c
          tick c 29900
          let pause BeforeMarker | boundary == BeforeCall = tick c 29950
              pause point = atBoundary boundary (tick c end) point
              response = if boundary == BeforeMarker then NotDispatched else OutcomeUnknown
          expect "evidence boundary outcome" (Recorded response)
            (write c allow Execute (fst reprice) (snd reprice) pause)
          checkResult c reprice response Unresolved
          checkHold c (if boundary == BeforeMarker then 4000 else 10000)
          expect "target lock outcome" (Refused (if boundary == BeforeMarker then StaleEvidence else TargetLocked))
            (writeOp c allow cancel)
  forM_ [(BeforeMarker, NotDispatched), (BeforeCall, OutcomeUnknown)] $ \(boundary, response) ->
    scenario root ("dispatch-limit-" ++ show boundary) [] [] (0,0,0,0) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "admission dispatch deadline is exclusive" (Recorded response)
        (write c allow Execute (fst buy) (snd buy) (atBoundary boundary (tick c 1000)))
      checkHold c (if response == NotDispatched then 0 else 10000)
  scenario root "write-completion-deadline-from-marker" [] [Expect post 1100 (Complete 200 goodSubmit)]
    (1,0,0,0) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "write completes exactly two seconds after handoff marker" (Recorded OutcomeUnknown)
        (write c allow Execute (fst buy) (snd buy) (atBoundary BeforeCall (tick c 900)))
      checkHold c 10000
  scenario root "capability-expiry-after-dispatch" [] [ok post goodSubmit, ok findSubmit goodSubmit]
    (1,0,0,1) $ \r _ -> withRun r $ \c -> do
      allow <- grantWrite c True 100 [Submit] ["FIXTURE-A"]
      expect "completion after capability expiry" (Recorded OutcomeUnknown)
        (write c allow Execute (fst buy) (snd buy) (atBoundary BeforeReceipt (tick c 100)))
      expect "write access cannot reconcile" Unresolved (reconcile c Nothing (fst buy) pending)
      expect "separate read after write expiry" (OrderConfirmed New 0) (readOp c buy)
      checkResult c buy OutcomeUnknown (OrderConfirmed New 0)
      checkHold c 10000
  scenario root "evidence-expiry-only-limits-send" [seed4]
    [Expect patch 100 (Complete 200 goodReplace)] (0,1,0,0) $ \r _ -> withRun r $ \c -> do
      tick c 1000
      allow <- writable c
      tick c 29900
      expect "completed after stable-evidence expiry" (Recorded replaceAck)
        (write c allow Execute (fst reprice) (snd reprice) (atBoundary BeforeCall (tick c 29999)))
      checkHold c 10000

recoveryCases :: FilePath -> IO ()
recoveryCases root = do
  let lateSubmit = Expect post 2000 (Complete 200 goodSubmit)
  scenario root "14-timeout-404" []
    [lateSubmit, Expect findSubmit 1000 (Complete 200 goodSubmit), Expect findSubmit 0 (Complete 404 "")]
    (1,0,0,2) $ \r _ -> do
      withRun r $ \c -> do
        allow <- writable c
        expect "post-call timeout" (Recorded OutcomeUnknown) (writeOp c allow buy)
        expect "first lookup timeout" Unresolved (readOp c buy)
        expect "404 conveys no settlement" Unresolved (readOp c buy)
        tick c 8000
      withRun r $ \c -> do
        allow <- writable c
        expect "no renewed budget" Unresolved (readOp c buy)
        expect "same intent no replay" (Recorded OutcomeUnknown) (writeOp c allow buy)
        expect "different intent blocked" (Refused WritesStopped)
          (writeOp c allow ("fresh", SubmitLimit "fixture-fresh" (Terms "FIXTURE-B" 1 1000)))
        checkHold c 10000
  scenario root "14-no-read-permission" [] [lateSubmit] (1,0,0,0) $ \r _ -> withRun r $ \c -> do
    allow <- writable c
    expect "post-call outcome" (Recorded OutcomeUnknown) (writeOp c allow buy)
    expect "no GET without opt-in" Unresolved (reconcile c Nothing (fst buy) pending)
    checkHold c 10000
  scenario root "14-matching-discovery" [] [lateSubmit, ok findSubmit goodSubmit] (1,0,0,1) $ \r _ -> withRun r $ \c -> do
    allow <- writable c
    expect "post-call outcome" (Recorded OutcomeUnknown) (writeOp c allow buy)
    expect "stable lookup" (OrderConfirmed New 0) (readOp c buy)
    checkResult c buy OutcomeUnknown (OrderConfirmed New 0)
    checkHold c 10000
  forM_ [False, True] $ \broken -> do
    let predecessorBody = if broken then targetBody "4" "replaced" "0" time1 else oldReplacement "false"
        settled = if broken then Unresolved else ReplacementObserved old replacement
    scenario root (if broken then "15-lost-replace-broken-link" else "15-lost-replace") [seed4]
      [Expect patch 0 Lost, ok findReplacement goodReplace, ok getOld predecessorBody]
      (0,1,0,2) $ \r _ -> withRun r $ \c -> do
        allow <- writable c
        expect "replace loss" (Recorded OutcomeUnknown) (writeOp c allow reprice)
        expect "pair settlement" settled (readOp c reprice)
        checkResult c reprice OutcomeUnknown settled
        checkHold c (if broken then 10000 else 6000)
  scenario root "15-lost-cancel" [seededPartial]
    [Expect delete 0 Lost, ok getOld (targetBody "10" "canceled" "3" time2)] (0,0,1,1) $
    \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "cancel loss" (Recorded OutcomeUnknown) (writeOp c allow cancel)
      expect "cancel settlement by original UUID" (CancelObserved 3) (readOp c cancel)
      checkResult c cancel OutcomeUnknown (CancelObserved 3)
      checkHold c 3000
  scenario root "17-late-write-and-late-read" []
    [Expect post 2001 (Complete 200 goodSubmit), Expect findSubmit 1200 (Complete 200 goodSubmit)
    , Expect findSubmit 200 (Complete 200 goodSubmit)] (1,0,0,2) $ \r p -> withRun r $ \c -> do
      allow <- writable c
      expect "late POST" (Recorded OutcomeUnknown) (writeOp c allow buy)
      expect "no implicit read" [post] (calls p)
      expect "first GET times out" Unresolved (readOp c buy)
      tick c 6900
      expect "second GET misses end of one window" Unresolved (readOp c buy)
      expect "second GET exhausted last launch" Unresolved (readOp c buy)
      checkResult c buy OutcomeUnknown Unresolved
      checkHold c 10000

evidenceCases :: FilePath -> IO ()
evidenceCases root = do
  let partial = targetBody "10" "partially_filled" "3" time1
      canceled = targetBody "10" "canceled" "3" time1
      conflict = targetBody "10" "filled" "10" time1
  forM_
    [ ("16-stale-correction", targetBody "10" "canceled" "3" time0, Unresolved, 10000)
    , ("16-incomplete-correction", "{\"extended_hours\":false}", Unresolved, 10000)
    , ("16-stable-correction", canceled, CancelObserved 3, 3000)
    ] $ \(label, second, settled, held) ->
      scenario root label [seed10] [ackCancel, ok getOld canceled, ok getOld second] (0,0,1,2) $
        \r _ -> withRun r $ \c -> do
          allow <- writable c
          expect "cancel ack" (Recorded cancelAck) (writeOp c allow cancel)
          let overlap = streamFrame c (frame "partial_fill" partial) >> streamFrame c (frame "fill" conflict)
          expect "overlapped read" Unresolved
            (reconcile c (grantRead c True) (fst cancel) (atBoundary DuringRead overlap))
          checkHold c 10000
          expect "second read" settled (readOp c cancel)
          checkResult c cancel cancelAck settled
          checkHold c held
  forM_ [False, True] $ \attributableGap ->
    scenario root (if attributableGap then "released-hold-gap" else "18-reopen-released-hold") [seed10]
      [ackCancel, ok getOld canceled, ok getOld canceled] (0,0,1,2) $ \r _ -> withRun r $ \c -> do
        allow <- writable c
        expect "cancel ack" (Recorded cancelAck) (writeOp c allow cancel)
        expect "confirmed cancel" (CancelObserved 3) (readOp c cancel)
        checkHold c 3000
        if attributableGap then gapFrame c (Just old) else streamFrame c (frame "fill" conflict)
        checkHold c 10000
        checkFloor c old 3
        checkResult c cancel cancelAck Unresolved
        expect "new write stopped" (Refused WritesStopped)
          (writeOp c allow ("fresh", SubmitLimit "fixture-fresh" (Terms "FIXTURE-B" 1 1000)))
        expect "stable re-confirmation within original read budget" (CancelObserved 3) (readOp c cancel)
        checkResult c cancel cancelAck (CancelObserved 3)
        checkHold c 3000
  scenario root "invalidation-can-exceed-exposure-cap" [seed10]
    [ackCancel, ok getOld canceled, ok post goodSubmit, ok getOld canceled] (1,0,1,2) $
      \r _ -> withRun r $ \c -> do
        allow <- writable c
        expect "cancel ack" (Recorded cancelAck) (writeOp c allow cancel)
        expect "confirmed cancel" (CancelObserved 3) (readOp c cancel)
        expect "second order fits before conflict" (Recorded submitAck) (writeOp c allow buy)
        checkHold c 13000
        streamFrame c (frame "fill" conflict)
        checkHold c 20000
        expect "restored hold stops admissions" (Refused WritesStopped)
          (writeOp c allow ("another", SubmitLimit "fixture-other" (Terms "FIXTURE-A" 1 1000)))
        expect "re-read retains confirmed fills" (CancelObserved 3) (readOp c cancel)
        checkHold c 13000
  forM_ [("19-overfill", "canceled", "11"), ("19-incomplete-fill", "filled", "3")] $
    \(label, status, qty) ->
      scenario root label [seed10] [ackCancel, ok getOld (targetBody "10" status qty time2)]
        (0,0,1,1) $ \r _ -> withRun r $ \c -> do
          allow <- writable c
          expect "cancel ack" (Recorded cancelAck) (writeOp c allow cancel)
          expect "conflicting cumulative quantity" Unresolved (readOp c cancel)
          checkHold c 10000
          checkFloor c old 0
  scenario root "19-uuid-collision" [seed4]
    [ok post4 (replyOrder old "fixture-submit" "4" "10" "new" "0" time1 "false" [])]
    (1,0,0,0) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "UUID already bound" (Recorded OutcomeUnknown)
        (writeOp c allow (fst buy, SubmitLimit "fixture-submit" (Terms "FIXTURE-A" 4 1000)))
      checkHold c 8000
      expect "collision stops writes" (Refused WritesStopped) (writeOp c allow cancel)
  scenario root "discovery-generation-race" []
    [Expect post 0 Lost, ok findSubmit goodSubmit, ok findSubmit goodSubmit] (1,0,0,2) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "post-call outcome" (Recorded OutcomeUnknown) (writeOp c allow buy)
      expect "relevant before-UUID update invalidates discovery" Unresolved
        (reconcile c (grantRead c True) (fst buy) (atBoundary DuringRead (streamFrame c (frame "new" goodSubmit))))
      checkHold c 10000
      expect "next stable lookup" (OrderConfirmed New 0) (readOp c buy)
  scenario root "replacement-pair-generation-race" [seed4]
    [ok patch goodReplace, ok getReplacement goodReplace, ok getOld (oldReplacement "false")]
    (0,1,0,2) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "replace ack" (Recorded replaceAck) (writeOp c allow reprice)
      readTurns <- newMVar (0 :: Int)
      let race = do
            n <- modifyMVar readTurns (\n -> pure (n + 1, n + 1))
            if n == 2 then gapFrame c (Just replacement) else pure ()
      expect "pair rechecks first snapshot" Unresolved
        (reconcile c (grantRead c True) (fst reprice) (atBoundary DuringRead race))
      checkHold c 10000
  scenario root "working-read-advances-floor" [seed10]
    [ackCancel, ok getOld partial, ok getOld (targetBody "10" "canceled" "1" time2)]
    (0,0,1,2) $ \r _ -> do
      withRun r $ \c -> do
        allow <- writable c
        expect "cancel ack" (Recorded cancelAck) (writeOp c allow cancel)
        expect "working read does not settle cancel" Unresolved (readOp c cancel)
        checkFloor c old 3
        checkHold c 10000
      withRun r $ \c -> do
        expect "persisted floor rejects lower fill" Unresolved (readOp c cancel)
        checkFloor c old 3
        checkHold c 10000
  forM_ [401,403,429] $ \status ->
    scenario root ("read-stop-" ++ show status) [] [Expect post 0 Lost, Expect findSubmit 0 (Complete status "")]
      (1,0,0,1) $ \r _ -> withRun r $ \c -> do
        allow <- writable c
        expect "submit response lost" (Recorded OutcomeUnknown) (writeOp c allow buy)
        expect "read stopped" Unresolved (readOp c buy)
        expect "read budget cannot bypass stop" Unresolved (readOp c buy)
        checkHold c 10000
  scenario root "read-success-with-exhausted-quota" [] [Expect post 0 Lost,
    Expect findSubmit 0 (CompleteWithHeaders 200 [("X-RateLimit-Remaining", "0")] goodSubmit)]
    (1,0,0,1) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "submit response lost" (Recorded OutcomeUnknown) (writeOp c allow buy)
      expect "stable success before quota stop" (OrderConfirmed New 0) (readOp c buy)
      expect "quota stop suppresses new writes" (Refused WritesStopped)
        (writeOp c allow ("fresh", SubmitLimit "fixture-fresh" (Terms "FIXTURE-B" 1 1000)))
      checkHold c 10000

post4 :: Call
post4 = jsonCall "POST" "/v2/orders"
  "{\"symbol\":\"FIXTURE-A\",\"qty\":\"4\",\"limit_price\":\"10.00\",\"side\":\"buy\",\"type\":\"limit\",\"time_in_force\":\"day\",\"order_class\":\"simple\",\"extended_hours\":false,\"client_order_id\":\"fixture-submit\"}"

ownershipLabel :: String
ownershipLabel = "20-exclusive-owner"

ownershipChild :: FilePath -> IO ()
ownershipChild path = do
  scripted <- peer []
  let r = run path ownershipLabel scripted
  withRun r $ \c -> do
    allow <- writable c
    let atMarker = putStrLn "durable marker" >> hFlush stdout >> void getLine
    void (write c allow Execute (fst buy) (snd buy) (atBoundary BeforeCall atMarker))
  fail "ownership fixture should have been terminated at the marker"

-- Exit without unwinding the coordinator so recovery must use the
-- persisted read ticket. The child checks the call crossed the peer.
interruptedReadChild :: FilePath -> String -> IO ()
interruptedReadChild path label = do
  scripted <- peer [Expect getOld 0 (IncompleteStatus 200)]
  withRun (run path label scripted) $ \c -> do
    let atRead = do
          expect "child launched the final GET" [getOld] (calls scripted)
          when (label == "crashed-settled-cancel-stale") (streamFrame c cancelReadOverlap)
          exitImmediately (ExitFailure 23)
    void (reconcile c (grantRead c True) (fst cancel) (atBoundary DuringRead atRead))
  fail "read fixture should have exited at the read boundary"

cancelReadOverlap :: ByteString
cancelReadOverlap = frame "new"
  (replyOrder submitted "fixture-original" "10" "10" "new" "0" time2 "false" [])

ownershipCase :: FilePath -> IO ()
ownershipCase root =
  scenario root ownershipLabel [] [] (0,0,0,0) $ \r _ -> do
    executable <- getExecutablePath
    let child = (proc executable ["--ownership-fixture", root </> ownershipLabel])
          { std_in = CreatePipe, std_out = CreatePipe }
    withCreateProcess child $ \_ output _ process -> do
      case output of
        Just handle -> expect "child after marker and before the peer" "durable marker" (hGetLine handle)
        Nothing -> fail "child stdout unavailable"
      expect "second process refused while old dispatcher lives"
        (Left OwnerUnavailable) (withCoordinator r (const (pure ())))
      terminateProcess process
      status <- waitForProcess process
      eq "prior dispatcher terminated" True (status /= ExitSuccess)
    withRun r $ \c -> do
      allow <- writable c
      expect "recover persisted marker without invoking peer" (Recorded OutcomeUnknown) (writeOp c allow buy)
      checkResult c buy OutcomeUnknown Unresolved
      checkHold c 10000

journalCases :: FilePath -> IO ()
journalCases root = do
  scenario root "21-missing-journal" [] [] (0,0,0,0) $ \r _ -> withRun r $ \c -> do
    allow <- writable c
    removePathForcibly (root </> "21-missing-journal" </> "journal")
    expect "missing journal" (Refused JournalUnavailable) (writeOp c allow buy)
    expect "reopen with missing journal" (Left OwnerUnavailable) (withCoordinator r (const (pure ())))
  scenario root "journal-corrupt" [] [] (0,0,0,0) $ \r _ -> do
    B.appendFile (root </> "journal-corrupt" </> "journal") "corruption"
    expect "corrupt journal fails closed" (Left InvalidJournal) (withCoordinator r (const (pure ())))
  scenario root "journal-wrong-run" [] [] (0,0,0,0) $ \_ scripted -> do
    let wrong = run (root </> "journal-wrong-run") "different-run" scripted
    expect "run mismatch" (Left InvalidJournal) (withCoordinator wrong (const (pure ())))
  scenario root "21-reconciliation-expired" [] [Expect post 0 Lost, Expect findSubmit 1000 Lost]
    (1,0,0,1) $ \r p -> withRun r $ \c -> do
      allow <- writable c
      expect "submit response lost" (Recorded OutcomeUnknown) (writeOp c allow buy)
      expect "initial lookup" Unresolved (readOp c buy)
      tick c 5000
      expect "deadline before second launch" Unresolved (readOp c buy)
      expect "only initial lookup" [post, findSubmit] (calls p)
      checkHold c 10000
  scenario root "reconciliation-interrupted-restart" [] [Expect post 0 Lost, ok findSubmit goodSubmit]
    (1,0,0,1) $ \r _ -> do
      withRun r $ \c -> do
        allow <- writable c
        expect "submit response lost" (Recorded OutcomeUnknown) (writeOp c allow buy)
        blocked DuringRead (reconcile c (grantRead c True) (fst buy)) $ \worker _ finished -> do
          expect "one read at a time" Unresolved (readOp c buy)
          throwTo worker ThreadKilled
          expect "reconciliation interruption" (Left "thread killed") finished
      withRun r $ \c -> do
        expect "restart exhausts interrupted read budget" Unresolved (readOp c buy)
        checkResult c buy OutcomeUnknown Unresolved
        checkHold c 10000
  forM_ [4999, 5000] $ \at -> do
    let remainingRead = at < 5000
        expected = if remainingRead then OrderConfirmed New 0 else Unresolved
        script = [Expect post 0 Lost, ok findSubmit goodSubmit]
          ++ [ok findSubmit goodSubmit | remainingRead]
    scenario root ("reconciliation-interrupted-live-" ++ show at) [] script
      (1,0,0,if remainingRead then 2 else 1) $ \r _ -> withRun r $ \c -> do
        allow <- writable c
        expect "submit response lost" (Recorded OutcomeUnknown) (writeOp c allow buy)
        blocked DuringRead (reconcile c (grantRead c True) (fst buy)) $ \worker _ finished -> do
          throwTo worker ThreadKilled
          expect "reconciliation interruption" (Left "thread killed") finished
        checkResult c buy OutcomeUnknown Unresolved
        tick c at
        expect "same owner still uses the original window" expected (readOp c buy)
        expect "interrupted launch still counts" expected (readOp c buy)
        checkResult c buy OutcomeUnknown expected
        checkHold c 10000
  scenario root "21-dispatch-ceiling" [] [] (0,0,0,0) $ \r _ -> withRun r $ \c -> do
    allow <- writable c
    let small id' = SubmitLimit id' (Terms "FIXTURE-A" 1 1000)
    forM_ (zip [1000,2000..8000] ["a","b","c","d","e","f","g","h"]) $ \(deadline, id') ->
      expect "admission consumes budget even when dispatch suppressed" (Recorded NotDispatched)
        (write c allow Execute id' (small id') (atBoundary BeforeMarker (tick c deadline)))
    expect "ninth admission" (Refused DispatchLimit) (writeOp c allow ("ninth", small "ninth"))
    checkHold c 0
  let unresolvedId = ["p1","p2","p3","p4"] :: [Text]
      small cid = SubmitLimit cid (Terms "FIXTURE-A" 1 1000)
      postSmall cid = jsonCall "POST" "/v2/orders" $
        "{\"symbol\":\"FIXTURE-A\",\"qty\":\"1\",\"limit_price\":\"10.00\",\"side\":\"buy\",\"type\":\"limit\",\"time_in_force\":\"day\",\"order_class\":\"simple\",\"extended_hours\":false,\"client_order_id\":"
        <> uuid cid <> "}"
      uidFor suffix = "00000000-0000-4000-8000-00000000001" <> suffix
      steps = [ok (postSmall cid) (replyOrder (uidFor suffix) (B.pack (T.unpack cid))
                "1" "10" "new" "0" time1 "false" [])
              | (cid, suffix) <- zip unresolvedId ["1","2","3","4"]]
  scenario root "21-unresolved-ceiling" [] steps
    (4,0,0,0) $ \r p -> withRun r $ \c -> do
      allow <- writable c
      forM_ (zip unresolvedId ["1","2","3","4"]) $ \(cid, suffix) ->
        expect "acknowledged but unresolved" (Recorded (SubmitAcknowledged (uidFor suffix)))
          (writeOp c allow (cid, small cid))
      expect "fifth unresolved operation" (Refused UnresolvedLimit) (writeOp c allow ("fifth", small "fifth"))
      expect "no additional dispatch" (map postSmall unresolvedId) (calls p)
      checkHold c 4000

-- Exercise the peer with the candidate on the observed side of the
-- comparison. The separate sender probe makes the same mutation in a
-- disposable build, while keeping these literal expectations fixed.
negativeControls :: FilePath -> IO ()
negativeControls _ = do
  forM_
    [ ("negative-post-raw-cents", post,
        jsonCall "POST" "/v2/orders" "{\"symbol\":\"FIXTURE-A\",\"qty\":\"10\",\"limit_price\":\"1000\",\"side\":\"buy\",\"type\":\"limit\",\"time_in_force\":\"day\",\"order_class\":\"simple\",\"extended_hours\":false,\"client_order_id\":\"fixture-submit\"}",
        goodSubmit, (1,0,0,0))
    , ("negative-patch-raw-cents", patch,
        jsonCall "PATCH" "/v2/orders/00000000-0000-4000-8000-000000000001"
          "{\"limit_price\":\"1500\",\"client_order_id\":\"fixture-replace\"}",
        goodReplace, (0,1,0,0))
    ] $ \(label, correct, wrong, body, counts) -> do
      scripted <- peer [ok correct body]
      rejectedPrice (dispatch scripted wrong)
      checkCounts scripted counts
      putStrLn ("PASS " ++ label)

mutatedSender :: String -> FilePath -> IO ()
mutatedSender verb root = case verb of
  "post" -> probe [] buy post goodSubmit (1,0,0,0)
  "patch" -> probe [seed4] reprice patch goodReplace (0,1,0,0)
  _ -> fail "unknown sender probe"
  where
    probe seeds command expected body counts =
      scenario root ("sender-mutant-" ++ verb) seeds [ok expected body] counts $ \r _ ->
        withRun r $ \c -> do
          allow <- writable c
          rejectedPrice (writeOp c allow command)

rejectedPrice :: IO a -> IO ()
rejectedPrice action = do
  failure <- try (void action) :: IO (Either IOException ())
  case failure of
    Left err -> eq "peer assertion failed specifically on limit_price" True
      ("script mismatch [\"limit_price\"]" `isInfixOf` displayException err)
    Right () -> fail "raw-cent negative control reached reply"

reviewRegressions :: FilePath -> IO ()
reviewRegressions root = do
  let submitFour = (fst buy, SubmitLimit "fixture-submit" (Terms "FIXTURE-A" 4 1000))
      replaceFour = (fst reprice, ReplaceLimitPrice "fixture-replace" submitted 1500)
      openFour = replyOrder submitted "fixture-submit" "4" "10.00" "new" "0" time1 "false" []
  forM_ [("filled", "4", Filled, 4, 4000), ("canceled", "2", Canceled, 2, 2000)] $
    \(state, rawFill, status, fill, charge) -> do
      let terminalFour = replyOrder submitted "fixture-submit" "4" "10.00" state rawFill time2 "false" []
      scenario root ("terminal-submit-read-before-replace-marker-" ++ B.unpack state) []
        [ok post4 openFour, ok getSubmit openFour, ok getSubmit terminalFour] (1,0,0,2) $
        \r p -> withRun r $ \c -> do
          allow <- writable c
          expect "submit ack" (Recorded submitAck) (writeOp c allow submitFour)
          expect "working target" (OrderConfirmed New 0) (readOp c submitFour)
          blocked BeforeMarker (write c allow Execute (fst replaceFour) (snd replaceFour)) $
            \_ resume finishReplace -> do
              checkHold c 10000
              expect "terminal target" (OrderConfirmed status fill) (readOp c submitFour)
              checkResult c submitFour submitAck (OrderConfirmed status fill)
              checkFloor c submitted fill
              checkHold c (charge + 6000)
              expect "replacement lock remains while admitted" (Refused TargetLocked)
                (writeOp c allow (fst cancel, CancelOrder submitted))
              resume
              expect "stale admission cannot dispatch" (Right (Recorded NotDispatched)) finishReplace
          checkResult c replaceFour NotDispatched Unresolved
          checkHold c charge
          expect "released lock leaves terminal target ineligible" (Refused TargetIneligible)
            (writeOp c allow (fst cancel, CancelOrder submitted))
          expect "exact history with zero PATCHes" [post4, getSubmit, getSubmit] (calls p)

  let patchFour = jsonCall "PATCH" "/v2/orders/00000000-0000-4000-8000-000000000002"
        "{\"limit_price\":\"15.00\",\"client_order_id\":\"fixture-replace\"}"
      successorFour = replyOrder replacement "fixture-replace" "4" "15.00" "new" "0" time1 "false"
        [("replaces", uuid submitted)]
      canceledFour = replyOrder submitted "fixture-submit" "4" "10.00" "canceled" "0" time2 "false" []
      ack = ReplaceAcknowledged submitted replacement
      cancelSubmitted = (fst cancel, CancelOrder submitted)
      deleteSubmitted = Call "DELETE" "/v2/orders/00000000-0000-4000-8000-000000000002" Nothing
      partial quantity = replyOrder submitted "fixture-submit" quantity "10.00" "partially_filled" "2" time2 "false" []
  forM_
    [ ("cancel", buy, post, goodSubmit, partial "10", cancelSubmitted,
       Expect deleteSubmitted 0 (Complete 204 ""), CancelAcknowledged submitted, deleteSubmitted, (1,0,1,2))
    , ("replace", submitFour, post4, openFour, partial "4", replaceFour,
       ok patchFour successorFour, ack, patchFour, (1,1,0,2))
    ] $ \(label, submit, send, opened, filled, mutation, response, receipt, mutationCall, totals) ->
      scenario root ("working-submit-under-" ++ label ++ "-lock") []
        [ok send opened, ok getSubmit opened, response, ok getSubmit filled] totals $ \r p -> do
          let settled = OrderConfirmed PartiallyFilled 2
              checkLocked c = do
                checkResult c submit submitAck settled
                checkResult c mutation receipt Unresolved
                checkFloor c submitted 2
                checkHold c 10000
                allow <- writable c
                expect "mutation still owns target lock" (Refused TargetLocked)
                  (writeOp c allow ("fresh-cancel", CancelOrder submitted))
                expect "exact peer history" [send, getSubmit, mutationCall, getSubmit] (calls p)
          withRun r $ \c -> do
            allow <- writable c
            expect "submit ack" (Recorded submitAck) (writeOp c allow submit)
            expect "working target" (OrderConfirmed New 0) (readOp c submit)
            expect "mutation ack" (Recorded receipt) (writeOp c allow mutation)
            expect "new working evidence settles submit" settled (readOp c submit)
            checkLocked c
          withRun r checkLocked
  scenario root "terminal-submit-read-keeps-pending-replace-holds" []
    [ok post4 openFour, ok getSubmit openFour, ok patchFour successorFour, ok getSubmit canceledFour]
    (1,1,0,2) $ \r p -> withRun r $ \c -> do
      allow <- writable c
      expect "submit ack" (Recorded submitAck) (writeOp c allow submitFour)
      expect "working target" (OrderConfirmed New 0) (readOp c submitFour)
      expect "replacement ack" (Recorded ack) (writeOp c allow replaceFour)
      expect "original submit observes closure" (OrderConfirmed Canceled 0) (readOp c submitFour)
      checkResult c replaceFour ack Unresolved
      checkHold c 10000
      expect "both charges count toward admission" (Refused ExposureLimit)
        (writeOp c allow ("fresh", SubmitLimit "fixture-fresh" (Terms "FIXTURE-B" 9 1000)))
      expect "exact peer history" [post4, getSubmit, patchFour, getSubmit] (calls p)
  let replacedFour = replyOrder submitted "fixture-submit" "4" "10" "replaced" "1" time2 "false"
        [("replaced_by", uuid replacement)]
  scenario root "submit-read-keeps-linked-predecessor-fill" []
    [ok post4 openFour, ok getSubmit openFour, ok patchFour successorFour, ok getSubmit replacedFour]
    (1,1,0,2) $ \r p -> do
      let checkPending c = do
            checkResult c submitFour submitAck Unresolved
            checkResult c replaceFour ack Unresolved
            checkFloor c submitted 1
            checkHold c 10000
            allow <- writable c
            expect "predecessor remains locked" (Refused TargetLocked)
              (writeOp c allow ("cancel-predecessor", CancelOrder submitted))
            expect "exact peer history" [post4, getSubmit, patchFour, getSubmit] (calls p)
      withRun r $ \c -> do
        allow <- writable c
        expect "submit ack" (Recorded submitAck) (writeOp c allow submitFour)
        expect "working target" (OrderConfirmed New 0) (readOp c submitFour)
        expect "replacement ack" (Recorded ack) (writeOp c allow replaceFour)
        expect "linked predecessor needs a verified pair" Unresolved (readOp c submitFour)
        checkPending c
      withRun r checkPending

  forM_
    [ ("stale", replyOrder submitted "fixture-submit" "4" "10" "partially_filled" "2" time0 "false" [],
       OrderConfirmed New 0)
    , ("foreign", replyOrder submitted "fixture-submit" "4" "10" "replaced" "1" time2 "false"
         [("replaced_by", uuid old)], Unresolved)
    ] $ \(label, predecessorReply, expectedSubmit) ->
      scenario root ("submit-read-predecessor-" ++ label) []
        [ok post4 openFour, ok getSubmit openFour, ok patchFour successorFour, ok getSubmit predecessorReply]
        (1,1,0,2) $ \r p -> do
          let checkPending c = do
                checkResult c submitFour submitAck expectedSubmit
                checkResult c replaceFour ack Unresolved
                checkFloor c submitted 0
                checkHold c 10000
                allow <- writable c
                expect "predecessor remains locked" (Refused TargetLocked)
                  (writeOp c allow ("cancel-predecessor", CancelOrder submitted))
          withRun r $ \c -> do
            allow <- writable c
            expect "submit receipt" (Recorded submitAck) (writeOp c allow submitFour)
            expect "initial working settlement" (OrderConfirmed New 0) (readOp c submitFour)
            expect "replacement receipt" (Recorded ack) (writeOp c allow replaceFour)
            expect "direct submit respects freshness and lineage" expectedSubmit (readOp c submitFour)
            checkPending c
          withRun r checkPending
          expect "exact history with two GETs" [post4, getSubmit, patchFour, getSubmit] (calls p)

  let canceledSubmit = replyOrder submitted "fixture-submit" "10" "10" "canceled" "3" time2 "false" []
      submittedCancelAck = CancelAcknowledged submitted
      poorBuy = ("follow-up", SubmitLimit "fixture-follow-up" (Terms "FIXTURE-B" 7 1000))
      cancelObserved = CancelObserved 3
  let cancelSnapshot status fill at = replyOrder submitted "fixture-submit" "10" "10" status fill at "false" []
      foreignLineage = replyOrder submitted "fixture-submit" "10" "10" "replaced" "1" time2 "false"
        [("replaced_by", uuid old)]
      cancelHistory = [post, getSubmit, deleteSubmitted, getSubmit]
  forM_
    [ ("pending-cancel", cancelSnapshot "pending_cancel" "3" time2, 3, Unresolved, Unresolved, 10000)
    , ("pending-replace", cancelSnapshot "pending_replace" "2" time2, 2, Unresolved, Unresolved, 10000)
    , ("working", cancelSnapshot "partially_filled" "2" time2, 2, OrderConfirmed PartiallyFilled 2, Unresolved, 10000)
    , ("canceled", canceledSubmit, 3, OrderConfirmed Canceled 3, CancelObserved 3, 3000)
    , ("filled", cancelSnapshot "filled" "10" time2, 10, OrderConfirmed Filled 10, TargetClosed Filled 10, 10000)
    , ("expired", cancelSnapshot "expired" "2" time2, 2, OrderConfirmed Expired 2, TargetClosed Expired 2, 2000)
    , ("stale", cancelSnapshot "canceled" "3" time0, 0, OrderConfirmed New 0, Unresolved, 10000)
    , ("foreign-lineage", foreignLineage, 0, Unresolved, Unresolved, 10000)
    ] $ \(label, snapshot, expectedFloor, submitResult, cancelResult, held) ->
      scenario root ("cancel-read-settles-bound-submit-" ++ label) []
        [ok post goodSubmit, ok getSubmit goodSubmit, Expect deleteSubmitted 0 (Complete 204 ""), ok getSubmit snapshot]
        (1,0,1,2) $ \r p -> do
          let checkBoth c = do
                checkResult c buy submitAck submitResult
                checkResult c cancelSubmitted submittedCancelAck cancelResult
                checkFloor c submitted expectedFloor
                checkHold c held
                when (cancelResult == Unresolved) $ do
                  allow <- writable c
                  expect "cancel still owns target lock" (Refused TargetLocked)
                    (writeOp c allow ("duplicate-cancel", CancelOrder submitted))
                expect "exact history with no follow-up submit GET" cancelHistory (calls p)
          withRun r $ \c -> do
            allow <- writable c
            expect "submit receipt" (Recorded submitAck) (writeOp c allow buy)
            expect "working submit" (OrderConfirmed New 0) (readOp c buy)
            expect "cancel receipt" (Recorded submittedCancelAck) (writeOp c allow cancelSubmitted)
            expect "cancel reconciliation" cancelResult (readOp c cancelSubmitted)
            checkBoth c
          withRun r checkBoth

  forM_ [False, True] $ \lost ->
    scenario root ("cancel-reread-after-submit-confirmation-" ++ if lost then "lost" else "matching") []
      [ok post goodSubmit, ok getSubmit goodSubmit, Expect deleteSubmitted 0 (Complete 204 ""),
       ok getSubmit canceledSubmit, ok getSubmit canceledSubmit,
       Expect getSubmit 0 (if lost then Lost else Complete 200 canceledSubmit)]
      (1,0,1,4) $ \r p -> do
        let settled = if lost then Unresolved else cancelObserved
            checkCancel c = do
              checkResult c cancelSubmitted submittedCancelAck settled
              checkFloor c submitted 3
              checkHold c (if lost then 10000 else 3000)
              when lost $ do
                allow <- writable c
                expect "follow-up POST refused" (Refused WritesStopped) (writeOp c allow poorBuy)
                expect "reopened cancel owns its lock" (Refused TargetLocked)
                  (writeOp c allow ("duplicate-cancel", CancelOrder submitted))
        withRun r $ \c -> do
          allow <- writable c
          expect "submit receipt" (Recorded submitAck) (writeOp c allow buy)
          expect "working submit" (OrderConfirmed New 0) (readOp c buy)
          expect "cancel receipt" (Recorded submittedCancelAck) (writeOp c allow cancelSubmitted)
          expect "cancel settles first" cancelObserved (readOp c cancelSubmitted)
          expect "submit also observes the closure" (OrderConfirmed Canceled 3) (readOp c buy)
          checkHold c 3000
          expect "explicit cancel reread" settled (readOp c cancelSubmitted)
          checkCancel c
        withRun r $ \c -> do
          expect "cancel read budget remains spent" settled (readOp c cancelSubmitted)
          checkCancel c
          expect "exact history with four GETs" [post, getSubmit, deleteSubmitted, getSubmit, getSubmit, getSubmit]
            (calls p)

  let canceledTarget = targetBody "10" "canceled" "3" time1
  forM_ [False, True] $ \stale ->
    scenario root ("interrupted-settled-cancel-" ++ if stale then "stale" else "current") [seed10]
      [ackCancel, ok getOld canceledTarget, Expect getOld 0 (IncompleteStatus 200)]
      (0,0,1,2) $ \r p -> do
        let settled = if stale then cancelObserved else Unresolved
            checkCancel c = do
              checkResult c cancel cancelAck settled
              checkFloor c old 3
              checkHold c (if stale then 3000 else 10000)
              unless stale $ do
                allow <- writable c
                expect "follow-up POST refused" (Refused WritesStopped) (writeOp c allow poorBuy)
        withRun r $ \c -> do
          allow <- writable c
          expect "cancel receipt" (Recorded cancelAck) (writeOp c allow cancel)
          expect "cancel settles first" cancelObserved (readOp c cancel)
          checkHold c 3000
          blocked DuringRead (reconcile c (grantRead c True) (fst cancel)) $ \worker _ finished -> do
            -- Update the client generation without touching the settled UUID.
            when stale (streamFrame c cancelReadOverlap)
            throwTo worker ThreadKilled
            expect "read interruption reaches the caller" (Left "thread killed") finished
          checkCancel c
        withRun r $ \c -> do
          expect "restart preserves exhausted read budget" settled (readOp c cancel)
          checkCancel c
          expect "exact history with zero POSTs" [delete, getOld, getOld] (calls p)

  forM_ [False, True] $ \stale -> do
    let label = "crashed-settled-cancel-" ++ if stale then "stale" else "current"
    scenario root label [seed10] [ackCancel, ok getOld canceledTarget]
      (0,0,1,1) $ \r _ -> do
        withRun r $ \c -> do
          allow <- writable c
          expect "cancel receipt" (Recorded cancelAck) (writeOp c allow cancel)
          expect "cancel settles first" cancelObserved (readOp c cancel)
          checkHold c 3000
        executable <- getExecutablePath
        withCreateProcess (proc executable ["--interrupted-read-fixture", root </> label, label]) $
          \_ _ _ child -> expect "child exits after its one GET" (ExitFailure 23) (waitForProcess child)
        withRun r $ \c -> do
          let settled = if stale then cancelObserved else Unresolved
          expect "restart exhausts the interrupted budget" settled (readOp c cancel)
          checkResult c cancel cancelAck settled
          checkFloor c old 3
          checkHold c (if stale then 3000 else 10000)
          unless stale $ do
            allow <- writable c
            expect "follow-up POST refused" (Refused WritesStopped) (writeOp c allow poorBuy)

  forM_ [("complete", Complete 404 ""), ("retained-status", IncompleteStatus 404)] $
    \(form, notFound) -> do
      scenario root ("current-404-" ++ form) [] [Expect post 0 Lost, Expect findSubmit 0 notFound]
        (1,0,0,1) $ \r p -> withRun r $ \c -> do
          allow <- writable c
          expect "submit response lost" (Recorded OutcomeUnknown) (writeOp c allow buy)
          expect "current 404 leaves the submit unresolved" Unresolved (readOp c buy)
          expect "current 404 blocks the second read" Unresolved (readOp c buy)
          checkResult c buy OutcomeUnknown Unresolved
          checkHold c 10000
          expect "exact peer history" [post, findSubmit] (calls p)
      scenario root ("stale-404-" ++ form) []
        [Expect post 0 Lost, Expect findSubmit 0 notFound, ok findSubmit goodSubmit]
        (1,0,0,2) $ \r p -> withRun r $ \c -> do
          allow <- writable c
          expect "submit response lost" (Recorded OutcomeUnknown) (writeOp c allow buy)
          expect "404 from before the gap leaves the submit unresolved" Unresolved
            (reconcile c (grantRead c True) (fst buy) (atBoundary DuringRead (gapFrame c Nothing)))
          checkResult c buy OutcomeUnknown Unresolved
          checkHold c 10000
          expect "remaining explicit read confirms the order" (OrderConfirmed New 0) (readOp c buy)
          checkResult c buy OutcomeUnknown (OrderConfirmed New 0)
          expect "both GET launches spent the budget" (OrderConfirmed New 0) (readOp c buy)
          checkHold c 10000
          expect "exact peer history" [post, findSubmit, findSubmit] (calls p)

  forM_ [("404-current", 404, False, False), ("404-stale", 404, True, True),
         ("429-stale", 429, True, False)] $ \(label, status, stale, retry) ->
    scenario root ("interrupted-by-client-" ++ label) []
      ([Expect post 0 Lost, Expect findSubmit 0 (IncompleteStatus status)] ++ [ok findSubmit goodSubmit | retry])
      (1,0,0,if retry then 2 else 1) $ \r _ -> do
        let settled = if retry then OrderConfirmed New 0 else Unresolved
        withRun r $ \c -> do
          allow <- writable c
          expect "submit response lost" (Recorded OutcomeUnknown) (writeOp c allow buy)
          blocked DuringRead (reconcile c (grantRead c True) (fst buy)) $ \worker _ finished -> do
            when stale (gapFrame c Nothing)
            throwTo worker ThreadKilled
            expect "read interruption reaches the caller" (Left "thread killed") finished
          expect "retained status controls same-owner read budget" settled (readOp c buy)
          checkResult c buy OutcomeUnknown settled
          checkHold c 10000
        withRun r $ \c -> do
          expect "restart preserves final reconciliation result" settled (readOp c buy)
          checkResult c buy OutcomeUnknown settled
          checkHold c 10000

  forM_ [("malformed", Complete 200 "{", Unresolved),
         ("quota", CompleteWithHeaders 200 [("x-ratelimit-remaining", "0")] goodSubmit, OrderConfirmed New 0)] $
    \(label, response, eligible) -> forM_ [False, True] $ \stale -> do
      let settled = if stale then Unresolved else eligible
      scenario root ("by-client-global-" ++ label ++ if stale then "-stale" else "-current") []
        [Expect post 0 Lost, Expect findSubmit 0 response] (1,0,0,1) $ \r _ -> do
          withRun r $ \c -> do
            allow <- writable c
            expect "submit response lost" (Recorded OutcomeUnknown) (writeOp c allow buy)
            expect "only a current usable snapshot binds the order" settled
              (reconcile c (grantRead c True) (fst buy)
                (atBoundary DuringRead (when stale (gapFrame c Nothing))))
          withRun r $ \c -> do
            expect "global stop survives restart" settled (readOp c buy)
            checkResult c buy OutcomeUnknown settled
            checkHold c 10000
            allow <- writable c
            expect "global stop suppresses follow-up POST" (Refused WritesStopped) (writeOp c allow poorBuy)

  let unavailableReads =
        [ ("incomplete-200", 999, IncompleteStatus 200)
        , ("incomplete", 0, Incomplete)
        , ("transport-loss", 0, Lost)
        , ("deadline", 1000, Complete 200 goodSubmit)
        , ("404-complete", 0, Complete 404 "")
        , ("404-retained", 999, IncompleteStatus 404)
        , ("server-error", 0, Complete 503 "")
        , ("malformed", 0, Complete 200 "{")
        , ("unusable-200", 0, Complete 200 (submitBody "10" "new" "true"))
        , ("429-retained", 999, IncompleteStatus 429)
        ]
  forM_ unavailableReads $ \(label, delay, response) -> do
    scenario root ("confirmed-submit-then-by-id-" ++ label) []
      [ok post goodSubmit, ok getSubmit (partial "10"), Expect getSubmit delay response]
      (1,0,0,2) $ \r p -> do
        let checkUnavailable c = do
              checkResult c buy submitAck Unresolved
              checkFloor c submitted 2
              checkHold c 10000
        withRun r $ \c -> do
          allow <- writable c
          expect "submit receipt" (Recorded submitAck) (writeOp c allow buy)
          expect "first REST settlement" (OrderConfirmed PartiallyFilled 2) (readOp c buy)
          expect "unusable current by-ID read reopens the submit" Unresolved (readOp c buy)
          checkUnavailable c
        withRun r $ \c -> do
          expect "restart preserves exhausted read budget" Unresolved (readOp c buy)
          checkUnavailable c
          allow <- writable c
          expect "fresh cancel refused after restart" (Refused StaleEvidence)
            (writeOp c allow (fst cancel, CancelOrder submitted))
          expect "exact peer history" [post, getSubmit, getSubmit] (calls p)
    scenario root ("stale-by-id-" ++ label) []
      [ok post goodSubmit, ok getSubmit (partial "10"), Expect getSubmit delay response]
      (1,0,0,2) $ \r p -> do
        let prior = OrderConfirmed PartiallyFilled 2
            -- A stream observation for this client ID on another UUID
            -- supersedes the read ticket without touching the known entry.
            overlap = frame "new" (replyOrder old "fixture-submit" "10" "10" "new" "0" time2 "false" [])
        withRun r $ \c -> do
          allow <- writable c
          expect "submit receipt" (Recorded submitAck) (writeOp c allow buy)
          expect "first REST settlement" prior (readOp c buy)
          expect "stale GET preserves confirmation" prior
            (reconcile c (grantRead c True) (fst buy) (atBoundary DuringRead (streamFrame c overlap)))
        withRun r $ \c -> do
          checkResult c buy submitAck prior
          checkFloor c submitted 2
          checkHold c 10000
          when (label `elem` ["malformed", "429-retained"]) $ do
            allow <- writable c
            expect "global stop survives stale ticket and restart" (Refused WritesStopped)
              (writeOp c allow ("fresh", SubmitLimit "fixture-fresh" (Terms "FIXTURE-B" 1 1000)))
          expect "exact peer history" [post, getSubmit, getSubmit] (calls p)

  forM_
    [ ("incomplete-200", 999, IncompleteStatus 200)
    , ("incomplete", 0, Incomplete)
    , ("transport-loss", 0, Lost)
    , ("late-429", 1000, IncompleteStatus 429)
    , ("server-error", 0, Complete 503 "")
    ] $ \(label, delay, response) ->
      scenario root ("by-client-recovery-" ++ label) []
        [Expect post 0 Lost, Expect findSubmit delay response, ok findSubmit goodSubmit]
        (1,0,0,2) $ \r p -> do
          withRun r $ \c -> do
            allow <- writable c
            expect "submit response lost" (Recorded OutcomeUnknown) (writeOp c allow buy)
            expect "failed lookup leaves discovery unresolved" Unresolved (readOp c buy)
            checkResult c buy OutcomeUnknown Unresolved
            checkHold c 10000
          withRun r $ \c -> do
            expect "remaining read budget survives restart" (OrderConfirmed New 0) (readOp c buy)
            checkResult c buy OutcomeUnknown (OrderConfirmed New 0)
            checkHold c 10000
            expect "exact peer history" [post, findSubmit, findSubmit] (calls p)

  scenario root "unresolved-successor-remains-locked" [seed4]
    [ok patch goodReplace, ok getReplacement (newReplacement "partially_filled" "2" "false"),
      Expect getOld 0 (Complete 404 "")] (0,1,0,2) $ \r _ -> withRun r $ \c -> do
        allow <- writable c
        expect "replace ack" (Recorded replaceAck) (writeOp c allow reprice)
        expect "missing predecessor" Unresolved (readOp c reprice)
        checkFloor c replacement 2
        expect "successor mutation blocked while pair unresolved" (Refused TargetLocked)
          (writeOp c allow ("cancel-successor", CancelOrder replacement))
        checkHold c 10000
  forM_ [("filled", "4", 4), ("canceled", "3", 3), ("expired", "2", 2),
         ("pending_cancel", "3", 3), ("pending_replace", "2", 2)] $
    \(state, filled, floor') ->
      scenario root ("replacement-missing-predecessor-" ++ B.unpack state) [seed4]
        [ok patch goodReplace, ok getReplacement (newReplacement state filled "false"),
         Expect getOld 0 (Complete 404 "")] (0,1,0,2) $ \r p -> do
          let history = [patch, getReplacement, getOld]
              checkPending c = do
                checkResult c reprice replaceAck Unresolved
                checkFloor c old 0
                checkFloor c replacement floor'
                checkHold c 10000
                allow <- writable c
                expect "predecessor remains locked" (Refused TargetLocked) (writeOp c allow cancel)
                expect "successor remains locked" (Refused TargetLocked)
                  (writeOp c allow ("cancel-successor", CancelOrder replacement))
                expect "exact pair request history" history (calls p)
          withRun r $ \c -> do
            allow <- writable c
            expect "replace ack" (Recorded replaceAck) (writeOp c allow reprice)
            let checkLaunch boundary = when (boundary == DuringRead) $ do
                  requests <- calls p
                  when (requests == history) (checkFloor c replacement floor')
            expect "missing predecessor" Unresolved
              (reconcile c (grantRead c True) (fst reprice) checkLaunch)
            checkPending c
          withRun r $ \c -> do
            expect "restart preserves exhausted read budget" Unresolved (readOp c reprice)
            checkPending c
  forM_ [("filled", "4", 4, 6000), ("canceled", "3", 3, 4500), ("expired", "2", 2, 3000)] $
    \(state, filled, floor', finalHold) ->
      scenario root ("replacement-linked-terminal-successor-" ++ B.unpack state) [seed4]
        [ok patch goodReplace, ok getReplacement (newReplacement state filled "false"),
         ok getOld (oldReplacement "false")] (0,1,0,2) $ \r p -> do
          let (initialClient,terms0,bytes0) = seed4
          initialBuy <- either (fail . show) pure (prepareDayLimitBuy (SubmitLimit initialClient terms0))
          initialOrder <- maybe (fail "terminal seed") pure (trackOrder initialBuy old bytes0)
          change <- either (fail . show) pure (prepareReplacement initialOrder "fixture-replace" 1500)
          (publicResult,_,publicChild) <- maybe (fail "terminal public pair") pure
            (confirmReplacement change goodReplace (oldReplacement "false") (newReplacement state filled "false"))
          expect "public terminal settlement" (ReplacementObserved old replacement) (pure publicResult)
          expect "public terminal fill" floor' (pure (cumulativeFill (trackedObservation publicChild)))
          let settled = ReplacementObserved old replacement
              checkSettled c = do
                checkResult c reprice replaceAck settled
                checkFloor c old 0
                checkFloor c replacement floor'
                checkHold c finalHold
                expect "exact pair request history" [patch, getReplacement, getOld] (calls p)
          withRun r $ \c -> do
            allow <- writable c
            expect "replace ack" (Recorded replaceAck) (writeOp c allow reprice)
            checkHold c 10000
            expect "reciprocal lineage settles terminal successor" settled (readOp c reprice)
            checkSettled c
          withRun r checkSettled
  let replacedWithFill childUid =
        replyOrder old "fixture-original" "4" "10" "replaced" "1" time1 "false"
          [("replaced_by", uuid childUid)]
  forM_
    [ ("predecessor", newReplacement "canceled" "2" "false",
       replacedWithFill submitted, 0, 2)
    , ("successor", replaceBytes (uuid old) (uuid submitted) (newReplacement "filled" "4" "false"),
       targetBody "4" "expired" "3" time1, 3, 0)
    , ("settlement", newReplacement "canceled" "2" "false",
       replacedWithFill replacement, 1, 2)
    ] $ \(conflicting, nextBody, oldBody, oldFloor, nextFloor) ->
      scenario root ("replacement-conflicting-" ++ conflicting ++ "-keeps-other-floor") [seed4]
        [ok patch goodReplace, ok getReplacement nextBody, ok getOld oldBody] (0,1,0,2) $ \r p -> do
          let checkPending c = do
                checkResult c reprice replaceAck Unresolved
                checkFloor c old oldFloor
                checkFloor c replacement nextFloor
                checkHold c 10000
                allow <- writable c
                expect "predecessor remains locked" (Refused TargetLocked) (writeOp c allow cancel)
                expect "successor remains locked" (Refused TargetLocked)
                  (writeOp c allow ("cancel-successor", CancelOrder replacement))
                expect "exact pair request history" [patch, getReplacement, getOld] (calls p)
          withRun r $ \c -> do
            allow <- writable c
            expect "replace ack" (Recorded replaceAck) (writeOp c allow reprice)
            expect "conflicting pair stays unresolved" Unresolved (readOp c reprice)
            checkPending c
          withRun r checkPending
  let unrelated = ("fixture-unrelated", Terms "FIXTURE-A" 1 1000,
        replyOrder submitted "fixture-unrelated" "1" "10" "new" "0" time0 "false" [])
      colliding = replyOrder submitted "fixture-replace" "4" "15" "partially_filled" "2" time1 "false"
        [("replaces", uuid old)]
  scenario root "replacement-collision-retains-predecessor-fill" [seed4, unrelated]
    [Expect patch 0 Lost, ok findReplacement colliding, ok getOld (targetBody "4" "partially_filled" "3" time1)]
    (0,1,0,2) $ \r p -> do
      let checkPending c = do
            checkResult c reprice OutcomeUnknown Unresolved
            checkFloor c old 3
            checkFloor c submitted 0
            checkHold c 11000
            allow <- writable c
            expect "predecessor remains locked" (Refused TargetLocked) (writeOp c allow cancel)
            expect "collision stops writes without locking the unrelated UUID" (Refused WritesStopped)
              (writeOp c allow ("cancel-unrelated", CancelOrder submitted))
            expect "exact pair request history" [patch, findReplacement, getOld] (calls p)
      withRun r $ \c -> do
        allow <- writable c
        expect "replace response lost" (Recorded OutcomeUnknown) (writeOp c allow reprice)
        expect "colliding successor leaves pair unresolved" Unresolved (readOp c reprice)
        checkPending c
      withRun r $ \c -> do
        expect "restart preserves collision stop" Unresolved (readOp c reprice)
        checkPending c
  forM_ ["pending_cancel", "pending_replace"] $ \state ->
    scenario root ("submit-pending-retains-floor-" ++ B.unpack state) []
      [ok post goodSubmit,
       ok getSubmit (replyOrder submitted "fixture-submit" "10" "10" state "3" time1 "false" [])]
      (1,0,0,1) $ \r p -> do
        let checkPending c = do
              checkResult c buy submitAck Unresolved
              checkFloor c submitted 3
              checkHold c 10000
              expect "exact submit request history" [post, getSubmit] (calls p)
        withRun r $ \c -> do
          allow <- writable c
          expect "submit ack" (Recorded submitAck) (writeOp c allow buy)
          expect "pending snapshot supplies fill without settling submit" Unresolved (readOp c buy)
          checkPending c
        withRun r checkPending
  forM_ [("partially_filled", "3", 3), ("filled", "4", 4)] $ \(state, filled, floor') ->
    scenario root ("replacement-predecessor-read-interrupted-restart-" ++ B.unpack state) [seed4]
    [ok patch goodReplace, ok getReplacement (newReplacement state filled "false"),
      Expect getOld 0 Lost] (0,1,0,2) $ \r p -> do
        let history = [patch, getReplacement, getOld]
            checkPending c = do
              checkResult c reprice replaceAck Unresolved
              checkFloor c replacement floor'
              checkHold c 10000
              allow <- writable c
              expect "predecessor remains locked" (Refused TargetLocked) (writeOp c allow cancel)
              expect "successor remains locked" (Refused TargetLocked)
                (writeOp c allow ("cancel-successor", CancelOrder replacement))
              expect "exact pair request history" history (calls p)
        withRun r $ \c -> do
          allow <- writable c
          expect "replace ack" (Recorded replaceAck) (writeOp c allow reprice)
          let readPair pause = reconcile c (grantRead c True) (fst reprice) $ \boundary -> do
                historySoFar <- calls p
                when (historySoFar == history) (pause boundary)
          blocked DuringRead readPair $ \worker _ finished -> do
            floorAtLaunch <- fillFloor c replacement
            throwTo worker ThreadKilled
            expect "predecessor read interruption" (Left "thread killed") finished
            eq "successor floor at predecessor launch" (Just floor') floorAtLaunch
          checkPending c
        withRun r $ \c -> do
          expect "restart exhausts interrupted pair budget" Unresolved (readOp c reprice)
          checkPending c
  forM_ [(BeforeMarker, NotDispatched, 4000), (BeforeCall, OutcomeUnknown, 10000)] $
    \(boundary, outcome, held) -> do
      let fresh state fill at = replyOrder old "fixture-submit" "4" "10" state fill at "false" []
          actual = (fst buy, SubmitLimit "fixture-submit" (Terms "FIXTURE-A" 4 1000))
          initial = fresh "new" "0" time0
      scenario root ("stable-read-races-replace-" ++ show boundary) []
        [ok post4 initial, ok getOld initial, ok getOld (fresh "partially_filled" "3" time1)]
        (1,0,0,2) $ \r _ -> withRun r $ \c -> do
          allow <- writable c
          expect "submit receipt" (Recorded (SubmitAcknowledged old)) (writeOp c allow actual)
          expect "eligible original" (OrderConfirmed New 0) (readOp c actual)
          let overlap = void (readOp c actual) >> checkFloor c old 3
          expect "changed REST generation suppresses dispatch" (Recorded outcome)
            (write c allow Execute (fst reprice) (snd reprice) (atBoundary boundary overlap))
          checkHold c held
  forM_
    [ ("unlinked-replaced", "new", "0", OrderConfirmed New 0, "replaced", "0", 0,
         (fst reprice, ReplaceLimitPrice "fixture-replace" submitted 1500), 10000)
    , ("regressed-partial-fill", "partially_filled", "3", OrderConfirmed PartiallyFilled 3,
         "partially_filled", "1", 3, (fst cancel, CancelOrder submitted), 4000)
    ] $ \(label, state, filled, initial, conflict, conflictingFill, floor', (key, intent'), admittedHold) ->
      forM_ [(BeforeMarker, NotDispatched, StaleEvidence, 4000),
             (BeforeCall, OutcomeUnknown, TargetLocked, admittedHold)] $
        \(boundary, outcome, refusal, finalHold) -> do
          let start = replyOrder submitted "fixture-submit" "4" "10" state filled time0 "false" []
              bad = replyOrder submitted "fixture-submit" "4" "10" conflict conflictingFill time1 "false" []
          scenario root (label ++ "-" ++ show boundary) []
            [ok post4 start, ok getSubmit start, ok getSubmit bad] (1,0,0,2) $ \r p -> withRun r $ \c -> do
              allow <- writable c
              expect "submit receipt" (Recorded submitAck) (writeOp c allow submitFour)
              expect "initial REST confirmation" initial (readOp c submitFour)
              let overlap = do
                    checkHold c admittedHold
                    expect "conflicting REST evidence reopens settlement" Unresolved (readOp c submitFour)
                    checkResult c submitFour submitAck Unresolved
                    checkFloor c submitted floor'
              expect "conflict suppresses peer call" (Recorded outcome)
                (write c allow Execute key intent' (atBoundary boundary overlap))
              checkResult c (key, intent') outcome Unresolved
              checkHold c finalHold
              expect "target lock outcome" (Refused refusal)
                (writeOp c allow ("fresh-cancel", CancelOrder submitted))
              expect "exact history with zero PATCHes or DELETEs" [post4, getSubmit, getSubmit] (calls p)
  let originalPartial = targetBody "4" "partially_filled" "3" time0
      regressedPartial = targetBody "4" "partially_filled" "1" time1
      refusedCancel = RequestRejected 422
      nextCancel = ("next-cancel", CancelOrder old)
  scenario root "conflicting-read-by-earlier-cancel-fences-new-cancel"
    [("fixture-original", Terms "FIXTURE-A" 4 1000, originalPartial)]
    [Expect delete 0 (Complete 422 "{\"code\":422,\"message\":\"fixture refusal\"}"),
     ok getOld originalPartial, ok getOld regressedPartial]
    (0,0,1,2) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "earlier cancel refusal" (Recorded refusedCancel) (writeOp c allow cancel)
      expect "first read refreshes target evidence" Unresolved (readOp c cancel)
      expect "conflict from earlier cancel fences new cancel" (Recorded NotDispatched)
        (write c allow Execute (fst nextCancel) (snd nextCancel)
          (atBoundary BeforeMarker (expect "earlier cancel stays unresolved" Unresolved (readOp c cancel))))
      checkResult c cancel refusedCancel Unresolved
      checkResult c nextCancel NotDispatched Unresolved
      checkFloor c old 3
      checkHold c 4000
      expect "released lock leaves target stale" (Refused StaleEvidence)
        (writeOp c allow ("fresh-cancel", CancelOrder old))
  let originalBody state filled at = replyOrder old "fixture-submit" "4" "10" state filled at "false" []
      originalSubmit = (fst buy, SubmitLimit "fixture-submit" (Terms "FIXTURE-A" 4 1000))
      working = originalBody "new" "0" time0
      pendingSuccessor = newReplacement "pending_new" "0" "false"
      originalAck = SubmitAcknowledged old
  forM_ [("control", False), ("queued-cancel", True)] $ \(label, queued) ->
    scenario root ("reopened-replace-lock-" ++ label) []
      [ok post4 working, ok getOld working, ok patch goodReplace,
       ok getReplacement (newReplacement "rejected" "0" "false"), ok getOld working,
       ok getOld (originalBody "canceled" "0" time2)]
      (1,1,0,4) $ \r p -> do
        let checkReopened c = do
              checkResult c originalSubmit originalAck (OrderConfirmed Canceled 0)
              checkResult c reprice replaceAck Unresolved
              when queued (checkResult c cancel NotDispatched Unresolved)
              checkFloor c old 0
              checkHold c 10000
              allow <- writable c
              forM_ [old, replacement] $ \uid ->
                expect "reopened replacement still owns the lock" (Refused TargetLocked)
                  (writeOp c allow ("fresh-cancel", CancelOrder uid))
              expect "exact history with zero DELETEs"
                [post4, getOld, patch, getReplacement, getOld, getOld] (calls p)
        withRun r $ \c -> do
          allow <- writable c
          expect "submit receipt" (Recorded originalAck) (writeOp c allow originalSubmit)
          expect "working submit" (OrderConfirmed New 0) (readOp c originalSubmit)
          expect "replacement receipt" (Recorded replaceAck) (writeOp c allow reprice)
          expect "verified rejection settles replacement" (ReplacementRejected old replacement)
            (readOp c reprice)
          checkHold c 4000
          let reopen = do
                gapFrame c (Just replacement)
                checkResult c reprice replaceAck Unresolved
                checkHold c 10000
          if queued
            then expect "admitted cancel never dispatched" (Recorded NotDispatched)
              (write c allow Execute (fst cancel) (snd cancel) (atBoundary BeforeMarker reopen))
            else reopen
          expect "submit independently observes predecessor closure" (OrderConfirmed Canceled 0)
            (readOp c originalSubmit)
          checkReopened c
        withRun r checkReopened
  forM_ [("control", False), ("successor-gap", True)] $ \(label, reopen) -> do
    let name = "cancel-with-reopened-replacement-" ++ label
        rejected = ReplacementRejected old replacement
        cancelProof = targetBody "4" "canceled" "2" time2
        expectedPair = if reopen then Unresolved else rejected
        checkSettlements c = do
          checkResult c cancel cancelAck (CancelObserved 2)
          checkResult c reprice replaceAck expectedPair
          checkFloor c old 2
          checkHold c (if reopen then 10000 else 2000)
        checkClaims = do
          ledger <- Journal.load (Journal.store (root </> name) name)
          let claims uid = Ledger.targetLocks <$> (ledger >>= Ledger.lookupEntry uid)
              expected = Just (if reopen then S.singleton (fst reprice) else S.empty)
          expect "predecessor keeps only the replacement claim" expected (pure (claims old))
          expect "successor keeps only the replacement claim" expected (pure (claims replacement))
    scenario root name [seed4]
      [ok patch goodReplace, ok getReplacement (newReplacement "rejected" "0" "false"),
       ok getOld (targetBody "4" "new" "0" time0), ackCancel, ok getOld cancelProof]
      (0,1,1,3) $ \r p -> do
        withRun r $ \c -> do
          allow <- writable c
          expect "replacement receipt" (Recorded replaceAck) (writeOp c allow reprice)
          expect "replacement rejection settles" rejected (readOp c reprice)
          expect "cancel owns its claim" (Recorded cancelAck) (writeOp c allow cancel)
          when reopen (gapFrame c (Just replacement))
          expect "compatible cancel closes its own operation" (CancelObserved 2) (readOp c cancel)
          checkSettlements c
        checkClaims
        withRun r checkSettlements
        checkClaims
        expect "exact history with three GETs" [patch, getReplacement, getOld, delete, getOld] (calls p)
  let originalAt state filled at lineage =
        replyOrder old "fixture-submit" "4" "10" state filled at "false" lineage
      baseline = originalAt "new" "0" time1 []
      linked child fill = originalAt "replaced" fill time2 [("replaced_by", uuid child)]
      laterSuccessor = replaceBytes time1 time2 goodReplace
      expectedPair = ReplacementObserved old replacement
  forM_
    [ ("working", originalAt "partially_filled" "2" time2 [], Lost, OrderConfirmed PartiallyFilled 2, Unresolved, 2, 10000, False)
    , ("pending", originalAt "pending_replace" "2" time2 [], Lost, Unresolved, Unresolved, 2, 10000, False)
    , ("linked", linked replacement "1", Lost, Unresolved, Unresolved, 1, 10000, False)
    , ("settled", linked replacement "0", Complete 200 laterSuccessor, expectedPair, expectedPair, 0, 6000, False)
    , ("settled-lost-submit", linked replacement "0", Complete 200 laterSuccessor, expectedPair, expectedPair, 0, 6000, True)
    , ("stale", originalAt "partially_filled" "2" time0 [], Lost, OrderConfirmed New 0, Unresolved, 0, 10000, False)
    , ("foreign", linked submitted "1", Lost, Unresolved, Unresolved, 0, 10000, False)
    ] $ \(label, predecessorReply, successorReply, submitResolution, pairResolution, floor', charge, lostSubmit) -> do
      let initialRead = if lostSubmit then findSubmit else getOld
          initialReceipt = if lostSubmit then OutcomeUnknown else originalAck
          initialReply = if lostSubmit then Lost else Complete 200 baseline
      scenario root ("replacement-updates-bound-submit-" ++ label) []
        [Expect post4 0 initialReply, ok initialRead baseline, ok patch laterSuccessor,
         Expect getReplacement 0 successorReply, ok getOld predecessorReply] (1,1,0,3) $ \r p -> do
          let checkPair c = do
                checkResult c originalSubmit initialReceipt submitResolution
                checkResult c reprice replaceAck pairResolution
                checkFloor c old floor'
                checkHold c charge
                if pairResolution == Unresolved then do
                  allow <- writable c
                  forM_ [old, replacement] $ \uid ->
                    expect "unsettled pair retains its own claims" (Refused TargetLocked)
                      (writeOp c allow ("fresh-cancel", CancelOrder uid))
                else do
                  expect "settled submit lookup follows the recorded pair" expectedPair (readOp c originalSubmit)
                  allow <- writable c
                  checked <- write c allow Dry "preview" (CancelOrder replacement) (const (pure ()))
                  case checked of
                    DryRun -> pure ()
                    _ -> fail ("verified pair should allow a preview: " ++ show checked)
                expect "exact receipts and read history" [post4, initialRead, patch, getReplacement, getOld] (calls p)
          withRun r $ \c -> do
            allow <- writable c
            expect "original receipt" (Recorded initialReceipt) (writeOp c allow originalSubmit)
            expect "initial working settlement" (OrderConfirmed New 0) (readOp c originalSubmit)
            expect "replacement receipt" (Recorded replaceAck) (writeOp c allow reprice)
            expect "replacement reconciliation result" pairResolution (readOp c reprice)
            checkPair c
          withRun r checkPair
  scenario root "conflict-invalidates-submit-after-replacement-rejection" []
    [ok post4 working, ok getOld working, ok patch goodReplace,
     ok getReplacement (newReplacement "rejected" "0" "false"),
     ok getOld (originalBody "partially_filled" "3" time1),
     ok getOld (originalBody "partially_filled" "1" time2)]
    (1,1,0,4) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "original receipt" (Recorded originalAck) (writeOp c allow originalSubmit)
      expect "original is working" (OrderConfirmed New 0) (readOp c originalSubmit)
      expect "replace receipt" (Recorded replaceAck) (writeOp c allow reprice)
      expect "replacement rejection settles the pair" (ReplacementRejected old replacement) (readOp c reprice)
      checkHold c 4000
      let overlap = do
            expect "conflict invalidates original submit evidence" Unresolved (readOp c originalSubmit)
            checkResult c originalSubmit originalAck Unresolved
            checkResult c reprice replaceAck Unresolved
            checkFloor c old 3
            checkHold c 10000
      expect "conflict suppresses cancel before marker" (Recorded NotDispatched)
        (write c allow Execute (fst cancel) (snd cancel) (atBoundary BeforeMarker overlap))
      checkResult c cancel NotDispatched Unresolved
      checkHold c 10000
  forM_ [("filled", "4", 4, "0"), ("pending_cancel", "3", 3, "1")] $
    \(state, filled, floor', lowerFill) ->
      scenario root ("unresolved-replacement-retains-predecessor-fill-" ++ B.unpack state) []
        [ok post4 working, ok getOld working, ok patch pendingSuccessor, ok getReplacement pendingSuccessor,
         ok getOld (originalBody state filled time1), ok getOld (originalBody "canceled" lowerFill time2)]
        (1,1,0,4) $ \r _ -> do
          withRun r $ \c -> do
            allow <- writable c
            expect "original receipt" (Recorded originalAck) (writeOp c allow originalSubmit)
            expect "original is working" (OrderConfirmed New 0) (readOp c originalSubmit)
            expect "replace receipt" (Recorded replaceAck) (writeOp c allow reprice)
            expect "pending successor cannot settle pair" Unresolved (readOp c reprice)
            checkResult c reprice replaceAck Unresolved
            checkFloor c old floor'
            checkHold c 10000
          withRun r $ \c -> do
            allow <- writable c
            checkFloor c old floor'
            expect "later submit read cannot regress the predecessor floor" Unresolved (readOp c originalSubmit)
            checkResult c originalSubmit originalAck Unresolved
            checkResult c reprice replaceAck Unresolved
            checkFloor c old floor'
            checkHold c 10000
            expect "unsettled predecessor remains locked" (Refused TargetLocked) (writeOp c allow cancel)
  scenario root "replacement-dependency-survives-successor-cancel" [seed4]
    [ok patch goodReplace, ok getReplacement goodReplace, ok getOld (oldReplacement "false")
    , Expect (Call "DELETE" "/v2/orders/00000000-0000-4000-8000-000000000003" Nothing) 0 (Complete 204 "")
    , ok getReplacement (newReplacement "canceled" "2" "false")] (0,1,1,3) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      let cancelNew = ("cancel-new", CancelOrder replacement)
      expect "replace ack" (Recorded replaceAck) (writeOp c allow reprice)
      expect "settled replacement" (ReplacementObserved old replacement) (readOp c reprice)
      expect "cancel ack" (Recorded (CancelAcknowledged replacement)) (writeOp c allow cancelNew)
      expect "settled successor cancel" (CancelObserved 2) (readOp c cancelNew)
      checkHold c 3000
      gapFrame c (Just replacement)
      checkHold c 10000
      checkResult c reprice replaceAck Unresolved
      checkResult c cancelNew (CancelAcknowledged replacement) Unresolved
      checkFloor c replacement 2
  scenario root "incomplete-rest-reopens-settled-hold" [seed10]
    [ackCancel, ok getOld (targetBody "10" "canceled" "3" time1), ok getOld "{\"extended_hours\":false}"]
    (0,0,1,2) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "cancel ack" (Recorded cancelAck) (writeOp c allow cancel)
      expect "settled cancel" (CancelObserved 3) (readOp c cancel)
      checkHold c 3000
      expect "incomplete explicit re-read" Unresolved (readOp c cancel)
      checkResult c cancel cancelAck Unresolved
      checkHold c 10000
  scenario root "unrelated-gap-preserves-eligible-handoff" [seed4] [ok patch goodReplace] (0,1,0,0) $
    \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "target unaffected by attributed gap" (Recorded replaceAck)
        (write c allow Execute (fst reprice) (snd reprice)
          (atBoundary BeforeCall (gapFrame c (Just submitted))))
  scenario root "timed-out-429-stops-reads" [] [Expect post 0 Lost, Expect findSubmit 0 (IncompleteStatus 429)]
    (1,0,0,1) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "lost submit" (Recorded OutcomeUnknown) (writeOp c allow buy)
      expect "parsed 429 before timeout" Unresolved (readOp c buy)
      expect "no later read after quota stop" Unresolved (readOp c buy)
      checkHold c 10000
  scenario root "malformed-public-read-stops-reconciliation" [] [ok post goodSubmit, ok getSubmit "{"]
    (1,0,0,1) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "submit ack" (Recorded submitAck) (writeOp c allow buy)
      expect "malformed public GET" Unresolved (readOp c buy)
      expect "integrity stop prevents a second GET" Unresolved (readOp c buy)
      expect "integrity stop prevents a new write" (Refused WritesStopped)
        (writeOp c allow ("fresh", SubmitLimit "fixture-fresh" (Terms "FIXTURE-B" 1 1000)))
      checkHold c 10000
  scenario root "unknown-stream-event-invalidates-overlap" [seed10]
    [ackCancel, ok getOld (targetBody "10" "canceled" "0" time1)] (0,0,1,1) $ \r _ -> withRun r $ \c -> do
      allow <- writable c
      expect "cancel ack" (Recorded cancelAck) (writeOp c allow cancel)
      let unknown = frame "future-event" (targetBody "10" "new" "0" time0)
      expect "duplicate tuple with unknown event still invalidates read" Unresolved
        (reconcile c (grantRead c True) (fst cancel) (atBoundary DuringRead (streamFrame c unknown)))
      checkHold c 10000
