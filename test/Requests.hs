{-# LANGUAGE OverloadedStrings #-}
module Requests (requests) where

import Prelude hiding (until)
import Control.Monad (forM_, unless)
import Data.Char (isAscii)
import Data.Text (Text)
import qualified Data.Text as T
import Alpaca.Trading.Account
import Alpaca.Trading.Assets
import Alpaca.Trading.Clock
import Alpaca.Trading.Orders
import Alpaca.Trading.Positions
import Alpaca.Trading.Read

expect :: Text -> Either Validation (TradingRead a) -> IO ()
expect wire result = case result of
  Right r | method r == "GET", target r == wire, T.all isAscii wire
          , path r == T.takeWhile (/= '?') wire
          , let keys = map fst (query r)
          , and [k `notElem` drop (n+1) keys | (n,k) <- zip [0..] keys] -> pure ()
  _ -> fail ("target mismatch for " ++ T.unpack (T.takeWhile (/= '?') wire))

refuse :: Validation -> Either Validation a -> IO ()
refuse reason result = unless (either (== reason) (const False) result) $
  fail ("expected " ++ show reason)

requests :: IO ()
requests = do
  expect "/v2/account" (Right account)
  expect "/v2/clock" (Right clock)
  expect "/v3/clock" (marketClocks [] Nothing)
  expect "/v3/clock?markets=NYSE,LSE" (marketClocks ["NYSE","LSE"] Nothing)
  expect "/v3/clock?time=2032-03-01T10%3A15%3A00Z" (marketClocks [] (Just "2032-03-01T10:15:00Z"))
  expect "/v3/clock?markets=XNAS&time=2032-03-01T10%3A15%3A00%2B01%3A00"
    (marketClocks ["XNAS"] (Just "2032-03-01T10:15:00+01:00"))
  forM_ ["", "NYSE,LSE", "a", "X Y", "A&B", "é", "A/"] $ \code ->
    refuse InvalidFilter (marketClocks [code] Nothing)
  forM_ ["", "2032-02-31T12:00:00Z", "2032-02-01T12:00:00"] $ \t ->
    refuse InvalidTime (marketClocks [] (Just t))

  expect "/v2/positions" (Right positions)
  let uid = "01234567-89Ab-cdef-0123-456789abcdef"
  forM_ [("A","A"), ("q.R-Z_1","q.R-Z_1"), ("ZZ/yy","ZZ%2Fyy"),(uid,uid)] $ \(raw,key) -> do
    expect ("/v2/assets/" <> key) (asset raw)
    expect ("/v2/positions/" <> key) (position raw)
  forM_ ["",".","..","A/.","../x","x/..","/a","a/","a//b","a/b/c","a b","a\t"
        ,"a\DEL","π","a\\b","x?y","x#z","%2f","test%2Fcase","a:b","a&b","a=b"
        ,"https://host","//v2/orders","a+","a~","a\0"] $ \bad -> do
    refuse InvalidIdentifier (asset bad)
    refuse InvalidIdentifier (position bad)
  forM_ ["",T.tail uid,uid<>"0","x"<>T.tail uid,"０"<>T.tail uid,T.filter (/= '-') uid
        ,T.replace "-" "_" uid,uid<>"?nested=true",uid<>"/"] $ \bad ->
    refuse InvalidOrderId (order bad Nothing)
  let base = "/v2/orders/" <> uid
  expect base (order uid Nothing)
  expect (base <> "?nested=true") (order uid (Just True))
  expect (base <> "?nested=false") (order uid (Just False))
  opaqueQueries
  assetQueries
  orderQueries
  putStrLn "PASS released targets, multi-market clocks, identifiers, filters and pagination"

opaqueQueries :: IO ()
opaqueQueries = do
  let f = noOrderFilters
      lookupTarget = "/v2/orders:by_client_order_id?client_order_id="
  forM_ [("x","x"),("test%2Fcase","test%252Fcase"),(" π+%&=#?/","%20%CF%80%2B%25%26%3D%23%3F%2F")
        ,("~._-","~._-"),(T.replicate 128 "🌱", T.replicate 128 "%F0%9F%8C%B1")] $ \(raw,wire) ->
    expect (lookupTarget <> wire) (orderByClientId raw)
  refuse InvalidClientId (orderByClientId (T.replicate 129 "🌱"))
  forM_ ["", " ", "  ", "\x2003", "\x2028", "\x2029", " \x2028\x2003\x2029 "
        ,"x\n", "x\t", "x\DEL", "x\x85"] $ \bad -> do
    refuse InvalidClientId (orderByClientId bad)
    refuse InvalidSymbols (orders f{symbols=["A",bad]})
    refuse InvalidCursor (orders f{beforeOrderId=Just bad})
    refuse InvalidCursor (orders f{afterOrderId=Just bad})
  let raw = "\x2028X\x2029"
      wire = "%E2%80%A8X%E2%80%A9"
  expect (lookupTarget <> wire) (orderByClientId raw)
  expect ("/v2/orders?symbols=A," <> wire) (orders f{symbols=["A",raw]})
  expect ("/v2/orders?before_order_id=" <> wire) (orders f{beforeOrderId=Just raw})
  expect ("/v2/orders?after_order_id=" <> wire) (orders f{afterOrderId=Just raw})

assetQueries :: IO ()
assetQueries = do
  let f = noAssetFilters
      check q filters = expect ("/v2/assets?" <> q) (assets filters)
  expect "/v2/assets" (assets f)
  check "status=inactive" f{filterStatus=Just "inactive"}
  check "asset_class=crypto" f{filterClass=Just "crypto"}
  check "exchange=AMEX,ARCA,BATS,NYSE,NASDAQ,NYSEARCA,OTC,TXSE"
    f{filterExchanges=["AMEX","ARCA","BATS","NYSE","NASDAQ","NYSEARCA","OTC","TXSE"]}
  check "attributes=ptp_no_exception,ptp_with_exception,ipo,has_options,options_late_close,fractional_eh_enabled"
    f{filterAttributes=["ptp_no_exception","ptp_with_exception","ipo","has_options","options_late_close","fractional_eh_enabled"]}
  check "status=active&asset_class=us_index&exchange=INDEX,NYSE&attributes=overnight_tradable,overnight_halted"
    (AssetFilters (Just "active") (Just "us_index") ["INDEX","NYSE"] ["overnight_tradable","overnight_halted"])
  forM_ [f{filterExchanges=["INDEX"]}, f{filterClass=Just "us_equity",filterExchanges=["INDEX"]}
        ,f{filterExchanges=["CRYPTO"]},f{filterExchanges=["NYSE,AMEX"]},f{filterClass=Just "all"}
        ,f{filterStatus=Just "ACTIVE"},f{filterAttributes=["other"]},f{filterAttributes=[""]}
        ,f{filterClass=Just "crypto",filterExchanges=["NYSE"]}] $
    refuse InvalidFilter . assets

orderQueries :: IO ()
orderQueries = do
  let f = noOrderFilters
      check q filters = expect ("/v2/orders?" <> q) (orders filters)
      a = "2034-02-28T12:00:00.123456789012Z"
      b = "2034-02-28T12:00:00.123456789013Z"
  expect "/v2/orders" (orders f)
  forM_ ["open","closed","all"] $ \s -> check ("status="<>s) f{status=Just s}
  check "limit=1" f{limit=Just 1}
  check "limit=500" f{limit=Just 500}
  check "direction=desc" f{direction=Just "desc"}
  check "nested=true" f{nested=Just True}
  check "side=buy" f{side=Just "buy"}
  check "asset_class=all" f{classes=["all"]}
  check "asset_class=us_equity,us_option,crypto,crypto_perp,treasury,event_contract,corporate,global_equity,us_index,us_equity_chain,ipo"
    f{classes=["us_equity","us_option","crypto","crypto_perp","treasury","event_contract","corporate","global_equity","us_index","us_equity_chain","ipo"]}
  check "symbols=A%20B,%2B%26%3D%25,%CF%80" f{symbols=["A B","+&=%","π"]}
  check "before_order_id=A%26after%3DB" f{beforeOrderId=Just "A&after=B"}
  check "after_order_id=%20x%2Fy" f{afterOrderId=Just " x/y"}
  check "after=2034-02-28T12%3A00%3A00.123456789012Z" f{after=Just a}
  check "until=2034-02-28T12%3A00%3A00Z" f{until=Just "2034-02-28T12:00:00.000+00:00"}
  check ("status=open&limit=2&after=2034-02-28T12%3A00%3A00.123456789012Z" <>
         "&until=2034-02-28T12%3A00%3A00.123456789013Z&direction=asc&nested=false" <>
         "&symbols=AAA,ZZUSD&side=sell&asset_class=us_option,crypto")
    (OrderFilters (Just "open") (Just 2) (Just a) (Just b) (Just "asc") (Just False)
      ["AAA","ZZUSD"] (Just "sell") ["us_option","crypto"] Nothing Nothing)
  forM_ [0,-1,501] $ \n -> refuse InvalidLimit (orders f{limit=Just n})
  forM_ [f{direction=Just "up"},f{classes=["all","crypto"]},f{classes=["zz"]}
        ,f{status=Just "open&limit=9"},f{side=Just "BUY"}] $ refuse InvalidFilter . orders
  forM_ ["a,b","A/B"] $ \s -> refuse InvalidSymbols (orders f{symbols=["A",s]})
  forM_ [f{after=Just b,until=Just a}, f{after=Just a,until=Just a},f{after=Just "yesterday"}
        ,f{after=Just "2034-01-01T10:00:00+01:00"}] $ refuse InvalidTime . orders
  forM_ [f{beforeOrderId=Just "x"}, f{afterOrderId=Just "x"}] $ \cursor -> do
    refuse InvalidCursor (orders cursor{after=Just a})
    refuse InvalidCursor (orders cursor{until=Just b})
    refuse InvalidCursor (orders cursor{after=Just "yesterday"})
  refuse InvalidCursor (orders f{beforeOrderId=Just "x",afterOrderId=Just "x"})
