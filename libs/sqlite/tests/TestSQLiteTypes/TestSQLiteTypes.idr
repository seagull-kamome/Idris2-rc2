module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- What the types refuse (libs/sqlite/doc/sqlite.md, "What the types guarantee"). The
-- checks are the `failing` blocks: the build stops if what is in one is accepted.
-- The program only shows that the same calls work in their place.

import Data.So

import Database.SQLite
import Database.SQLite.Handle.Raw

%default covering

give : a -> IO (Either SQLiteError a)
give x = pure (Right x)

-- A session, a running statement or a row can't be the result of the action that it
-- was made for.
failing "Mismatch between: s"
  sessionOut : Database -> IO (Either SQLiteError (Session s))
  sessionOut db = locked db give

failing "Mismatch between: s"
  runningOut : Statement -> IO (Either SQLiteError (Running s))
  runningOut st = running st give

failing "Mismatch between: r"
  rowOut : Running s -> IO (Either SQLiteError (Maybe (CurrentRow r)))
  rowOut st = nextRow st give

-- A column has to be proved to be in the row.
failing "Can't find an implementation for So"
  anyColumn : CurrentRow r -> Int32 -> IO (Either SQLiteError SQLValue)
  anyColumn row i = columnValue row i

-- A transaction holds the lock of one thread, so its body is no `Task`, nor any
-- other `HasIO`.
failing "Mismatch between: io"
  anyIO : HasIO io => Database -> io (Either SQLiteError ()) -> io (Either SQLiteError ())
  anyIO db act = transaction db act

-- A statement stays with the database that it was prepared for.
failing "MkStatement is private"
  moved : Database -> Statement -> Statement
  moved db (MkStatement _ st) = MkStatement db st

-- The same calls in their place.
firstColumn : Database -> IO (Either SQLiteError (Maybe SQLValue))
firstColumn db = do
  Right st <- locked db (\session => prepareRaw False session "SELECT 42")
    | Left e => pure (Left e)
  running st $ \r => nextRow r $ \row => case choose (inRow row 0) of
    Left _ => columnValue row 0
    Right _ => pure (Left (UsageError "no column"))

main : IO ()
main = do
  Right db <- openDatabase ":memory:"
    | Left e => printLn e
  r <- firstColumn db
  case r of
    Right (Just (SQLInteger n)) => printLn n
    Right _ => putStrLn "something else"
    Left e => printLn e
