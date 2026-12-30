module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Database.SQLite from the tasks of Control.Task: a query on a worker lets the
-- other tasks go on, a transaction is one `blocking` action, and one that is
-- given up while it runs is still committed or rolled back as a whole.

import Control.Task
import Control.Task.Scheduler
import Data.IORef
import Data.List
import System.Concurrency

import Database.SQLite

%default covering

-- Slow enough to be seen by a timer of a few milliseconds.
slowly : String
slowly = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1000000) SELECT max(i) FROM n"

ticking : IORef Nat -> Task ()
ticking ticks = do
  sleepFor 5
  onReactor (modifyIORef ticks S)
  ticking ticks

goesOn : Database -> Task ()
goesOn db = do
  ticks <- onReactor (newIORef 0)
  r <- race (blocking (queryFirst {a = Int} db slowly [])) (ticking ticks)
  n <- onReactor (readIORef ticks)
  onReactor $ putStrLn $ case r of
    Left (Right x) => show x ++ (if n >= 3 then ", the timer went on" else ", the timer stood still: " ++ show n)
    Left (Left e) => show e
    Right () => "the timer ended"

add : Database -> Nat -> IO (Either SQLiteError ())
add db i = transaction db $ do
  Right () <- execute db "INSERT INTO t VALUES (?)" [i]
    | Left e => pure (Left e)
  execute db "INSERT INTO t VALUES (-?)" [i]

manyTasks : Database -> Task ()
manyTasks db = do
  promises <- traverse (\i => fork (blocking (add db i))) [1 .. 50]
  rs <- traverse wait promises
  onReactor (printLn (nub (map (either show (const "ok")) rs)))
  sums <- blocking (queryFirst {a = (Int, Int)} db "SELECT count(*), sum(x) FROM t" [])
  onReactor (putStrLn (either show show sums))

givenUp : Database -> Task ()
givenUp db = do
  started <- onReactor (makeSemaphore 0)
  gone <- onReactor (makeSemaphore 0)
  -- the transaction can't end before it has been given up
  r <- race (blocking (semaphoreWait started)) $ blocking $ transaction db $ do
    Right () <- execute db "INSERT INTO t VALUES (1000)" []
      | Left e => pure (Left e)
    semaphorePost started
    semaphoreWait gone
    execute db "INSERT INTO t VALUES (-1000)" []
  onReactor (putStrLn (either (const "given up") (const "in time") r))
  onReactor (semaphorePost gone)
  -- waits for the lock until the transaction is over
  n <- blocking (queryFirst {a = Int} db "SELECT count(*) FROM t WHERE abs(x) = 1000" [])
  onReactor (putStrLn (either show show n))

main : IO ()
main = do
  Right db <- openDatabase ":memory:"
    | Left e => printLn e
  Right () <- executeScript db "CREATE TABLE t(x INTEGER NOT NULL)"
    | Left e => printLn e
  r <- runTaskWith 4 (goesOn db *> manyTasks db *> givenUp db)
  printLn r
