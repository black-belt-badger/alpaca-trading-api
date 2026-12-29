{-# LANGUAGE RoleAnnotations #-}
-- | Only package modules can pair a wire target with a decoder.
module Alpaca.Trading.Internal (TradingRead(..)) where

import Data.Aeson (Value)
import Data.Aeson.Types (Parser)
import Data.Text (Text)

-- | A bodyless GET coupled to its result decoder. Only the nine public
-- builders create these values. Inspect parts through ordinary functions.
type role TradingRead nominal
data TradingRead a = Get Text [(Text, Text)] (Value -> Parser a)
