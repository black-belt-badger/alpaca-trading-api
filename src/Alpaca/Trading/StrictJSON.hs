-- | Shared bounds and duplicate-key checking before object projection.
module Alpaca.Trading.StrictJSON (DecodeError(..), messageBytes, decodeBounded, decodeUnique) where

import Data.Aeson (Value)
import Data.Aeson.Decoding (toEitherValue)
import Data.Aeson.Decoding.Text (textToTokens)
import Data.Aeson.Decoding.Tokens
import qualified Data.ByteString as B
import qualified Data.Set as Set
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8')

data DecodeError = MessageTooLarge | InvalidUtf8 | JsonTooDeep | DuplicateKey | MalformedJson

-- | The inclusive size limit for an assembled message.
messageBytes :: Int
messageBytes = 64 * 1024

-- The envelope counts as depth one.
decodeBounded :: B.ByteString -> Either DecodeError Value
decodeBounded bytes
  | B.length bytes > messageBytes = Left MessageTooLarge
  | otherwise = decodeChecked (Just 16) bytes

-- REST checks unique keys throughout the document, including unknown fields.
-- Its caller supplies the body limit. The stream-specific budget is separate.
decodeUnique :: B.ByteString -> Either DecodeError Value
decodeUnique = decodeChecked Nothing

decodeChecked :: Maybe Int -> B.ByteString -> Either DecodeError Value
decodeChecked budget bytes = do
  input <- either (const (Left InvalidUtf8)) Right (decodeUtf8' bytes)
  let tokens = textToTokens input
  checkTokens budget tokens >>= requireEnd
  fst <$> either (const (Left MalformedJson)) Right (toEitherValue tokens)
  where
    requireEnd end
      | T.all (`elem` (" \t\r\n" :: String)) end = Right ()
      | otherwise = Left MalformedJson

checkTokens :: Maybe Int -> Tokens k e -> Either DecodeError k
checkTokens remaining tokens = case tokens of
  TkLit _ next -> Right next
  TkText _ next -> Right next
  TkNumber _ next -> Right next
  TkErr _ -> Left MalformedJson
  TkArrayOpen xs -> enter >> items xs
  TkRecordOpen xs -> enter >> pairs Set.empty xs
  where
    enter = if remaining == Just 0 then Left JsonTooDeep else Right ()
    childBudget = subtract 1 <$> remaining
    items (TkArrayEnd next) = Right next
    items (TkItem item) = checkTokens childBudget item >>= items
    items (TkArrayErr _) = Left MalformedJson
    pairs _ (TkRecordEnd next) = Right next
    pairs keys (TkPair key value)
      | Set.member key keys = Left DuplicateKey
      | otherwise = checkTokens childBudget value >>= pairs (Set.insert key keys)
    pairs _ (TkRecordErr _) = Left MalformedJson
