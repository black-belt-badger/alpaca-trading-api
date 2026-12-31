module Submission (submissionTests) where

import Alpaca.Trading.OrderLifecycle
import Alpaca.Trading.Read (method, target)
import Control.Monad (forM_, unless)
import qualified Data.ByteString.Char8 as B
import Data.IORef
import qualified Data.Text as T

-- Golden bytes shared by convention with the independent Client peer.
request, reply :: B.ByteString
request = "{\"symbol\":\"FIXTURE-A\",\"qty\":\"10\",\"limit_price\":\"10.00\",\"side\":\"buy\",\"type\":\"limit\",\"time_in_force\":\"day\",\"order_class\":\"simple\",\"extended_hours\":false,\"client_order_id\":\"fixture-submit\"}"
reply = "{\"id\":\"00000000-0000-4000-8000-000000000002\",\"client_order_id\":\"fixture-submit\",\"symbol\":\"FIXTURE-A\",\"asset_class\":\"us_equity\",\"qty\":\"10\",\"limit_price\":\"10.00\",\"side\":\"buy\",\"type\":\"limit\",\"time_in_force\":\"day\",\"order_class\":\"simple\",\"extended_hours\":false,\"notional\":null,\"status\":\"new\",\"filled_qty\":\"0\",\"filled_avg_price\":null,\"updated_at\":\"2026-01-02T03:04:01Z\"}"

submissionTests :: IO ()
submissionTests = do
  let terms = Terms "FIXTURE-A" 10 1000
      intent = SubmitLimit "fixture-submit" terms
      check name = flip unless (fail name)
      prepare = either (fail . show) pure . prepareDayLimitBuy
  calls <- newIORef (0 :: Int)
  let dispatch input = case prepareDayLimitBuy input of
        Left err -> pure (Just err)
        Right _ -> modifyIORef' calls (+1) >> pure Nothing
      overflow = 9223372036854775808
      bad = [SubmitLimit "cid" (Terms "X" q p) | (q,p) <-
               [(0,1),(-1,1),(1,0),(1,-1),(overflow,1),(1,overflow)]]
         ++ [SubmitLimit cid terms | cid <- ["","x y","a/b","a\"b","a\n","λ",T.replicate 65 "a"]]
         ++ [SubmitLimit "cid" (Terms s 1 1) | s <-
               ["","x","A B","A/B","A\"B","A.B.C","A-",".B","BTC/USD",T.replicate 17 "X"]]
         ++ [ReplaceLimitPrice "cid" "id" 1, CancelOrder "id"]
  forM_ bad $ \input -> dispatch input >>= check "explicit refusal" . (== Just InvalidIntent)
  readIORef calls >>= check "refused request dispatched" . (== 0)
  dispatch intent >>= check "valid dispatch control" . (== Nothing)
  readIORef calls >>= check "dispatch control count" . (== 1)
  buy <- prepare intent
  again <- prepare intent
  check "exact stable bytes" (submissionBody buy == request && submissionBody again == request)
  check "stable lookup" (submissionClientId buy == "fixture-submit" &&
    method (submissionLookup buy) == "GET" &&
    target (submissionLookup buy) == "/v2/orders:by_client_order_id?client_order_id=fixture-submit")
  let cid = T.replicate 64 "Z"
  forM_ [(1,"0.01"),(99,"0.99"),(101,"1.01"),(9223372036854775807,"92233720368547758.07")] $ \(n,expected) -> do
    item <- prepare (SubmitLimit cid (Terms "BRK.B" 1 n))
    check "exact cents" (("\"limit_price\":\"" <> expected <> "\"") `B.isInfixOf` submissionBody item)
    check "ID spelling" (submissionClientId item == cid)
  case submissionEvidence buy reply of
    Just ("00000000-0000-4000-8000-000000000002", observed) ->
      check "frozen observation" (observedStatus observed == New && cumulativeFill observed == 0)
    _ -> fail "frozen response"
  let replace old new = case B.breakSubstring old reply of
        (a,b) | not (B.null b) -> a <> new <> B.drop (B.length old) b
        _ -> error "unknown fixture field"
  forM_ [("fixture-submit","other"),("FIXTURE-A","OTHER"),("us_equity","crypto"),
         ("10.00","10.001"),("buy","sell"),("day","gtc"),("simple","bracket"),
         ("false","true"),("\"10\"","\"12\""),("\"new\"","\"filled\""),
         ("\"symbol\"","\"qty\":\"2\",\"symbol\"")] $ \(old,new) ->
    check "conflicting response" (submissionEvidence buy (replace old new) == Nothing)
  check "empty simple spelling" (submissionEvidence buy (replace "simple" "") == submissionEvidence buy reply)
  let denial = "{\"code\":40310000,\"message\":\"insufficient buying power\"}"
      filled price = replace "\"status\":\"new\",\"filled_qty\":\"0\",\"filled_avg_price\":null"
        ("\"status\":\"filled\",\"filled_qty\":\"10\",\"filled_avg_price\":\"" <> price <> "\"")
  check "denial" (submissionDenied 403 denial && not (submissionDenied 422 denial)
    && not (submissionDenied 403 "{}") && not (submissionDenied 403 (B.init denial <> ",\"code\":40310000}")))
  forM_ ["duplicate client order ID", "client_order_id must be unique", "other", ""] $ \msg ->
    check "ambiguous denial" (not (submissionDenied 403
      ("{\"code\":40310000,\"message\":\"" <> msg <> "\"}")))
  check "mixed envelope" (not (submissionDenied 403 (B.init denial <> ",\"status\":\"new\"}")))
  check "fill average" (submissionEvidence buy (filled "9.999") /= Nothing &&
    all ((== Nothing) . submissionEvidence buy . filled) ["0","-1","10.001"])
  let stamp bytes key time = B.init bytes <> ",\"" <> key <> "\":" <> time <> "}"
      prior = "\"2026-01-02T03:04:00Z\""
      later = "\"2026-01-02T03:04:02Z\""
      complete = filled "10"
  check "consistent fill time" (submissionEvidence buy (stamp complete "filled_at" prior) /= Nothing)
  forM_ [stamp reply key prior | key <- ["filled_at","canceled_at","expired_at","failed_at","replaced_at"]]
    $ \bytes -> check "conflicting terminal time" (submissionEvidence buy bytes == Nothing)
  forM_ [stamp complete "filled_at" later, stamp complete "filled_at" "null",
         stamp reply "submitted_at" later, stamp reply "created_at" later,
         stamp (stamp complete "filled_at" prior) "submitted_at" "\"2026-01-02T03:04:01Z\"",
         stamp reply "order_type" "\"market\"",stamp reply "trail_price" "\"5\""]
    $ \bytes -> check "inconsistent order" (submissionEvidence buy bytes == Nothing)
  forM_ [("position_intent","sell_to_open"),("position_intent","sell_to_close"),
         ("event_outcome","yes"),("ratio_qty","1"),("origin","broker"),
         ("broker_reason","liquidation"),("expires_at","invalid")] $ \(key,value) ->
    check "conflicting product" (submissionEvidence buy (stamp reply key ("\"" <> value <> "\"")) == Nothing)
  let created = stamp (stamp reply "submitted_at" prior) "created_at" "\"2026-01-02T03:04:01Z\""
  forM_ ["buy_to_open","buy_to_close"] $ \value ->
    check "compatible buy intent" (submissionEvidence buy
      (stamp (stamp created "origin" "\"client\"") "position_intent" ("\"" <> value <> "\"")) /= Nothing)
  putStrLn "PASS day limit buy, exact bytes, identity, zero dispatch on refusals and matching evidence"
