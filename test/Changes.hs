module Changes (changeTests) where

import Alpaca.Trading.OrderLifecycle
import qualified Alpaca.Trading.Read as Read
import Control.Monad (unless, forM_)
import qualified Data.ByteString.Char8 as B
import Data.Maybe (isNothing)
import Data.Text (Text)
import Data.Text.Encoding (encodeUtf8)

oldId, newId :: Text
oldId = "00000000-0000-4000-8000-000000000002"
newId = "00000000-0000-4000-8000-000000000003"

snapshot :: Bool -> B.ByteString -> B.ByteString -> B.ByteString -> B.ByteString
snapshot child state qty sec =
  "{\"id\":\"" <> encodeUtf8 (if child then newId else oldId) <>
  "\",\"client_order_id\":\"" <> (if child then "fixture-next" else "fixture-submit") <>
  "\",\"symbol\":\"FIXTURE-A\",\"asset_class\":\"us_equity\",\"qty\":\"10\",\"limit_price\":\"" <>
  (if child then "11.25" else "10.00") <>
  "\",\"side\":\"buy\",\"type\":\"limit\",\"time_in_force\":\"day\",\"order_class\":\"simple\"," <>
  "\"extended_hours\":false,\"notional\":null,\"status\":\"" <> state <>
  "\",\"filled_qty\":\"" <> qty <> "\",\"filled_avg_price\":" <>
  (if qty == "0" then "null" else "\"9.75\"") <>
  ",\"updated_at\":\"2026-01-02T03:04:" <> sec <> "Z\"" <>
  (if child then ",\"replaces\":\"" <> encodeUtf8 oldId <> "\"" else "") <>
  (if state == "replaced" then ",\"replaced_by\":\"" <> encodeUtf8 newId <> "\"" else "") <> "}"

changeTests :: IO ()
changeTests = do
  let check name = flip unless (fail name)
      require name = maybe (fail name) pure
      original = snapshot False "new" "0" "01"
      ack = snapshot True "accepted" "0" "02"
      old = snapshot False "replaced" "0" "03"
      new = snapshot True "new" "0" "04"
      lost = snapshot False "filled" "10" "03"
      rejected = snapshot True "rejected" "0" "04"
      alter before after bytes = case B.breakSubstring before bytes of
        (a,b) | not (B.null b) -> a <> after <> B.drop (B.length before) b
        _ -> error "invalid test mutation"
  buy <- either (fail . show) pure (prepareDayLimitBuy (SubmitLimit "fixture-submit" (Terms "FIXTURE-A" 10 1000)))
  target <- require "target" (trackOrder buy oldId original)
  check "wrong original" (isNothing (trackOrder buy newId original))
  forM_ [("fixture-submit",1125),("x",1000),("x",0),("x",-1),("bad id",1125)] $ \(cid,price) ->
    check "invalid change" (either (const True) (const False) (prepareReplacement target cid price))
  change <- either (fail . show) pure (prepareReplacement target "fixture-next" 1125)
  check "patch" (replacementBody change == "{\"limit_price\":\"11.25\",\"client_order_id\":\"fixture-next\"}" &&
    trackedId (replacementOriginal change) == oldId && replacementId change ack == Just newId)
  let confirm = confirmReplacement change ack
  let noParent = alter ("\"replaces\":\"" <> encodeUtf8 oldId <> "\"") "\"replaces\":null"
  check "sparse ack" (replacementId change (noParent ack) == Just newId &&
    not (isNothing (confirmReplacement change (noParent ack) old new)))
  let sparseNew = alter "\"filled_avg_price\":null," "" (noParent new)
  check "missing versus null average" (not (isNothing (confirmReplacement change sparseNew old new)))
  check "conflicting status at same instant" (isNothing (confirmReplacement change sparseNew old
    (snapshot True "partially_filled" "1" "04")))
  check "missing GET parent" (isNothing (confirmReplacement change (noParent ack) old (noParent new)))
  check "contradictory ack parent" (isNothing (replacementId change
    (alter (encodeUtf8 oldId) (encodeUtf8 newId) ack)))
  (result,_,child) <- require "pair" (confirm old new)
  check "effective" (result == ReplacementObserved oldId newId && trackedId child == newId)
  let event key sec bytes = B.init bytes <> ",\"" <> key <> "\":\"2026-01-02T03:04:" <> sec <> "Z\"}"
  (race,prior,_) <- require "race" (confirm (event "filled_at" "03" lost) (event "failed_at" "04" rejected))
  check "fill wins" (race == ReplacementRejected oldId newId && cumulativeFill (trackedObservation prior) == 10)
  forM_ [(old,ack),(old,rejected),(lost,new),(original,new),(old,B.init new),
         (alter (encodeUtf8 newId) (encodeUtf8 oldId) old,new),
         (old,alter (encodeUtf8 oldId) (encodeUtf8 newId) new),
         (old,alter "11.25" "10.00" new),(old,alter "fixture-next" "fixture-submit" new),
         (old,alter ":04Z" ":01Z" new),(alter ":03Z" ":01Z" old,new),
         (snapshot False "replaced" "1" "03",new)] $ \(a,b) ->
    check "inconsistent pair" (isNothing (confirm a b))
  check "wrong acknowledgement" (isNothing (replacementId change (alter (encodeUtf8 newId) (encodeUtf8 oldId) ack)))
  let someFilled = snapshot False "partially_filled" "3" "03"
  (declined,some,_) <- require "partial race" (confirm someFilled rejected)
  check "retained original" (declined == ReplacementRejected oldId newId &&
    cumulativeFill (trackedObservation some) == 3 && cancelEligible some)
  let laterPartial = snapshot False "partially_filled" "3" "05"
  forM_ [confirm laterPartial rejected,recoverReplacement change laterPartial rejected] $ \pair -> do
    (decision,observed,_) <- require "later partial fill" pair
    check "partial after rejection" (decision == ReplacementRejected oldId newId &&
      cumulativeFill (trackedObservation observed) == 3 && cancelEligible observed)
  check "reserved successor ID" (Read.target (replacementLookup change) ==
    "/v2/orders:by_client_order_id?client_order_id=fixture-next")
  (recovered,_,_) <- require "lost PATCH" (recoverReplacement change old new)
  check "recovered" (recovered == result && isNothing (recoverReplacement change old (noParent new)) &&
    isNothing (recoverReplacement change old (alter "fixture-next" "fixture-wrong" new)))
  putStrLn "PASS replacement price, reciprocal identities, fill race and incomplete evidence"
  let partial = snapshot False "partially_filled" "3" "02"
      waiting = snapshot False "pending_cancel" "3" "03"
      canceled = snapshot False "canceled" "3" "04"
  open <- require "partial" (trackOrder buy oldId partial)
  pending <- require "pending" (cancellationEvidence open waiting)
  final <- require "canceled" (cancellationEvidence pending canceled)
  filled <- require "filled" (cancellationEvidence pending (snapshot False "filled" "10" "04"))
  let fourth avg = cancellationEvidence pending
        (alter "9.75" avg (snapshot False "canceled" "4" "04"))
  check "bounded incremental fill" (not (isNothing (fourth "9.8125")) &&
    all (isNothing . fourth) ["1.00","7.3125","9.812500001","10.00"])
  reopened <- require "failed cancel" (cancellationEvidence pending (snapshot False "partially_filled" "4" "04"))
  check "further fills on open order" (cumulativeFill (trackedObservation reopened) == 4 &&
    cancelEligible reopened && cancellationResult reopened == Unresolved)
  check "eligibility" (cancelEligible open && cancelEligible child &&
    all (not . cancelEligible) [pending,final,filled,prior])
  check "quantities" (cancellationResult pending == Unresolved &&
    cancellationResult final == CancelObserved 3 && cancellationResult filled == TargetClosed Filled 10)
  forM_ [partial,alter ":04Z" ":03Z" canceled,alter "\"3\"" "\"2\"" canceled,
         alter "9.75" "9.77" canceled,alter (encodeUtf8 oldId) (encodeUtf8 newId) canceled,
         alter "fixture-submit" "fixture-next" canceled, B.init canceled] $ \bad ->
    check "cancel conflicts" (isNothing (cancellationEvidence pending bad))
  closed <- require "cancel successor" (cancellationEvidence child (snapshot True "canceled" "2" "05"))
  check "successor quantity" (cancellationResult closed == CancelObserved 2)
  check "missing lineage" (isNothing (cancellationEvidence child (alter "replaces" "missing" (snapshot True "canceled" "2" "05"))))
  let field key value bytes = B.init bytes <> ",\"" <> key <> "\":\"" <> value <> "\"}"
      assetA = field "asset_id" "10000000-0000-4000-8000-000000000001"
      assetB = field "asset_id" "10000000-0000-4000-8000-000000000002"
      closing = snapshot True "canceled" "2" "05"
  forM_ [(assetA ack,old),(ack,assetA old)] $ \(a,b) -> do
    (_,_,known) <- require "known asset" (confirmReplacement change a b new)
    check "conflicting asset after omission" (isNothing (cancellationEvidence known (assetB closing)))
    retained <- require "preserve on pending" (cancellationEvidence known (snapshot True "pending_cancel" "1" "05"))
    check "preserved asset" (isNothing (cancellationEvidence retained (assetB (snapshot True "canceled" "2" "06"))))
  check "conflicting snapshots" (isNothing (confirmReplacement change (assetA ack) (assetB old) new))
  check "contradictory position" (isNothing (confirmReplacement change
    (field "position_intent" "buy_to_open" ack) old (field "position_intent" "buy_to_close" new)))
  let at key sec = field key ("2026-01-02T03:04:" <> sec <> "Z")
  check "stale cancellation" (isNothing (cancellationEvidence pending (at "canceled_at" "02" canceled)))
  check "ordered cancellation" (not (isNothing (cancellationEvidence pending (at "canceled_at" "04" canceled))))
  let lateFill = snapshot False "filled" "10" "05"
      lateReplace = snapshot False "replaced" "0" "05"
  forM_ [confirm lateFill (snapshot True "rejected" "0" "06"),
         confirm (at "filled_at" "03" lost) (at "failed_at" "03" rejected),
         recoverReplacement change (at "filled_at" "03" lost) (at "failed_at" "03" rejected),
         confirm (at "filled_at" "03" lost) (at "failed_at" "02" rejected),
         confirm (at "filled_at" "05" lateFill) rejected,confirm lateFill rejected,
         recoverReplacement change lateFill rejected,
         recoverReplacement change lateFill (snapshot True "rejected" "0" "06"),
         confirmReplacement change (snapshot True "rejected" "0" "02") lost rejected] $ \pair -> do
    (decision,observed,_) <- require "retain later full fill" pair
    check "no inferred race" (decision == Unresolved && cumulativeFill (trackedObservation observed) == 10)
  check "late replacement" (isNothing (confirm (at "replaced_at" "05" lateReplace) new))
  check "changed expiry" (isNothing (confirm (at "expires_at" "50" old) (at "expires_at" "55" new)))
  (_,_,withExpiry) <- require "shared expiry" (confirm (at "expires_at" "50" old) new)
  check "expiration survives sparse reads" (isNothing (cancellationEvidence withExpiry (at "expires_at" "55" closing)))
  (knownRace,_,_) <- require "recovered race" (recoverReplacement change
    (at "filled_at" "03" lost) (at "failed_at" "04" rejected))
  check "explicit chronology" (knownRace == ReplacementRejected oldId newId)
  check "ordered race" (not (isNothing (confirm (at "filled_at" "03" lost) (at "failed_at" "04" rejected))))
  forM_ ["created_at","submitted_at","expires_at"] $ \key ->
    check "changed order times" (isNothing (confirmReplacement change (at key "02" ack) old (at key "03" new)))
  (_,_,sparse) <- require "retain timestamps" (confirmReplacement change (at "created_at" "02" ack) old new)
  check "cross-operation timestamp" (isNothing (cancellationEvidence sparse (at "created_at" "03" closing)))
  putStrLn "PASS pending cancellation, partial fills, competing fill and successor cancellation"
