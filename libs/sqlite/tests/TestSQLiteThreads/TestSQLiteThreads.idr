module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Database.SQLite with several threads: one database shared by all of them, one
-- database for each on the same file, a statement that is shared, and a database
-- closed while the others use it.

import Data.IORef
import Data.List
import System.Concurrency.RC2
import System.File

import Database.SQLite

%default covering

threads, rounds : Nat
threads = 8
rounds = 100

together : (Nat -> IO a) -> IO (List a)
together act = traverse (\i => forkJoin (act i)) [1 .. threads] >>= traverse join

-- Read the counter and write it back one larger: loses updates unless the two are
-- one transaction.
increment : TransactionMode -> Database -> IO (Either SQLiteError ())
increment mode db = transactionWith id mode db $ do
  Right (Just n) <- queryFirst {a = Int} db "SELECT n FROM counter" []
    | Right Nothing => pure (Left (UsageError "no counter"))
    | Left e => pure (Left e)
  execute db "UPDATE counter SET n = ?" [n + 1]

repeated : Nat -> IO (Either SQLiteError ()) -> IO (Either SQLiteError ())
repeated Z _ = pure (Right ())
repeated (S k) act = do
  Right () <- act
    | Left e => pure (Left e)
  repeated k act

setup : Database -> IO (Either SQLiteError ())
setup db = executeScript db "CREATE TABLE counter(n INTEGER NOT NULL); INSERT INTO counter VALUES (0)"

shared : IO ()
shared = do
  r <- withDatabase ":memory:" $ \db => do
    Right () <- setup db
      | Left e => pure (Left e)
    rs <- together (\_ => repeated rounds (increment Deferred db))
    printLn (nub (map (either show (const "ok")) rs))
    queryFirst {a = Nat} db "SELECT n FROM counter" []
  putStrLn ("one database: " ++ either show show r)

path : String
path = "TestSQLiteThreads.scratch.db"

cleanup : IO ()
cleanup = traverse_ (\s => removeFile (path ++ s)) ["", "-wal", "-shm"]

separate : IO ()
separate = do
  cleanup
  r <- withDatabase path $ \db => do
    Right () <- executeScript db "PRAGMA journal_mode = WAL; PRAGMA synchronous = OFF"
      | Left e => pure (Left e)
    Right () <- setup db
      | Left e => pure (Left e)
    -- a long wait: valgrind runs one thread at a time
    rs <- together $ \_ => do
      Right own <- openDatabaseWith ({ busyTimeoutMs := 60000 } defaultOpenOptions) path
        | Left e => pure (Left e)
      repeated rounds (increment Immediate own)
    printLn (nub (map (either show (const "ok")) rs))
    queryFirst {a = Nat} db "SELECT n FROM counter" []
  putStrLn ("a database each: " ++ either show show r)
  cleanup

-- Every run of a shared statement gets the rows for its own parameter.
statement : IO ()
statement = do
  r <- withDatabase ":memory:" $ \db => do
    Right st <- prepare db "SELECT ?1 * i FROM (SELECT 1 AS i UNION ALL SELECT 2 UNION ALL SELECT 3)"
      | Left e => pure (Left e)
    rs <- together $ \i => do
      ok <- newIORef True
      let once = do Right rows <- queryPrepared {a = Nat} st [i]
                      | Left e => pure (Left e)
                    unless (rows == [i, 2 * i, 3 * i]) (writeIORef ok False)
                    pure (Right ())
      Right () <- repeated rounds once
        | Left e => pure (show e)
      show <$> readIORef ok
    pure (Right (nub rs))
  putStrLn ("one statement: " ++ either show show r)

-- Each thread stops at the error, or is done before; nothing worse happens.
closing : IO ()
closing = do
  Right db <- openDatabase ":memory:"
    | Left e => printLn e
  Right () <- setup db
    | Left e => printLn e
  Right st <- prepare db "SELECT n FROM counter"
    | Left e => printLn e
  rs <- together $ \i =>
    if i == 4 then closeDatabase db *> pure (Right ())
       else repeated rounds (do
              Right () <- increment Deferred db
                | Left e => pure (Left e)
              map (map (const ())) (queryPrepared {a = Int} st []))
  putStrLn ("closed meanwhile: " ++ show (nub (concatMap unexpected rs)))
  where
    unexpected : Either SQLiteError () -> List SQLiteError
    unexpected (Left e) = if e == UsageError "the database is closed" then [] else [e]
    unexpected (Right ()) = []

main : IO ()
main = do
  shared
  separate
  statement
  closing
