module Fixtures where

import Alpaca.Trading.OrderLifecycle
import Control.Exception (throwIO)
import Data.Aeson (decodeStrict')
import qualified Data.ByteString.Char8 as B
import Data.ByteString (ByteString)
import Data.Text (Text)
import qualified Data.Text as T
import Lifecycle
import Peer
import System.FilePath ((</>))

old, submitted, replacement :: Text
old = "00000000-0000-4000-8000-000000000001"
submitted = "00000000-0000-4000-8000-000000000002"
replacement = "00000000-0000-4000-8000-000000000003"

buy, reprice, cancel :: KeyIntent
buy = ("submit", SubmitLimit "fixture-submit" (Terms "FIXTURE-A" 10 1000))
reprice = ("replace", ReplaceLimitPrice "fixture-replace" old 1500)
cancel = ("cancel", CancelOrder old)

type KeyIntent = (Text, Intent)
type Seed = (Text, Terms, ByteString)
type Counts = (Int, Int, Int, Int)

-- These literals are independent of the simulator's payload serializer.
post, patch, delete, getSubmit, getOld, getReplacement, findSubmit, findReplacement :: Call
post = jsonCall "POST" "/v2/orders"
  "{\"symbol\":\"FIXTURE-A\",\"qty\":\"10\",\"limit_price\":\"10.00\",\"side\":\"buy\",\"type\":\"limit\",\"time_in_force\":\"day\",\"order_class\":\"simple\",\"extended_hours\":false,\"client_order_id\":\"fixture-submit\"}"
patch = jsonCall "PATCH" "/v2/orders/00000000-0000-4000-8000-000000000001"
  "{\"limit_price\":\"15.00\",\"client_order_id\":\"fixture-replace\"}"
delete = Call "DELETE" "/v2/orders/00000000-0000-4000-8000-000000000001" Nothing
getSubmit = Call "GET" "/v2/orders/00000000-0000-4000-8000-000000000002" Nothing
getOld = Call "GET" "/v2/orders/00000000-0000-4000-8000-000000000001" Nothing
getReplacement = Call "GET" "/v2/orders/00000000-0000-4000-8000-000000000003" Nothing
findSubmit = Call "GET" "/v2/orders:by_client_order_id?client_order_id=fixture-submit" Nothing
findReplacement = Call "GET" "/v2/orders:by_client_order_id?client_order_id=fixture-replace" Nothing

jsonCall :: Text -> Text -> ByteString -> Call
jsonCall verb path body = case decodeStrict' body of
  Just value -> Call verb path (Just value)
  Nothing -> error "invalid literal fixture payload"

-- Independently scripted raw response fields. Fill quantity and event
-- quantity are intentionally separate, and each UUID has its own tuple.
replyOrder :: Text -> ByteString -> ByteString -> ByteString -> ByteString
  -> ByteString -> ByteString -> ByteString -> [(ByteString, ByteString)] -> ByteString
replyOrder uid cid quantity price status filled time hours links =
  "{" <> B.intercalate "," (map field (common ++ links ++ hourField)) <> "}"
  where
    field (key, value) = quote key <> ":" <> value
    common =
      [ ("id", uuid uid), ("client_order_id", quote cid), ("notional", "null")
      , ("type", "\"limit\""), ("time_in_force", "\"day\""), ("order_class", "\"simple\"")
      , ("asset_class", "\"us_equity\""), ("side", "\"buy\""), ("symbol", "\"FIXTURE-A\"")
      , ("qty", quote quantity), ("limit_price", quote price), ("status", quote status)
      , ("filled_qty", quote filled), ("filled_avg_price", if filled == "0" then "null" else "\"9.80\"")
      , ("updated_at", quote time)
      ]
    hourField = [("extended_hours", hours) | not (B.null hours)]

quote :: ByteString -> ByteString
quote bytes = "\"" <> bytes <> "\""

uuid :: Text -> ByteString
uuid = quote . B.pack . T.unpack

time0, time1, time2 :: ByteString
time0 = "2026-01-02T03:04:00Z"
time1 = "2026-01-02T03:04:01Z"
time2 = "2026-01-02T03:04:02Z"

submitBody :: ByteString -> ByteString -> ByteString -> ByteString
submitBody price state hours = replyOrder submitted "fixture-submit" "10" price state "0" time1 hours []

targetBody :: ByteString -> ByteString -> ByteString -> ByteString -> ByteString
targetBody quantity state filled time =
  replyOrder old "fixture-original" quantity "10.00" state filled time "false" []

newReplacement :: ByteString -> ByteString -> ByteString -> ByteString
newReplacement state fill hours =
  replyOrder replacement "fixture-replace" "4" "15.0" state fill eventTime hours [("replaces", uuid old)]
  where
    -- A later REST transition must not share the new acknowledgement time.
    eventTime = if state == "new" then time1 else time2

oldReplacement :: ByteString -> ByteString
oldReplacement hours =
  replyOrder old "fixture-original" "4" "10" "replaced" "0" time1 hours [("replaced_by", uuid replacement)]

seed10, seed4, seededPartial :: Seed
seed10 = ("fixture-original", Terms "FIXTURE-A" 10 1000, targetBody "10" "new" "0" time0)
seed4 = ("fixture-original", Terms "FIXTURE-A" 4 1000, targetBody "4" "new" "0" time0)
seededPartial = ("fixture-original", Terms "FIXTURE-A" 10 1000, targetBody "10" "partially_filled" "3" time0)

frame :: ByteString -> ByteString -> ByteString
frame event body = "{\"stream\":\"trade_updates\",\"data\":{\"event\":" <> quote event
  <> ",\"execution_id\":" <> quote ("fixture-exec-" <> event)
  <> ",\"qty\":\"2\",\"price\":\"9.80\",\"timestamp\":\"2026-01-02T03:04:01Z\",\"order\":" <> body <> "}}"

ok :: Call -> ByteString -> Script
ok call = Expect call 0 . Complete 200

ackCancel :: Script
ackCancel = Expect delete 0 (Complete 204 "")

pending :: Boundary -> IO ()
pending _ = pure ()

writeOp :: Coordinator -> Maybe WritePermit -> KeyIntent -> IO Admission
writeOp c allow (key, intent') = write c allow Execute key intent' pending

readOp :: Coordinator -> KeyIntent -> IO Settlement
readOp c (key, _) = reconcile c (grantRead c True) key pending

writable :: Coordinator -> IO (Maybe WritePermit)
writable c = grantWrite c True 30000 [Submit, Replace, Cancel] ["FIXTURE-A", "FIXTURE-B"]

withRun :: Run -> (Coordinator -> IO a) -> IO a
withRun r action = withCoordinator r action >>= either (fail . show) pure

eq :: (Eq a, Show a) => String -> a -> a -> IO ()
eq label expected actual
  | expected == actual = putStrLn (label ++ " = " ++ show actual)
  | otherwise = throwIO (userError (label ++ " expected " ++ show expected ++ ", got " ++ show actual))

expect :: (Eq a, Show a) => String -> a -> IO a -> IO ()
expect label expected action = action >>= eq label expected

checkHold :: Coordinator -> Integer -> IO ()
checkHold c n = expect "hold (cents)" (Just n) (exposure c)

checkFloor :: Coordinator -> Text -> Integer -> IO ()
checkFloor c uid n = expect "cumulative floor (shares)" (Just n) (fillFloor c uid)

checkResult :: Coordinator -> KeyIntent -> WriteReceipt -> Settlement -> IO ()
checkResult c (key, _) r s =
  expect "durable write receipt and separate settlement" (Just (Recorded r, s)) (result c key)

checkCounts :: Peer -> Counts -> IO ()
checkCounts scripted expected = do
  history <- calls scripted
  let count verb = length [() | Call actual _ _ <- history, actual == verb]
  eq "POST/PATCH/DELETE/GET" expected (count "POST", count "PATCH", count "DELETE", count "GET")
  expect "unconsumed script" 0 (remaining scripted)

scenario :: FilePath -> String -> [Seed] -> [Script] -> Counts -> (Run -> Peer -> IO ()) -> IO ()
scenario root label seeds script = scenarioWith root label fixturePolicy seeds script

scenarioWith :: FilePath -> String -> Policy -> [Seed] -> [Script] -> Counts -> (Run -> Peer -> IO ()) -> IO ()
scenarioWith root label limits seeds script counts action = do
  putStrLn ("CASE " ++ label)
  scripted <- peer script
  let r = run (root </> label) label scripted
  expect "initialize" True (initialize r limits seeds)
  action r scripted
  checkCounts scripted counts
  putStrLn ("PASS " ++ label)
