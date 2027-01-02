{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Monad (forM_, unless)
import Data.Aeson (Key, Value(..), object, encode, (.=))
import GHC.Exts (fromList)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as Char8
import qualified Data.ByteString.Lazy as L
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time (UTCTime)
import Alpaca.Trading.Account
import Alpaca.Trading.Assets
import Alpaca.Trading.Clock
import Alpaca.Trading.Decimal
import Alpaca.Trading.Orders
import Alpaca.Trading.Positions
import Alpaca.Trading.Read
import Requests
import Submission (submissionTests)
import Changes (changeTests)
import TradeUpdates (tradeUpdateTests)

assert :: String -> Bool -> IO ()
assert label = flip unless (fail label)

bytes :: Value -> B.ByteString
bytes = L.toStrict . encode

emptyRates :: Rates
emptyRates = Rates Nothing Nothing Nothing

success :: Eq a => TradingRead a -> Value -> a -> IO ()
success r v x = assert "projection mismatch" (decodeResponse r 200 [] (bytes v) == Success emptyRates x)

bad :: TradingRead a -> Value -> IO ()
bad r v = case decodeResponse r 200 [] (bytes v) of
  Failure 200 MalformedSuccess _ -> pure ()
  _ -> fail "malformed projection accepted"

build :: Either Validation a -> IO a
build = either (fail . show) pure

-- Required, optional, and nullable keys are independent dimensions.
-- Mutate each modeled key in isolation, including inside list members.
type Fields = [(Key, Value)]

fields :: (Value -> IO ()) -> (Value -> IO ()) -> Fields -> Fields -> [Key] -> IO ()
fields accept reject mandatory options nullableKeys = do
  let full = mandatory ++ options
      change k v = object ((k,v) : filter ((/= k) . fst) full)
  accept (object mandatory)
  accept (object (("future",object []) : full))
  forM_ full $ \(k,v) -> do
    let omitted = object (filter ((/= k) . fst) full)
    (if k `elem` map fst mandatory then reject else accept) omitted
    (if k `elem` nullableKeys then accept else reject) (change k Null)
    reject (change k (Number 7))
    reject (change k (object []))
    case v of
      Bool _ -> reject (change k (String "true"))
      _ -> reject (change k (Bool True))

accepts :: TradingRead a -> Value -> IO ()
accepts r v = case decodeResponse r 200 [] (bytes v) of
  Success _ _ -> pure ()
  _ -> fail "valid projection rejected"

single :: TradingRead a -> Fields -> Fields -> [Key] -> IO ()
single r = fields (accepts r) (bad r)

collection :: Eq a => TradingRead [a] -> Fields -> Fields -> [Key] -> a -> IO ()
collection r must opt ns x = do
  let good = object (must ++ opt)
      pair v = arrayOf [good,v]
  success r (arrayOf []) []
  success r (pair good) [x,x]
  bad r good
  bad r (pair Null)
  fields (accepts r . pair) (bad r . pair) must opt ns

arrayOf :: [Value] -> Value
arrayOf = Array . fromList

uid, group :: Text
uid = "12345678-9aBC-def0-1111-222233334444"
group = "aaaaaaaa-0000-BBBB-cccc-123456789012"

moment, later :: Value
moment = String "2032-03-01T01:00:00.123456789012+02:30"
later = String "2032-03-01T01:00:01.000000001-01:00"

utc, utcLater :: UTCTime
utc = read "2032-02-29 22:30:00.123456789012 UTC"
utcLater = read "2032-03-01 02:00:01.000000001 UTC"

money :: Text -> Decimal
money = maybe (error "bad test amount") id . decimal

accountCases :: IO ()
accountCases = do
  let must = ["id" .= uid,"status" .= String "PAPER_ONLY"]
      opt = ["account_number" .= String "local", "currency" .= String "ZZZ","cash" .= String "-1.0"
            ,"buying_power" .= String "2","portfolio_value" .= String "3.00","equity" .= String "4"
            ,"trading_blocked" .= True,"account_blocked" .= False]
      minimal = Account uid (Known "PAPER_ONLY") Missing Nothing Nothing Nothing Nothing Nothing Nothing Nothing
  single account must opt ["account_number"]
  success account (object must) minimal
  success account (object (must++opt)) (Account uid (Known "PAPER_ONLY") (Present "local") (Just "ZZZ")
    (Just (money "-1.0")) (Just (money "2")) (Just (money "3.00")) (Just (money "4")) (Just True) (Just False))
  success account (object (("account_number",Null):must)) minimal{accountNumber=ExplicitNull}
  success account (object ["id" .= uid,"status" .= String "other"]) minimal{accountStatus=Unknown "other"}
  bad account (object ["id" .= String "short","status" .= String "ACTIVE"])
  let balance t = object (("cash",String t):must)
  forM_ ["0","-0.00","1.123456789","-1.1234567890",T.replicate 64 "1","-0."<>T.replicate 61 "0"] $ \t -> do
    assert "decimal exact" ((decimalText <$> decimal t) == Just t)
    success account (balance t) minimal{cash=decimal t}
  forM_ ["", "-", " 0", "0 ", "0\n","1e3","+1","-.1",".1","0.","1..2","１","٠"
        ,T.replicate 65 "1","-0."<>T.replicate 62 "1"] $ \t -> do
    assert "invalid decimal" (decimal t == Nothing)
    bad account (balance t)

clockCases :: IO ()
clockCases = do
  let rest = ["next_open" .= later,"is_open" .= False,"next_close" .= String "2033-01-01t00:00:00z"]
      must = ("timestamp",moment):rest
  single clock must [] []
  success clock (object must) (Clock utc False utcLater (read "2033-01-01 00:00:00 UTC"))
  forM_ ["2031-02-29T00:00:00Z","2032-02-29 00:00:00Z","2032-02-29T00:00:00"
        ,"2032-02-29T00:00:00+24:00","2032-02-29T00:00:00-03:60","2032-02-29T00:00:00+0000"
        ,"2032-02-29T24:00:00Z","2032-02-29T23:60:00Z","2032-02-29T00:00:61Z"
        ,"2032-02-29T00:00:00.Z","2032-02-29T00:00:00.1234567890123Z","2032-02-29T00:00:00Z "] $
    \t -> bad clock (object (("timestamp",String t):rest))

marketClockCases :: IO ()
marketClockCases = do
  req <- build (marketClocks ["NYSE","LSE"] Nothing)
  observed <- build (clockTimestamp "2032-11-26T12:59:00-05:00")
  nextSession <- build (clockTimestamp "2032-11-29T09:30:00-05:00")
  earlyClose <- build (clockTimestamp "2032-11-26T13:00:00-05:00")
  let venue code label zone = ["acronym" .= String code, "name" .= String label, "timezone" .= String zone]
      ny = venue "NYSE" "Synthetic US venue" "America/New_York"
      uk = venue "LSE" "Synthetic UK venue" "Europe/London"
      close = String "2032-11-26T13:00:00-05:00"
      open = String "2032-11-29T09:30:00-05:00"
      observation = String "2032-11-26T12:59:00-05:00"
      row m phase = ["market" .= object m, "timestamp" .= observation, "is_market_day" .= True
                    ,"phase" .= String phase, "phase_until" .= close
                    ,"next_market_open" .= open, "next_market_close" .= close]
      envelope xs = object ["clocks" .= xs]
      expected m phase = MarketClock m observed True nextSession earlyClose phase earlyClose
      routing = ["mic" .= String "XNYS", "bic" .= String "DEMOUS33XXX"]
      first = row (ny ++ routing) "core"
      checkMarket m = envelope [object (replace "market" (object m) first)]
      one o = envelope [o]
  success req (envelope ([] :: [Value])) []
  success req (envelope [object first, object (row uk "future-phase")])
    [expected (Market "NYSE" "Synthetic US venue" "America/New_York" (Just "XNYS") (Just "DEMOUS33XXX")) (Known "core")
    ,expected (Market "LSE" "Synthetic UK venue" "Europe/London" Nothing Nothing) (Unknown "future-phase")]
  forM_ ["closed","overnight","pre","core","lunch","post"] $ \phase ->
    success req (envelope [object (row uk phase)])
      [expected (Market "LSE" "Synthetic UK venue" "Europe/London" Nothing Nothing) (Known phase)]
  fields (accepts req . one) (bad req . one) first [] []
  forM_ [("mic",String "NY"),("mic",String "nyse"),("bic",String "INVALID"),("mic",Null),("bic",Null)] $
    \(k,v) -> bad req (checkMarket (replace k v ny))
  forM_ ny $ \(key,_) -> bad req (checkMarket (filter ((/=key) . fst) ny))
  bad req (object [])
  bad req (object ["clocks" .= Null])
  bad req (arrayOf [object first])
  bad req (envelope [object first, object (replace "phase_until" (String "tomorrow") first)])
  forM_ ["2017-01-01T00:59:60+01:00", "2032-11-26T12:59:00.12345678901239-05:00"] $ \raw -> do
    _ <- build (marketClocks ["LSE"] (Just raw))
    case decodeResponse req 200 [] (bytes (one (object (replace "timestamp" (String raw) first)))) of
      Success _ [c] -> assert "lossless clock timestamp" (clockTimestampText (clockTime c) == raw)
      _ -> fail "valid RFC 3339 clock rejected"
  forM_ ["2016-01-31T23:59:60Z","2016-02-01T00:59:60+01:00","2032-11-26T23:59:60Z","2032-11-30T12:59:60Z","2032-11-26T12:59:00.1.2Z"] $ \raw -> do
    assert "invalid clock query time" (either (== InvalidTime) (const False) (marketClocks [] (Just raw)))
    bad req (one (object (replace "timestamp" (String raw) first)))
  let ambiguous raw = case decodeResponse req 200 [] raw of
        Failure 200 MalformedSuccess _ -> pure ()
        _ -> fail "ambiguous clock JSON"
  ambiguous "{\"clocks\":[],\"clocks\":[null]}"
  ambiguous "{\"clocks\":[null],\"clocks\":[]}"
  ambiguous "{\"extra\":{\"a\":1,\"a\":2},\"clocks\":[]}"
  let deepMetadata content = "{\"clocks\":[],\"extra\":" <> Char8.replicate 24 '[' <> content <> Char8.replicate 24 ']' <> "}"
  assert "deep extension allowed" (decodeResponse req 200 [] (deepMetadata "null") == Success emptyRates [])
  ambiguous (deepMetadata "{\"a\":1,\"a\":2}")

  statuses req

replace :: Key -> Value -> Fields -> Fields
replace k v xs = (k,v) : filter ((/= k) . fst) xs

assetCases :: IO ()
assetCases = do
  r <- build (asset "Q")
  rs <- build (assets noAssetFilters)
  let must = ["id" .= uid,"class" .= String "crypto_perp","exchange" .= String "ERSX","symbol" .= String "Q"
             ,"name" .= String "Synthetic","status" .= String "inactive","tradable" .= False
             ,"marginable" .= True,"shortable" .= False,"fractionable" .= True]
      opt = ["min_order_size" .= String "1","min_trade_increment" .= String "2","price_increment" .= String "3"
            ,"attributes" .= arrayOf [String "ipo",String "soon"],"cusip" .= String "code"
            ,"margin_requirement_long" .= String "4","margin_requirement_short" .= String "5"]
      x = Asset uid (Known "crypto_perp") (Known "ERSX") "Q" "Synthetic" (Known "inactive") False True False True
            (Just (money "1")) (Just (money "2")) (Just (money "3")) (Just [Known "ipo",Unknown "soon"])
            (Present "code") (Just (money "4")) (Just (money "5"))
      full = must ++ opt
  single r must opt ["cusip"]
  collection rs must opt ["cusip"] x
  success r (object (("maintenance_margin_requirement",Bool False):full)) x
  success r (object (replace "cusip" Null full)) x{cusip=ExplicitNull}
  success r (object (replace "exchange" (String "") full)) x{assetExchange=Known ""}
  success r (object (replace "class" (String "new") full)) x{assetClass=Unknown "new"}
  bad r (object (replace "name" (String "") must))
  bad r (object (replace "id" (String "bad") must))
  bad r (object (replace "attributes" (arrayOf [Null]) full))

positionCases :: IO ()
positionCases = do
  r <- build (position "Q")
  let must = ["asset_id" .= uid,"symbol" .= String "Q","exchange" .= String "","asset_class" .= String "us_equity"
             ,"avg_entry_price" .= String "1","qty" .= String "2","side" .= String "short"
             ,"market_value" .= String "3","cost_basis" .= String "4","unrealized_pl" .= String "-5.0"
             ,"unrealized_plpc" .= String "-6","unrealized_intraday_pl" .= String "7"
             ,"unrealized_intraday_plpc" .= String "8","current_price" .= String "9"
             ,"lastday_price" .= String "10","change_today" .= String "11","asset_marginable" .= True]
      opt = ["qty_available" .= String "12"]
      x = Position uid "Q" (Known "") (Known "us_equity") (money "1") (money "2") (Known "short")
            (money "3") (money "4") (money "-5.0") (money "-6") (money "7") (money "8")
            (money "9") (money "10") (money "11") True (Just (money "12"))
  single r must opt []
  collection positions must opt [] x
  success r (object (must++opt)) x
  forM_ [Known "long",Unknown "other"] $ \token -> do
    let spelling = case token of Known t -> t; Unknown t -> t
    success r (object (replace "side" (String spelling) (must++opt))) x{positionSide=token}
  bad r (object (replace "asset_id" (String "bad") must))

orderCases :: IO ()
orderCases = do
  r <- build (order uid (Just True))
  c <- build (orderByClientId "local")
  rs <- build (orders noOrderFilters)
  let must = ["notional" .= Null,"type" .= String "limit","time_in_force" .= String "gtd"]
      legMust = ["symbol" .= String "Z","type" .= String "stop","time_in_force" .= String "day"
                ,"notional" .= String "12","qty" .= String "13","side" .= String "buy"]
      legOpt = ["id" .= group,"status" .= String "held","filled_qty" .= String "14","group_id" .= uid
               ,"group_role" .= String "stop_loss","limit_price" .= String "15","stop_price" .= String "16"
               ,"legs" .= arrayOf []]
      child = OrderLeg "Z" (Known "stop") (Known "day") (Just (money "12")) (Just (money "13"))
        (Known "buy") (Just group) (Just (Known "held")) (Just (money "14")) (Just uid)
        (Just (Known "stop_loss")) (Present (money "15")) (Present (money "16")) (Present ())
      leg = legMust ++ legOpt
      opt = ["id" .= uid,"client_order_id" .= String "local","order_class" .= String "bracket"
            ,"asset_class" .= String "us_option","asset_id" .= group,"symbol" .= String "Q","side" .= String "sell"
            ,"status" .= String "pending_review","qty" .= String "1.1234567890","filled_qty" .= String "2"
            ,"filled_avg_price" .= String "3","limit_price" .= String "4","stop_price" .= String "5"
            ,"submitted_at" .= moment,"updated_at" .= later,"filled_at" .= String "2032-04-04T00:00:00Z"
            ,"group_id" .= group,"group_role" .= String "entry","legs" .= arrayOf [object leg]]
      x = Order Nothing (Known "limit") (Known "gtd") (Just uid) (Just "local") (Just (Known "bracket"))
        (Just (Reported (Known "us_option"))) (Just (Reported group)) (Just (Reported "Q"))
        (Just (Reported (Known "sell"))) (Just (Known "pending_review")) (Present (money "1.1234567890"))
        (Just (money "2")) (Present (money "3")) (Present (money "4")) (Present (money "5"))
        (Just utc) (Just utcLater) (Present (read "2032-04-04 00:00:00 UTC")) (Just group)
        (Just (Known "entry")) (Present [child])
      ns = ["notional","qty","filled_avg_price","limit_price","stop_price","filled_at","legs"]
      full = must ++ opt
      sparse = Order Nothing (Known "limit") (Known "gtd") Nothing Nothing Nothing Nothing Nothing Nothing
        Nothing Nothing Missing Nothing Missing Missing Missing Nothing Nothing Missing Nothing Nothing Missing
      wrap v = object (replace "legs" (arrayOf [v]) full)
      legFields ok no = fields (ok . wrap) (no . wrap) legMust legOpt ["notional","qty","limit_price","stop_price","legs"]
  collection rs must opt ns x
  legFields (accepts rs . arrayOf . pure) (bad rs . arrayOf . (object full :) . pure)
  forM_ [r,c] $ \readOrder -> do
    single readOrder must opt ns
    legFields (accepts readOrder) (bad readOrder)
    success readOrder (object full) x
    success readOrder (object must) sparse
    success readOrder (object (replace "notional" (String "0.1234567890") must)) sparse{notional=Just (money "0.1234567890")}
    success readOrder (object (("status",String "future"):("order_class",String ""):must))
      sparse{orderStatus=Just (Unknown "future"),orderClass=Just (Known "")}
    success readOrder (object ([(k,Null) | k <- ns] ++ drop 1 must))
      sparse{qty=ExplicitNull,filledAvgPrice=ExplicitNull,limitPrice=ExplicitNull,stopPrice=ExplicitNull
            ,filledAt=ExplicitNull,legs=ExplicitNull}
    bad readOrder (object ["notional" .= Null,"order_type" .= String "limit","time_in_force" .= String "day"])
    bad readOrder (wrap (object (replace "legs" (arrayOf [object []]) leg)))
    bad readOrder (wrap (object (replace "symbol" (String "") leg)))
    forM_ ["id","group_id"] $ \k -> bad readOrder (wrap (object (replace k (String "bad") leg)))
    forM_ ["id","group_id","asset_id","submitted_at","updated_at","filled_at"] $ \k ->
      bad readOrder (object (replace k (String "bad") full))
    forM_ ["asset_id","symbol","side","asset_class","type"] $ \k ->
      bad readOrder (object (replace k (String "") full))
    forM_ ["",T.replicate 128 "🌱"] $ \t ->
      success readOrder (object (replace "client_order_id" (String t) full)) x{clientOrderId=Just t}
    bad readOrder (object (replace "client_order_id" (String (T.replicate 129 "🌱")) full))
    let nullableLeg = replace "notional" Null (replace "qty" Null (replace "legs" Null leg))
        newLeg = replace "group_role" (String "later") (replace "side" (String "future") leg)
    success readOrder (wrap (object nullableLeg))
      x{legs=Present [child{legNotional=Nothing,legQty=Nothing,legLegs=ExplicitNull}]}
    success readOrder (wrap (object newLeg))
      x{legs=Present [child{legGroupRole=Just (Unknown "later"),legSide=Unknown "future"}]}
    success readOrder (object (replace "order_class" (String "mleg") must))
      sparse{orderClass=Just (Known "mleg")}
    success readOrder (object (replace "type" (String "future") (("order_type",String "stop"):full)))
      x{orderType=Unknown "future"}
    let blankLeg = object (replace "type" (String "") leg)
        multi = replace "order_class" (String "mleg") (replace "legs" (arrayOf [blankLeg]) full)
        placeholders = foldr (\k -> replace k (String "")) multi ["asset_class","asset_id","symbol","side"]
    bad readOrder (wrap blankLeg)
    bad readOrder (object (replace "asset_id" (String "broken") multi))
    success readOrder (object placeholders) x{orderClass=Just (Known "mleg"),orderSymbol=Just Placeholder
      ,orderAssetClass=Just Placeholder,orderAssetId=Just Placeholder,orderSide=Just Placeholder
      ,legs=Present [child{legType=Unknown ""}]}

statuses :: TradingRead a -> IO ()
statuses r = do
  let secret = "SYNTHETIC-CANARY"
      headers = [("X-RateLimit-Limit"," 11\t"),("x-ratelimit-remaining","0"),("X-RATELIMIT-RESET","42")]
      hints = Rates (Just 11) (Just 0) (Just 42)
  forM_ [(103,UnexpectedStatus),(204,UnexpectedSuccess),(207,UnexpectedSuccess),(302,Redirect)
        ,(400,ClientFailure),(401,Authentication),(403,Forbidden),(404,NotFound),(422,ClientFailure)
        ,(429,Throttled),(500,ServerFailure),(599,ServerFailure),(600,UnexpectedStatus)] $ \(n,reason) ->
    forM_ [secret,"[]","{\"message\":\"SYNTHETIC-CANARY\"}"] $ \body ->
      case decodeResponse r n (("private",secret):headers) body of
        result@(Failure k why h) -> do
          assert "status" (k == n && why == reason && h == if n == 429 then hints else emptyRates)
          assert "redaction" (show result == "Failure " ++ show n ++ " " ++ show reason)
        _ -> fail "error body accepted"
  forM_ ["","null","1","true","{}","[{}]","[] trailing",secret] $ \body ->
    assert "malformed body" (show (decodeResponse r 200 headers body) == "Failure 200 MalformedSuccess")

rateCases :: IO ()
rateCases = do
  let check h expected = do
        assert "200 hints" (decodeResponse positions 200 h "[]" == Success expected [])
        assert "429 hints" (decodeResponse positions 429 h "[]" == Failure 429 Throttled expected)
      cap = "x-ratelimit-limit"
      left = "X-Ratelimit-Remaining"
      reset = "X-Ratelimit-Reset"
  check [] emptyRates
  check [(cap,"18446744073709551615")] (Rates (Just maxBound) Nothing Nothing)
  assert "do not decode a non-200 body" $
    show (decodeResponse positions 429 [] (error "error body forced")) == "Failure 429 Throttled"
  check [(cap,"0"),(left,"0"),(reset,"0")] (Rates (Just 0) (Just 0) (Just 0))
  check [(cap,"3"),(left,"4"),(reset,"13")] (Rates (Just 3) Nothing (Just 13))
  check [(cap,"3"),("X-RateLimit-Limit","4"),(left,"2")] (Rates Nothing (Just 2) Nothing)
  check [(cap,"03"),(cap,"3"),(reset,"1"),(reset,"2")] (Rates (Just 3) Nothing Nothing)
  forM_ ["", "-1","+2","2.0","18446744073709551616","1,2","1\n","3a"," "] $ \badValue ->
    check [(cap,badValue),(left,"1"),(left,badValue),(reset,badValue)] emptyRates

main :: IO ()
main = do
  tradeUpdateTests
  submissionTests
  changeTests
  requests
  accountCases
  clockCases
  marketClockCases
  assetCases
  positionCases
  orderCases
  putStrLn "PASS all projections, field mutations, decimals, timestamps and nesting"
  statuses account
  statuses clock
  statuses positions
  build (assets noAssetFilters) >>= statuses
  build (asset "Q") >>= statuses
  build (position "Q") >>= statuses
  build (orders noOrderFilters) >>= statuses
  build (order uid Nothing) >>= statuses
  build (orderByClientId "local") >>= statuses
  rateCases
  putStrLn "PASS final status, rate metadata and redaction on all routes"
