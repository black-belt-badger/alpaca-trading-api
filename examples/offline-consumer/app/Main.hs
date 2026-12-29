{-# LANGUAGE OverloadedStrings #-}
module Main where

import Alpaca.Trading.Account
import Alpaca.Trading.Assets
import Alpaca.Trading.Clock
import Alpaca.Trading.Decimal
import Alpaca.Trading.Orders
import Alpaca.Trading.Positions
import Alpaca.Trading.Read
import Control.Monad (unless)
import Data.ByteString (ByteString)
import Data.Text (Text)

check :: Text -> TradingRead a -> ByteString -> (a -> Bool) -> IO ()
check expected r body matches = do
  unless (method r == "GET" && target r == expected) (fail "route mismatch")
  case decodeResponse r 200 [] body of
    Success _ x | matches x -> pure ()
    _ -> fail "projection mismatch"
  case decodeResponse r 403 [] body of
    Failure 403 Forbidden _ -> pure ()
    _ -> fail "status mismatch"

ready :: Either Validation a -> IO a
ready = either (fail . show) pure

main :: IO ()
main = do
  directory <- ready (assets noAssetFilters)
  instrument <- ready (asset "QA/QB")
  holding <- ready (position "QA")
  page <- ready (orders noOrderFilters{limit=Just 1})
  byId <- ready (order "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" (Just False))
  byClient <- ready (orderByClientId "local+1")
  let assetBody = "{\"id\":\"abababab-0000-1212-3456-7890abcdef00\",\"class\":\"crypto\",\
        \\"symbol\":\"QA/QB\",\"exchange\":\"CRYPTO\",\"name\":\"Synthetic pair\",\
        \\"status\":\"active\",\"tradable\":false,\"shortable\":false,\
        \\"marginable\":false,\"fractionable\":true}"
      positionBody = "{\"asset_id\":\"cccccccc-1111-2222-1234-aaaabbbbcccc\",\"symbol\":\"QA\",\
        \\"asset_class\":\"us_equity\",\"exchange\":\"\",\"asset_marginable\":true,\
        \\"qty\":\"2.00\",\"side\":\"long\",\"cost_basis\":\"4\",\"market_value\":\"4\",\
        \\"avg_entry_price\":\"2\",\"current_price\":\"2\",\"lastday_price\":\"2\",\
        \\"change_today\":\"0\",\"unrealized_pl\":\"0\",\"unrealized_plpc\":\"0\",\
        \\"unrealized_intraday_pl\":\"0\",\"unrealized_intraday_plpc\":\"0\"}"
      orderBody = "{\"type\":\"market\",\"notional\":null,\"time_in_force\":\"day\"}"
  check "/v2/account" (account :: TradingRead Account)
    "{\"id\":\"abababab-0000-1212-3456-7890abcdef01\",\"status\":\"PAPER_ONLY\"}"
    ((== Known "PAPER_ONLY") . accountStatus)
  check "/v2/clock" (clock :: TradingRead Clock)
    "{\"timestamp\":\"2035-05-01T10:00:00Z\",\"is_open\":false,\
    \\"next_open\":\"2035-05-01T14:00:00Z\",\"next_close\":\"2035-05-01T19:00:00Z\"}"
    (not . isOpen)
  check "/v2/assets" (directory :: TradingRead [Asset]) ("[" <> assetBody <> "]")
    ((== ["QA/QB"]) . map assetSymbol)
  check "/v2/assets/QA%2FQB" (instrument :: TradingRead Asset) assetBody (not . tradable)
  check "/v2/positions" (positions :: TradingRead [Position]) "[]" null
  check "/v2/positions/QA" (holding :: TradingRead Position) positionBody
    ((== "2.00") . decimalText . positionQty)
  check "/v2/orders?limit=1" (page :: TradingRead [Order]) ("[" <> orderBody <> "]")
    ((== [Known "day"]) . map timeInForce)
  check "/v2/orders/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee?nested=false"
    (byId :: TradingRead Order) orderBody ((== Nothing) . notional)
  check "/v2/orders:by_client_order_id?client_order_id=local%2B1"
    (byClient :: TradingRead Order) orderBody ((== Known "market") . orderType)
  putStrLn "PASS installed caller: nine synthetic GET targets, projections and refusals"
