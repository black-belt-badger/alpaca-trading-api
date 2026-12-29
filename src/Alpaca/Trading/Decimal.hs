-- | Lossless decimal strings. Equality compares spelling, including scale.
module Alpaca.Trading.Decimal (Decimal, decimal, decimalText) where

import Data.Char (isDigit)
import Data.Text (Text)
import qualified Data.Text as T

-- | A validated decimal, with no floating-point interpretation.
newtype Decimal = Decimal Text deriving Eq

-- | Accept 1–64 characters, optional leading minus and ASCII digits
-- with an optional point between digits. No exponent or rounding.
decimal :: Text -> Maybe Decimal
decimal raw
  | T.compareLength raw 64 == GT = Nothing
  | otherwise = case T.splitOn "." (maybe raw id (T.stripPrefix "-" raw)) of
      [i] | digits i -> Just (Decimal raw)
      [i, f] | digits i && digits f -> Just (Decimal raw)
      _ -> Nothing
  where digits t = not (T.null t) && T.all isDigit t

-- | Recover the exact signed text, including trailing zeros.
decimalText :: Decimal -> Text
decimalText (Decimal t) = t
