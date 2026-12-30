||| SQLite for programs compiled with rc2. Open a database, run SQL with
||| parameters, read the rows as tuples or records of your own:
|||
|||     main = do
|||       r <- withDatabase "app.db" $ \db => do
|||         Right () <- execute db "INSERT INTO users(name, age) VALUES (?, ?)" ["Alice", 30]
|||           | Left e => pure (Left e)
|||         query {a = (String, Int)} db "SELECT name, age FROM users WHERE age > ?" [20]
|||       either printLn (traverse_ printLn) r
|||
||| Every call that can fail gives `Either SQLiteError`. A `Database` and a
||| `Statement` are released when nothing refers to them any more. Design,
||| threads and tasks: libs/sqlite/doc/sqlite.md.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Database.SQLite

import public Database.SQLite.Convert
import public Database.SQLite.Handle
import Database.SQLite.Raw
import public Database.SQLite.Types

%default total

-------------------------------------------------------------------------------
-- Opening and closing

||| What may be done with the file.
public export
data OpenMode : Type where
  ||| Read only; the file has to be there.
  ReadOnly : OpenMode
  ||| Read and write; the file has to be there.
  ReadWrite : OpenMode
  ||| Read and write; the file is made if it is not there.
  ReadWriteCreate : OpenMode

public export
record OpenOptions where
  constructor MkOpenOptions
  mode : OpenMode
  ||| How long a call waits for a lock that another connection holds before it
  ||| gives up with `SQLITE_BUSY`, in milliseconds.
  busyTimeoutMs : Nat

||| `ReadWriteCreate`, five seconds.
public export
defaultOpenOptions : OpenOptions
defaultOpenOptions = MkOpenOptions ReadWriteCreate 5000

-- SQLITE_OPEN_NOMUTEX: the lock of `Database.SQLite.Raw` does its work.
openFlags : OpenMode -> Int32
openFlags ReadOnly = 0x8001
openFlags ReadWrite = 0x8002
openFlags ReadWriteCreate = 0x8006

||| Open a database file. ":memory:" is a new database in memory, "" one in a
||| temporary file; both are gone when they are closed.
export
openDatabaseWith : HasIO io => OpenOptions -> (path : String) -> io (Either SQLiteError Database)
openDatabaseWith o path =
  liftIO (openRaw path (openFlags o.mode) (cast (min o.busyTimeoutMs 2147483647)))

||| `openDatabaseWith` the default options.
export
openDatabase : HasIO io => (path : String) -> io (Either SQLiteError Database)
openDatabase = openDatabaseWith defaultOpenOptions

||| Close the database now, instead of when the last reference to it goes. A
||| transaction that is open is rolled back. Whatever is done with it, or with a
||| statement of it, afterwards is a `UsageError`. The file stays open for as long
||| as there is a `Statement` of it left.
export
closeDatabase : HasIO io => Database -> io ()
closeDatabase db = liftIO (closeRaw db)

||| Open the database, run the action and close it.
export
withDatabase : (path : String) -> (Database -> IO (Either SQLiteError a)) -> IO (Either SQLiteError a)
withDatabase path act = do
  Right db <- openDatabase path
    | Left e => pure (Left e)
  r <- act db
  closeDatabase db
  pure r

||| The version of the libsqlite3 that the program runs with ("3.45.1").
export
sqliteVersion : HasIO io => io String
sqliteVersion = liftIO versionRaw

-------------------------------------------------------------------------------
-- Prepared statements

||| Compile a statement that is to run many times. The SQL has to be exactly one
||| statement.
export
prepare : HasIO io => Database -> (sql : String) -> io (Either SQLiteError Statement)
prepare db sql = liftIO (prepareRaw True db sql)

-- Bind the parameters, run the steps and leave the statement ready for the next run,
-- whatever happened.
running : Statement -> Params -> (Ptr Connection -> GCPtr RawStatement -> IO (Either SQLiteError a))
       -> IO (Either SQLiteError a)
running (MkStatement db st) ps act = locked db $ \conn => do
  False <- busy st
    | True => pure (Left (UsageError "the statement is used while its rows are being read"))
  r <- do Right () <- bindParams conn st ps
            | Left e => pure (Left e)
          act conn st
  reset st
  pure r

||| Run a prepared statement; the rows it gives, if any, are dropped.
export covering
executePrepared : HasIO io => Statement -> Params -> io (Either SQLiteError ())
executePrepared stmt ps = liftIO (running stmt ps go)
  where
    covering
    go : Ptr Connection -> GCPtr RawStatement -> IO (Either SQLiteError ())
    go conn st = do
      Right Row <- step conn st
        | Right Done => pure (Right ())
        | Left e => pure (Left e)
      go conn st

||| Run a prepared statement and go over its rows, one at a time. The database is
||| locked for other threads until the last row.
export covering
foldPrepared : FromRow a => Statement -> Params -> (acc -> a -> IO acc) -> acc -> IO (Either SQLiteError acc)
foldPrepared stmt ps f z = running stmt ps $ \conn, st => do
    count <- columnCount st
    go conn st count z
  where
    covering
    go : Ptr Connection -> GCPtr RawStatement -> Int32 -> acc -> IO (Either SQLiteError acc)
    go conn st count acc = do
      Right Row <- step conn st
        | Right Done => pure (Right acc)
        | Left e => pure (Left e)
      Right row <- parseRow st count
        | Left e => pure (Left e)
      next <- f acc row
      go conn st count next

||| Run a prepared statement and give all its rows.
export covering
queryPrepared : HasIO io => FromRow a => Statement -> Params -> io (Either SQLiteError (List a))
queryPrepared stmt ps =
  liftIO (map (map reverse) (foldPrepared stmt ps (\acc, row => pure (row :: acc)) []))

-------------------------------------------------------------------------------
-- SQL

prepared : Database -> String -> (Statement -> IO (Either SQLiteError a)) -> IO (Either SQLiteError a)
prepared db sql act = locked db $ \_ => do
  Right stmt <- prepareRaw False db sql
    | Left e => pure (Left e)
  act stmt

||| Run one statement; the rows it gives, if any, are dropped.
export covering
execute : HasIO io => Database -> (sql : String) -> Params -> io (Either SQLiteError ())
execute db sql ps = liftIO (prepared db sql (\st => executePrepared st ps))

||| Run one statement and give all its rows.
export covering
query : HasIO io => FromRow a => Database -> (sql : String) -> Params -> io (Either SQLiteError (List a))
query db sql ps = liftIO (prepared db sql (\st => queryPrepared st ps))

||| Run one statement and give its first row, if it has any.
export covering
queryFirst : HasIO io => FromRow a => Database -> (sql : String) -> Params -> io (Either SQLiteError (Maybe a))
queryFirst db sql ps = liftIO $ prepared db sql $ \stmt => running stmt ps $ \conn, st => do
  Right Row <- step conn st
    | Right Done => pure (Right Nothing)
    | Left e => pure (Left e)
  count <- columnCount st
  map Just <$> parseRow st count

||| Run one statement and go over its rows, one at a time, without keeping them.
||| The database is locked for other threads until the last row.
export covering
foldRows : FromRow a => Database -> (sql : String) -> Params -> (acc -> a -> IO acc) -> acc -> IO (Either SQLiteError acc)
foldRows db sql ps f z = prepared db sql (\st => foldPrepared st ps f z)

||| Run one statement once for each of the lists of parameters, up to the first
||| error. It is not a transaction of its own.
export covering
executeMany : HasIO io => Database -> (sql : String) -> List Params -> io (Either SQLiteError ())
executeMany db sql pss = liftIO (prepared db sql (\st => go st pss))
  where
    covering
    go : Statement -> List Params -> IO (Either SQLiteError ())
    go _ [] = pure (Right ())
    go st (ps :: rest) = do
      Right () <- executePrepared st ps
        | Left e => pure (Left e)
      go st rest

||| Run a script: any number of statements, no parameters.
export
executeScript : HasIO io => Database -> (sql : String) -> io (Either SQLiteError ())
executeScript db sql = liftIO (locked db (\conn => execRaw conn sql))

||| The rowid of the last row that this connection inserted.
export
lastInsertRowId : HasIO io => Database -> io (Either SQLiteError Int64)
lastInsertRowId db = liftIO (locked db (map Right . lastInsertRowIdRaw))

||| How many rows the last INSERT, UPDATE or DELETE of this connection changed.
export
changes : HasIO io => Database -> io (Either SQLiteError Nat)
changes db = liftIO (locked db (map (Right . cast) . changesRaw))

-------------------------------------------------------------------------------
-- Transactions

||| When the transaction takes its lock on the file: at the first statement that
||| needs one, at once for writing, or at once and against readers too.
public export
data TransactionMode = Deferred | Immediate | Exclusive

begin : TransactionMode -> String
begin Deferred = "BEGIN DEFERRED"
begin Immediate = "BEGIN IMMEDIATE"
begin Exclusive = "BEGIN EXCLUSIVE"

||| `transaction` for an action with errors of its own.
export
transactionWith : (SQLiteError -> e) -> TransactionMode -> Database -> IO (Either e a) -> IO (Either e a)
transactionWith wrap mode db act = withLock db $ do
    Right outermost <- locked db (map Right . autocommit)
      | Left e => pure (Left (wrap e))
    if outermost then run (begin mode) "COMMIT" "ROLLBACK"
       else run "SAVEPOINT idris2rc2" "RELEASE idris2rc2" "ROLLBACK TO idris2rc2; RELEASE idris2rc2"
  where
    run : (enter, commit, rollback : String) -> IO (Either e a)
    run enter commit rollback = do
      Right () <- executeScript db enter
        | Left e => pure (Left (wrap e))
      Right x <- act
        | Left e => do
            -- fails if SQLite has rolled it back itself (a full disk, say)
            _ <- executeScript db rollback
            pure (Left e)
      Right () <- executeScript db commit
        | Left e => do
            _ <- executeScript db rollback
            pure (Left (wrap e))
      pure (Right x)

||| Run the action in a transaction: committed if it gives `Right`, rolled back if
||| it gives `Left`. Within another `transaction` it is a savepoint, so that only
||| its own changes are rolled back. The database is locked for other threads
||| meanwhile.
export
transaction : Database -> IO (Either SQLiteError a) -> IO (Either SQLiteError a)
transaction = transactionWith id Deferred
