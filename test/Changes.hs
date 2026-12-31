module Changes (changeTests) where

import Alpaca.Trading.OrderLifecycle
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
  (result,_,child) <- require "pair" (confirm old new)
  check "effective" (result == ReplacementObserved oldId newId && trackedId child == newId)
  (race,prior,_) <- require "race" (confirm lost rejected)
  check "fill wins" (race == ReplacementRejected oldId newId && cumulativeFill (trackedObservation prior) == 10)
  forM_ [(old,ack),(old,rejected),(lost,new),(original,new),(old,B.init new),
         (alter (encodeUtf8 newId) (encodeUtf8 oldId) old,new),
         (old,alter (encodeUtf8 oldId) (encodeUtf8 newId) new),
         (old,alter "11.25" "10.00" new),(old,alter "fixture-next" "fixture-submit" new),
         (old,alter ":04Z" ":01Z" new),(alter ":03Z" ":01Z" old,new),
         (snapshot False "replaced" "1" "03",new)] $ \(a,b) ->
    check "inconsistent pair" (isNothing (confirm a b))
  check "wrong acknowledgement" (isNothing (replacementId change (alter (encodeUtf8 newId) (encodeUtf8 oldId) ack)))
  putStrLn "PASS replacement price, reciprocal identities, fill race and incomplete evidence"
