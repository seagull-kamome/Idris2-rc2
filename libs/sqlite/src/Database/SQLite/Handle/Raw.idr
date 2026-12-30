||| The calls of libsqlite3. The rest of the package reaches SQLite only through
||| this module, and only while it holds the lock of the database: every call wants a
||| `Session`, a `Running` statement or a `CurrentRow`, which exist only within
||| `locked`, `running` and `nextRow`. Programs use `Database.SQLite`. The lock, the
||| order in which the handles are released and what the types guarantee:
||| libs/sqlite/doc/sqlite.md, "Handles" and "What the types guarantee".
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Database.SQLite.Handle.Raw

import Data.Buffer
import Data.So
import Data.String.RC2
import Decidable.Equality
import System.FFI.C.Null

import Database.SQLite.Handle
import Database.SQLite.Types

%default total

-- A `sqlite3`.
data Connection : Type where [external]

-------------------------------------------------------------------------------
-- Foreign declarations: the cell

%inline %foreign "CExpr:(calloc(4, sizeof(void *))),libsqlite3,stdlib.h"
prim__newCell : PrimIO (Ptr Cell)

%inline %foreign "CExpr:((((void **)($1))[1] = sqlite3_mutex_alloc(SQLITE_MUTEX_RECURSIVE)) != NULL),libsqlite3,sqlite3.h"
prim__newLock : GCPtr Cell -> PrimIO Int32

%foreign "CExpr:({ void **c_ = $1; sqlite3_close_v2(c_[0]); sqlite3_mutex_free(c_[1]); free(c_); }),libsqlite3,sqlite3.h;stdlib.h"
prim__freeCell : Ptr Cell -> PrimIO ()

%foreign "CExpr:(({ void **c_ = $1; sqlite3_mutex_enter(c_[1]); c_[0]; })),libsqlite3,sqlite3.h"
prim__enter : GCPtr Cell -> PrimIO (Ptr Connection)

%foreign "CExpr:(sqlite3_mutex_leave(((void **)($1))[1])),libsqlite3,sqlite3.h"
prim__leave : GCPtr Cell -> PrimIO ()

-------------------------------------------------------------------------------
-- Foreign declarations: the connection

%foreign "CExpr:(sqlite3_open_v2($1, (sqlite3 **)($2), $3, NULL)),libsqlite3,sqlite3.h"
prim__open : String -> GCPtr Cell -> Int32 -> PrimIO Int32

-- `sqlite3_close_v2` alone would leave the rollback, and the locks of the
-- transaction, to the release of the last statement.
%foreign "CExpr:({ void **c_ = $1; if (c_[0] && !sqlite3_get_autocommit(c_[0])) sqlite3_exec(c_[0], \"ROLLBACK\", NULL, NULL, NULL); sqlite3_close_v2(c_[0]); c_[0] = NULL; }),libsqlite3,sqlite3.h"
prim__close : GCPtr Cell -> PrimIO ()

%foreign "CExpr:({ sqlite3_extended_result_codes($1, 1); sqlite3_busy_timeout($1, $2); }),libsqlite3,sqlite3.h"
prim__configure : Ptr Connection -> Int32 -> PrimIO ()

%foreign "CExpr:(sqlite3_extended_errcode($1)),libsqlite3,sqlite3.h"
prim__errcode : Ptr Connection -> PrimIO Int32

-- A call that is refused (SQLITE_MISUSE) leaves the message of the last one.
%foreign "CExpr:(((sqlite3_errcode($1) ^ $2) & 0xff) == 0 ? sqlite3_errmsg($1) : sqlite3_errstr($2)),libsqlite3,sqlite3.h"
prim__errmsg : Ptr Connection -> Int32 -> PrimIO String

%foreign "CExpr:(sqlite3_exec($1, $2, NULL, NULL, NULL)),libsqlite3,sqlite3.h"
prim__exec : Ptr Connection -> String -> PrimIO Int32

%foreign "CExpr:(sqlite3_get_autocommit($1)),libsqlite3,sqlite3.h"
prim__autocommit : Ptr Connection -> PrimIO Int32

%foreign "CExpr:(sqlite3_last_insert_rowid($1)),libsqlite3,sqlite3.h"
prim__lastInsertRowId : Ptr Connection -> PrimIO Int64

%foreign "CExpr:(sqlite3_changes($1)),libsqlite3,sqlite3.h"
prim__changes : Ptr Connection -> PrimIO Int32

%foreign "CExpr:(sqlite3_libversion()),libsqlite3,sqlite3.h"
prim__libversion : PrimIO String

%foreign "CExpr:(strlen($1) != (size_t)($2)),libsqlite3,string.h"
prim__hasNul : String -> Int -> PrimIO Int32

-------------------------------------------------------------------------------
-- Foreign declarations: statements

-- Compiles the statement that starts at byte $3 of the SQL, whose length is $4.
%foreign "CExpr:(({ void **c_ = $1; char const *s_ = $2; char const *t_ = s_ + $3; c_[2] = NULL; int r_ = sqlite3_prepare_v3(c_[0], t_, (int)($4 - $3 + 1), $5, (sqlite3_stmt **)&c_[2], &t_); c_[3] = (void *)(intptr_t)(t_ - s_); r_; })),libsqlite3,sqlite3.h;stdint.h"
prim__prepare : GCPtr Cell -> String -> (from, len : Int) -> Bits32 -> PrimIO Int32

%foreign "CExpr:(((void **)($1))[2]),libsqlite3,sqlite3.h"
prim__prepared : GCPtr Cell -> PrimIO (Ptr RawStatement)

%foreign "CExpr:((int64_t)(intptr_t)((void **)($1))[3]),libsqlite3,stdint.h"
prim__preparedEnd : GCPtr Cell -> PrimIO Int

%foreign "CExpr:({ void **c_ = $1; sqlite3_mutex_enter(c_[1]); sqlite3_finalize((sqlite3_stmt *)$2); sqlite3_mutex_leave(c_[1]); }),libsqlite3,sqlite3.h"
prim__finalize : GCPtr Cell -> Ptr RawStatement -> PrimIO ()

%foreign "CExpr:(sqlite3_step((sqlite3_stmt *)$1)),libsqlite3,sqlite3.h"
prim__step : GCPtr RawStatement -> PrimIO Int32

%foreign "CExpr:(sqlite3_stmt_busy((sqlite3_stmt *)$1)),libsqlite3,sqlite3.h"
prim__busy : GCPtr RawStatement -> PrimIO Int32

%foreign "CExpr:({ sqlite3_reset((sqlite3_stmt *)$1); sqlite3_clear_bindings((sqlite3_stmt *)$1); }),libsqlite3,sqlite3.h"
prim__reset : GCPtr RawStatement -> PrimIO ()

%foreign "CExpr:(sqlite3_bind_parameter_count((sqlite3_stmt *)$1)),libsqlite3,sqlite3.h"
prim__parameterCount : GCPtr RawStatement -> PrimIO Int32

%foreign "CExpr:(({ char const *n_ = sqlite3_bind_parameter_name((sqlite3_stmt *)$1, $2); n_ ? n_ : \"\"; })),libsqlite3,sqlite3.h"
prim__parameterName : GCPtr RawStatement -> Int32 -> PrimIO String

%foreign "CExpr:(sqlite3_bind_null((sqlite3_stmt *)$1, $2)),libsqlite3,sqlite3.h"
prim__bindNull : GCPtr RawStatement -> Int32 -> PrimIO Int32

%foreign "CExpr:(sqlite3_bind_int64((sqlite3_stmt *)$1, $2, $3)),libsqlite3,sqlite3.h"
prim__bindInt64 : GCPtr RawStatement -> Int32 -> Int64 -> PrimIO Int32

%foreign "CExpr:(sqlite3_bind_double((sqlite3_stmt *)$1, $2, $3)),libsqlite3,sqlite3.h"
prim__bindDouble : GCPtr RawStatement -> Int32 -> Double -> PrimIO Int32

%foreign "CExpr:(sqlite3_bind_text64((sqlite3_stmt *)$1, $2, $3, (sqlite3_uint64)$4, SQLITE_TRANSIENT, SQLITE_UTF8)),libsqlite3,sqlite3.h"
prim__bindText : GCPtr RawStatement -> Int32 -> String -> Int -> PrimIO Int32

%foreign "CExpr:(sqlite3_bind_blob64((sqlite3_stmt *)$1, $2, $3, (sqlite3_uint64)$4, SQLITE_TRANSIENT)),libsqlite3,sqlite3.h"
prim__bindBlob : GCPtr RawStatement -> Int32 -> Buffer -> Int -> PrimIO Int32

%foreign "CExpr:(sqlite3_column_count((sqlite3_stmt *)$1)),libsqlite3,sqlite3.h"
prim__columnCount : GCPtr RawStatement -> PrimIO Int32

%foreign "CExpr:(({ char const *n_ = sqlite3_column_name((sqlite3_stmt *)$1, $2); n_ ? n_ : \"\"; })),libsqlite3,sqlite3.h"
prim__columnName : GCPtr RawStatement -> Int32 -> PrimIO String

%foreign "CExpr:(sqlite3_column_type((sqlite3_stmt *)$1, $2)),libsqlite3,sqlite3.h"
prim__columnType : GCPtr RawStatement -> Int32 -> PrimIO Int32

%foreign "CExpr:(sqlite3_column_int64((sqlite3_stmt *)$1, $2)),libsqlite3,sqlite3.h"
prim__columnInt64 : GCPtr RawStatement -> Int32 -> PrimIO Int64

%foreign "CExpr:(sqlite3_column_double((sqlite3_stmt *)$1, $2)),libsqlite3,sqlite3.h"
prim__columnDouble : GCPtr RawStatement -> Int32 -> PrimIO Double

%foreign "CExpr:((void *)sqlite3_column_text((sqlite3_stmt *)$1, $2)),libsqlite3,sqlite3.h"
prim__columnText : GCPtr RawStatement -> Int32 -> PrimIO AnyPtr

%foreign "CExpr:((void *)sqlite3_column_blob((sqlite3_stmt *)$1, $2)),libsqlite3,sqlite3.h"
prim__columnBlob : GCPtr RawStatement -> Int32 -> PrimIO AnyPtr

%foreign "CExpr:((int64_t)sqlite3_column_bytes((sqlite3_stmt *)$1, $2)),libsqlite3,sqlite3.h;stdint.h"
prim__columnBytes : GCPtr RawStatement -> Int32 -> PrimIO Int

%foreign "CExpr:(memcpy($1, $2, (size_t)$3)),libsqlite3,string.h"
prim__copyToBuffer : Buffer -> AnyPtr -> Int -> PrimIO ()

-------------------------------------------------------------------------------
-- Errors

nonNull : Ptr a -> Maybe (NonNullPtr a)
nonNull p with (decEq (isNullPtr p) False)
  _ | Yes _ = Just (MkNonNullPtr p)
  _ | No _ = Nothing

outOfMemory : SQLiteError
outOfMemory = ResultError SQLITE_NOMEM "out of memory"

-- The error behind a result code that the last call on the connection returned.
resultError : NonNullPtr Connection -> Int32 -> IO SQLiteError
resultError conn rc = ResultError (MkResultCode rc) <$> primIO (prim__errmsg conn.ptr rc)

-- `Left` unless the code is SQLITE_OK.
checked : NonNullPtr Connection -> Int32 -> IO (Either SQLiteError ())
checked _ 0 = pure (Right ())
checked conn rc = Left <$> resultError conn rc

-------------------------------------------------------------------------------
-- The lock

-- The one place that takes the lock and gives it back. The action gets the
-- connection, `Nothing` if there is none. The lock is recursive, so that an action
-- may use the database again. It is `IO` and not any `HasIO`: the thread that takes
-- the lock has to be the one that gives it back, and a `Control.Task` may go on with
-- another one.
--
-- `%inline`, here and on the functions below that take an action: without it every
-- run and every row pays for the closures.
%inline
withCell : GCPtr Cell -> (Maybe (NonNullPtr Connection) -> IO a) -> IO a
withCell cell act = do
  conn <- primIO (prim__enter cell)
  r <- act (nonNull conn)
  primIO (prim__leave cell)
  pure r

||| An open database whose lock this thread holds. `s` is a type that only the
||| action given to `locked` knows, so that the session, and what is made in it (a
||| `Running` statement, a `CurrentRow`), cannot be the action's result.
export
data Session : (0 s : Type) -> Type where
  MkSession : Database -> NonNullPtr Connection -> Session s

||| Run the action with the lock of the database held.
export
%inline
locked : Database -> ({0 s : Type} -> Session s -> IO (Either SQLiteError a)) -> IO (Either SQLiteError a)
locked db@(MkDatabase cell) act = withCell cell $ \case
  Just conn => act {s = ()} (MkSession db conn)
  Nothing => pure (Left (UsageError "the database is closed"))

||| Run an action of any result type with the lock held, whether the database is
||| open or not.
export
withLock : Database -> IO a -> IO a
withLock (MkDatabase cell) act = withCell cell (\_ => act)

-- SQLite reads SQL and file names up to the first NUL and would silently drop
-- the rest.
hasNul : String -> IO Bool
hasNul s = (/= 0) <$> primIO (prim__hasNul s (byteLength s))

-------------------------------------------------------------------------------
-- The connection

||| Open the file with these `SQLITE_OPEN_*` flags and this busy timeout in
||| milliseconds.
export
openRaw : (path : String) -> (flags, busyTimeout : Int32) -> IO (Either SQLiteError Database)
openRaw path flags timeout = do
  False <- hasNul path
    | True => pure (Left (UsageError "the path of the database has a NUL character in it"))
  raw <- primIO prim__newCell
  if isNullPtr raw then pure (Left outOfMemory) else do
    cell <- onCollect raw (\p => primIO (prim__freeCell p))
    1 <- primIO (prim__newLock cell)
      | _ => pure (Left outOfMemory)
    rc <- primIO (prim__open path cell flags)
    -- not `locked`: the connection may be there although the call failed, and holds
    -- the message
    withCell cell $ \case
      Nothing => pure (Left outOfMemory)
      Just conn =>
        if rc /= 0 then Left <$> (resultError conn =<< primIO (prim__errcode conn.ptr)) else do
          primIO (prim__configure conn.ptr timeout)
          pure (Right (MkDatabase cell))

||| Close the connection now. Statements that are still referred to keep the file
||| open until they are released, but nothing can be done with them any more.
export
closeRaw : Database -> IO ()
closeRaw (MkDatabase cell) = withCell cell (\_ => primIO (prim__close cell))

||| Run every statement of the SQL.
export
execRaw : Session s -> String -> IO (Either SQLiteError ())
execRaw (MkSession _ conn) sql = do
  False <- hasNul sql
    | True => pure (Left (UsageError "the SQL has a NUL character in it"))
  checked conn =<< primIO (prim__exec conn.ptr sql)

||| Whether no transaction is open.
export
autocommit : Session s -> IO Bool
autocommit (MkSession _ conn) = (/= 0) <$> primIO (prim__autocommit conn.ptr)

export
lastInsertRowIdRaw : Session s -> IO Int64
lastInsertRowIdRaw (MkSession _ conn) = primIO (prim__lastInsertRowId conn.ptr)

export
changesRaw : Session s -> IO Int32
changesRaw (MkSession _ conn) = primIO (prim__changes conn.ptr)

export
versionRaw : IO String
versionRaw = primIO prim__libversion

-------------------------------------------------------------------------------
-- Statements

||| Compile the one statement of the SQL. `persistent` tells SQLite that it will be
||| kept and used again.
export
prepareRaw : (persistent : Bool) -> Session s -> String -> IO (Either SQLiteError Statement)
prepareRaw persistent (MkSession db@(MkDatabase cell) conn) sql = do
    False <- hasNul sql
      | True => pure (Left (UsageError "the SQL has a NUL character in it"))
    Right (Just st) <- compile 0
      | Right Nothing => pure (Left (UsageError "the SQL has no statement"))
      | Left e => pure (Left e)
    -- a statement, blanks or a comment: only SQLite can tell
    end <- primIO (prim__preparedEnd cell)
    case choose (inSQL end) of
      Right _ => pure (Right st)
      Left _ => do
        Right Nothing <- compile end
          | _ => pure (Left (UsageError "the SQL has more than one statement"))
        pure (Right st)
  where
    len : Int
    len = byteLength sql

    -- The places a statement may be read from. The NUL at `len` counts for the
    -- empty text only.
    inSQL : Int -> Bool
    inSQL from = from == 0 || (from > 0 && from < len)

    -- `Nothing`: there was no statement
    compile : (from : Int) -> {auto 0 _ : So (inSQL from)} -> IO (Either SQLiteError (Maybe Statement))
    compile from = do
      Right () <- checked conn =<< primIO (prim__prepare cell sql from len (if persistent then 1 else 0))
        | Left e => pure (Left e)
      raw <- primIO (prim__prepared cell)
      if isNullPtr raw then pure (Right Nothing) else do
        ptr <- onCollect raw (\p => primIO (prim__finalize cell p))
        pure (Right (Just (MkStatement db ptr)))

||| A statement in use, its database locked: what `bindValue` and `nextRow` want.
export
data Running : (0 s : Type) -> Type where
  MkRunning : NonNullPtr Connection -> GCPtr RawStatement -> Running s

||| Lock the database of the statement and run the action, with no parameter bound
||| yet. The statement is ready for the next run afterwards, whatever happened.
export
%inline
running : Statement -> ({0 s : Type} -> Running s -> IO (Either SQLiteError a)) -> IO (Either SQLiteError a)
running (MkStatement db st) act = locked db $ \(MkSession _ conn) => do
  0 <- primIO (prim__busy st)
    | _ => pure (Left (UsageError "the statement is used while its rows are being read"))
  r <- act {s = ()} (MkRunning conn st)
  primIO (prim__reset st)
  pure r

export
parameterCount : Running s -> IO Int32
parameterCount (MkRunning _ st) = primIO (prim__parameterCount st)

||| The name of the parameter (1 is the first) with its `:`, `@` or `$`; "" for a
||| `?`.
export
parameterName : Running s -> Int32 -> IO String
parameterName (MkRunning _ st) i = primIO (prim__parameterName st i)

||| Bind a value to the parameter (1 is the first). SQLite takes a copy, and refuses
||| a parameter that is not there.
export
bindValue : Running s -> Int32 -> SQLValue -> IO (Either SQLiteError ())
bindValue (MkRunning conn st) i v = do
    0 <- bind v
      | rc => Left <$> resultError conn rc
    pure (Right ())
  where
    bind : SQLValue -> IO Int32
    bind SQLNull = primIO (prim__bindNull st i)
    bind (SQLInteger n) = primIO (prim__bindInt64 st i n)
    bind (SQLReal d) = primIO (prim__bindDouble st i d)
    bind (SQLText s) = primIO (prim__bindText st i s (byteLength s))
    bind (SQLBlob b) = primIO (prim__bindBlob st i b !(rawSize b))

-------------------------------------------------------------------------------
-- Rows

||| The row a statement stands on, with the number of its columns. As with `Session`,
||| `r` keeps it within the action given to `nextRow`: the next step ends the row.
export
data CurrentRow : (0 r : Type) -> Type where
  MkCurrentRow : GCPtr RawStatement -> Int32 -> CurrentRow r

||| How many columns the row has.
export
width : CurrentRow r -> Int32
width (MkCurrentRow _ n) = n

||| Whether the row has a column at this index (0 is the first).
public export
inRow : CurrentRow r -> Int32 -> Bool
inRow row i = i >= 0 && i < width row

||| Go on to the next row and run the action on it; `Nothing` if there is none.
export
%inline
nextRow : Running s -> ({0 r : Type} -> CurrentRow r -> IO (Either SQLiteError a)) -> IO (Either SQLiteError (Maybe a))
nextRow (MkRunning conn st) act = do
  rc <- primIO (prim__step st)
  case rc of
    -- counted after the step, which may have compiled the statement again for a
    -- table that has changed
    100 => do
      count <- primIO (prim__columnCount st)
      Right x <- act {r = ()} (MkCurrentRow st count)
        | Left e => pure (Left e)
      pure (Right (Just x))
    101 => pure (Right Nothing)
    _ => Left <$> resultError conn rc

export
columnName : (row : CurrentRow r) -> (i : Int32) -> {auto 0 _ : So (inRow row i)} -> IO String
columnName (MkCurrentRow st _) i = primIO (prim__columnName st i)

||| The value of a column of the row.
export
columnValue : (row : CurrentRow r) -> (i : Int32) -> {auto 0 _ : So (inRow row i)} -> IO (Either SQLiteError SQLValue)
columnValue (MkCurrentRow st _) i = do
    t <- primIO (prim__columnType st i)
    case t of
      1 => Right . SQLInteger <$> primIO (prim__columnInt64 st i)
      2 => Right . SQLReal <$> primIO (prim__columnDouble st i)
      3 => do
        p <- primIO (prim__columnText st i)
        -- after the text: asking for it may convert it and change the length
        n <- primIO (prim__columnBytes st i)
        if isNullAnyPtr p then pure (Left outOfMemory) else Right . SQLText <$> unsafeStringFromBytes p n
      4 => do
        p <- primIO (prim__columnBlob st i)
        n <- primIO (prim__columnBytes st i)
        Just b <- newBuffer n
          | Nothing => pure (Left outOfMemory)
        if n == 0 then pure (Right (SQLBlob b))
          else if isNullAnyPtr p then pure (Left outOfMemory)
          else primIO (prim__copyToBuffer b p n) *> pure (Right (SQLBlob b))
      _ => pure (Right SQLNull)
