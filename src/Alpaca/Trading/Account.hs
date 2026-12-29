-- | Account snapshot, without entitlement or collateral inference.
module Alpaca.Trading.Account (account, Account(..)) where

import Data.Aeson (withObject, parseJSON)
import Data.Text (Text)
import Alpaca.Trading.Decimal
import Alpaca.Trading.Internal (TradingRead(Get))
import Alpaca.Trading.Wire
import Alpaca.Trading.Read (Token, Presence)

-- | Account projection. Optional fields reject null except account number.
data Account = Account -- ^ Snapshot with separate equity and legacy value.
  { accountId :: Text -- ^ UUID in original spelling.
  , accountStatus :: Token -- ^ AccountStatus, including PAPER_ONLY and ACTIVE.
  , accountNumber :: Presence Text -- ^ Nullable account number.
  , currency :: Maybe Text -- ^ Reported currency code.
  , cash :: Maybe Decimal -- ^ Cash balance.
  , buyingPower :: Maybe Decimal -- ^ Reported buying power.
  , portfolioValue :: Maybe Decimal -- ^ Deprecated snapshot field. Prefer equity.
  , equity :: Maybe Decimal -- ^ Current equity.
  , tradingBlocked :: Maybe Bool -- ^ Explicit trading restriction, if supplied.
  , accountBlocked :: Maybe Bool -- ^ Explicit account restriction, if supplied.
  } deriving Eq

-- | GET @\/v2\/account@. Status does not establish a paper environment.
account :: TradingRead Account
account = Get "/v2/account" [] $ withObject "Account" $ \o ->
  Account <$> required o "id" uuid
          <*> required o "status" (token statuses)
          <*> presence o "account_number" parseJSON
          <*> optional o "currency" parseJSON
          <*> optional o "cash" amount
          <*> optional o "buying_power" amount
          <*> optional o "portfolio_value" amount
          <*> optional o "equity" amount
          <*> optional o "trading_blocked" parseJSON
          <*> optional o "account_blocked" parseJSON
  where
    statuses =
      [ "INACTIVE", "PAPER_ONLY", "ONBOARDING", "SUBMISSION_FAILED", "SUBMITTED"
      , "ACCOUNT_UPDATED", "APPROVAL_PENDING", "ACTIVE", "REJECTED", "ACCOUNT_CLOSED"
      , "APPROVED", "ACCOUNT_CLOSED_PENDING", "ACTION_REQUIRED", "LIMITED" ]
