module TradeUpdates (tradeUpdateTests) where

import Alpaca.Trading.Decimal (decimal, decimalText)
import Alpaca.Trading.Orders (qty, filledQty)
import Alpaca.Trading.Read (Presence(..), Token(..))
import Alpaca.Trading.TradeUpdates
import Control.Monad (forM_, unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C

assert :: String -> Bool -> IO ()
assert label = flip unless (fail label)

tradeUpdateTests :: IO ()
tradeUpdateTests = do
  forM_
    [ ("{\"stream\":\"authorization\",\"data\":{\"action\":\"authenticate\",\"status\":\"authorized\"}}",
        AuthorizationReply (Just Authenticated))
    , ("{\"stream\":\"authorization\",\"data\":{\"action\":\"listen\",\"status\":\"unauthorized\"}}",
        AuthorizationReply (Just ListenDenied))
    , ("{\"stream\":\"listening\",\"data\":{\"streams\":[\"trade_updates\"]}}",
        ListeningReply (Just ["trade_updates"]))
    , ("{\"stream\":\"listening\",\"data\":{\"streams\":false}}", ListeningReply Nothing)
    , ("{\"stream\":\"new_stream\",\"data\":[null, 1]}", OtherStream)
    , ("{\"action\":\"error\",\"data\":{\"error_message\":\"invented\"}}", ProviderError)
    ] $ \(raw, expected) -> assert "control projection" (decodeMessage raw == Right expected)

  let deep level = "{\"stream\":\"future\",\"data\":{\"nest\":" <> B.replicate level 91
                <> "0" <> B.replicate level 93 <> "}}"
      valid = "{\"stream\":\"future\",\"data\":{}}"
      padded size = valid <> B.replicate (size - B.length valid) 32
  assert "depth exactly 16" (decodeMessage (deep 14) == Right OtherStream)
  assert "size exactly 64 KiB" (decodeMessage (padded 65536) == Right OtherStream)
  forM_
    [ (deep 15, JsonTooDeep), (padded 65537, MessageTooLarge)
    , (B.singleton 255, InvalidUtf8)
    , ("{\"stream\":\"x\",\"data\":{\"a\":0,\"\\u0061\":1}}", DuplicateKey)
    , ("{\"stream\":\"x\",\"data\":{}} {}", MalformedJson)
    , ("{\"stream\":\"x\",\"data\":{", MalformedJson)
    , ("{\"stream\":\"x\"}", MalformedEnvelope)
    ] $ \(raw, reason) -> assert "bounded or malformed JSON" (decodeMessage raw == Left reason)

  let uid = "10000000-0000-4000-8000-00000000000a"
      embedded = "\"notional\":null,\"type\":\"limit\",\"time_in_force\":\"day\",\"id\":"
              <> "\"10000000-0000-4000-8000-00000000000A\",\"qty\":\"0.900\""
      make fields = "{\"stream\":\"trade_updates\",\"data\":{\"event\":\"partial_fill\","
                  <> "\"execution_id\":\"one\",\"qty\":\"0.100\",\"price\":\"12.000\","
                  <> "\"timestamp\":\"2027-01-02T03:04:01Z\",\"order\":{" <> embedded <> fields <> "}}}"
      full = ",\"status\":\"partially_filled\",\"updated_at\":\"2027-01-02T03:04:01Z\""
      quantity q = ",\"filled_qty\":" <> q
      average p = ",\"filled_avg_price\":" <> p
      examine fields = case decodeMessage (make fields) of
        Right (TradeUpdate (Just key) (Just (Update (Known "partial_fill") order (Execution event))))
          | key == uid -> pure (order, event)
        _ -> fail "expected attributable fill"
  (order, Fill PartialFill _ eventQty eventPrice ident) <-
    examine (full <> quantity "\"0.1000\"" <> average "\"12.0000\"")
  assert "event values remain exact" $
    ident == Just "one" && decimalText eventQty == "0.100" && decimalText eventPrice == "12.000"
  assert "requested amount separate" $
    (Present <$> decimal "0.900") == Just (qty order)
  assert "cumulative fields remain exact" $
    case snapshot uid order of
      Just snap -> decimalText (snapshotQuantity snap) == "0.1000"
        && (Present <$> decimal "12.0000") == Just (snapshotAverage snap)
      Nothing -> False
  (sparse, _) <- examine ""
  assert "sparse REST-shaped order survives stream projection" (filledQty sparse == Nothing)
  forM_ [("\"0\"", "", Missing), ("\"-0.00\"", average "null", ExplicitNull)] $
    \(q, p, presence) -> do
      (zero, _) <- examine (full <> quantity q <> p)
      assert "zero average presence" ((snapshotAverage <$> snapshot uid zero) == Just presence)
  (withoutAvg, _) <- examine (full <> quantity "\"0.1\"")
  (negative, _) <- examine (full <> quantity "\"-0.1\"")
  assert "incomplete positive snapshot" (snapshot uid withoutAvg == Nothing)
  assert "negative cumulative rejected" (snapshot uid negative == Nothing)
  forM_ ["\"1e-1\"", "0.1", "\"" <> C.replicate 65 '1' <> "\""] $ \bad ->
    assert "invalid cumulative stays scoped"
      (decodeMessage (make (full <> quantity bad)) == Right (TradeUpdate (Just uid) Nothing))
  let cmp x y = compareDecimal <$> decimal x <*> decimal y
  assert "exact signed comparison" $ cmp "-0.0000" "0" == Just EQ
    && cmp "0.3000" "0.30" == Just EQ
    && cmp "100000000000000000000000000000000000.000001"
           "100000000000000000000000000000000000" == Just GT
