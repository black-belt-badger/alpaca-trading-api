{-# LANGUAGE RoleAnnotations #-}
-- | Only package modules can pair a wire target with a decoder.
module Alpaca.Trading.Internal (TradingRead(..)) where

import Data.Aeson (Value)
import Data.Aeson.Types (Parser)
import Data.Text (Text)

-- | A bodyless GET coupled to its result decoder. Only the public
-- builders create these values. Inspect parts through ordinary functions.
type role TradingRead nominal
data TradingRead a
  = Get { readPath :: Text, readQuery :: [(Text, Text)], readValue :: Value -> Parser a }
  | UniqueGet { readPath :: Text, readQuery :: [(Text, Text)], readValue :: Value -> Parser a }
