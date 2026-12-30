{-# LANGUAGE ScopedTypeVariables #-}
-- The fixture store uses private regular files and an exclusive OS lock.
-- An atomic replacement is the modeled durable commit. The tests model
-- process termination, without making claims about machine/power failure.
module Journal (Store, store, create, open, load, save) where

import Control.Exception (IOException, bracket, bracketOnError, try)
import Control.Monad (guard)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.Bits (xor)
import Data.Word (Word64)
import Foreign.C.Types (CInt(..))
import System.Directory (removeFile, renameFile)
import System.IO (hClose, openBinaryTempFile)
import System.FilePath ((</>))
import System.Posix.Directory (createDirectory)
import System.Posix.Files
import System.Posix.IO (OpenFileFlags(cloexec, creat, exclusive), OpenMode(..), closeFd, defaultFileFlags, openFd)
import System.Posix.Types (Fd(..), FileMode)
import System.Posix.User (getEffectiveUserID)
import Text.Read (readMaybe)

data Store = Store FilePath String

store :: FilePath -> String -> Store
store = Store

name :: Store -> FilePath
name (Store directory _) = directory </> "journal"

create :: Show a => Store -> a -> IO ()
create db@(Store directory _) value = do
  createDirectory directory 0o700
  bracket (openFd (directory </> "owner") WriteOnly defaultFileFlags
    { creat = Just 0o600, exclusive = True }) closeFd (const (pure ()))
  save db value

-- flock is held by the open file description, including across threads.
-- The kernel releases it when an interrupted process actually terminates.
foreign import ccall unsafe "flock" flock :: CInt -> CInt -> IO CInt

open :: Store -> IO a -> IO (Maybe a)
open (Store directory _) action = do
  let lock = directory </> "owner"
  trusted <- (&&) <$> private isDirectory 0o700 directory <*> private isRegularFile 0o600 lock
  if not trusted then pure Nothing else
    bracket (openFd lock ReadOnly defaultFileFlags { cloexec = True }) closeFd $ \(Fd fd) -> do
      result <- flock fd 6  -- LOCK_EX | LOCK_NB
      if result == 0 then Just <$> action else pure Nothing

private :: (FileStatus -> Bool) -> FileMode -> FilePath -> IO Bool
private kind mode path = do
  result <- try (getSymbolicLinkStatus path)
  owner <- getEffectiveUserID
  pure $ case result of
    Left (_ :: IOException) -> False
    Right status -> kind status && fileOwner status == owner
      && intersectFileModes (fileMode status) accessModes == mode

load :: Read a => Store -> IO (Maybe a)
load db@(Store _ identity) = do
  trusted <- private isRegularFile 0o600 (name db)
  raw <- if trusted then try (B.readFile (name db)) else pure (Right B.empty)
  pure $ case raw of
    Left (_ :: IOException) -> Nothing
    Right bytes -> do
      let (stamp, rest) = C.break (== '\n') bytes
          payload = B.drop 1 rest
      guard (stamp == C.pack (show (checksum payload)))
      (recorded, value) <- readMaybe (C.unpack payload)
      guard (recorded == identity)
      pure value

save :: Show a => Store -> a -> IO ()
save db@(Store directory identity) value = do
  let payload = C.pack (show (identity, value))
      bytes = C.pack (show (checksum payload)) <> "\n" <> payload
  bracketOnError (openBinaryTempFile directory "journal.next")
    (\(temporary, handle) -> hClose handle >> removeFile temporary) $
    \(temporary, handle) -> do
      B.hPut handle bytes
      hClose handle
      renameFile temporary (name db)

-- Detect accidental damage to the fixture record. Trust comes from the
-- private store and its run identity, not from this checksum.
checksum :: B.ByteString -> Word64
checksum = B.foldl' (\h byte -> h * 1099511628211 `xor` fromIntegral byte) 14695981039346656037
