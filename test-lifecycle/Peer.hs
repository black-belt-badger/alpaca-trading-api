-- A script consumes one expectation per call. It has no transport callback
-- and cannot take an origin, socket, account or credential.
module Peer
  ( Peer, Script(..), Reply(..), Call(..), peer, dispatch, calls, remaining ) where

import Control.Concurrent.MVar
import Control.Exception (throwIO)
import Data.Aeson (Value(..))
import qualified Data.Aeson.KeyMap as KM
import Data.ByteString (ByteString)
import Data.List (nub)
import Data.Text (Text)

data Call = Call Text Text (Maybe Value) deriving (Eq, Show)

-- A complete reply, an incomplete reply, or one lost after dispatch.
data Reply
  = Complete Int ByteString
  | CompleteWithHeaders Int [(ByteString, ByteString)] ByteString
  | Incomplete
  | IncompleteStatus Int
  | Lost
  deriving Show

-- Completion offset in virtual milliseconds.
data Script = Expect Call Integer Reply

data Peer = Peer (MVar ([Script], [Call]))

peer :: [Script] -> IO Peer
peer steps = Peer <$> newMVar (steps, [])

calls :: Peer -> IO [Call]
calls (Peer cell) = reverse . snd <$> readMVar cell

remaining :: Peer -> IO Int
remaining (Peer cell) = length . fst <$> readMVar cell

dispatch :: Peer -> Call -> IO (Integer, Reply)
dispatch (Peer cell) actual = do
  next <- modifyMVar cell $ \(steps, history) ->
    pure $ case steps of
      [] -> (([], actual : history), Nothing)
      step : rest -> ((rest, actual : history), Just step)
  case next of
    Just (Expect expected delay reply) | expected == actual -> pure (delay, reply)
    Just (Expect expected _ _) -> throwIO (userError ("script mismatch " ++ differences expected actual))
    Nothing -> throwIO (userError ("unexpected peer call " ++ show actual))

differences :: Call -> Call -> String
differences (Call verb path (Just (Object expected))) (Call actual target (Just (Object body)))
  | verb == actual && path == target =
      show [key | key <- nub (KM.keys expected ++ KM.keys body), KM.lookup key expected /= KM.lookup key body]
differences expected actual = show (expected, actual)
