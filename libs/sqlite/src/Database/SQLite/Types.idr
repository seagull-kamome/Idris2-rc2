||| The types that SQLite and Idris exchange: result codes, errors and the values
||| of a column or a parameter.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Database.SQLite.Types

import Data.Bits
import Data.Buffer

%default total

-------------------------------------------------------------------------------
-- Result codes

||| A result code of SQLite: a primary code in the low byte, and in an extended
||| code the detail above it (`SQLITE_CONSTRAINT_UNIQUE` is 19 with 8 above).
public export
record ResultCode where
  constructor MkResultCode
  code : Int32

public export
Eq ResultCode where
  MkResultCode a == MkResultCode b = a == b

export
Show ResultCode where
  show (MkResultCode c) = "SQLite:" ++ show c

||| The primary code of an extended one: what to compare with `SQLITE_BUSY` and
||| the like.
public export
primaryCode : ResultCode -> ResultCode
primaryCode (MkResultCode c) = MkResultCode (c .&. 0xff)

public export
SQLITE_ERROR, SQLITE_BUSY, SQLITE_LOCKED, SQLITE_NOMEM, SQLITE_READONLY,
  SQLITE_INTERRUPT, SQLITE_IOERR, SQLITE_CORRUPT, SQLITE_FULL, SQLITE_CANTOPEN,
  SQLITE_SCHEMA, SQLITE_TOOBIG, SQLITE_CONSTRAINT, SQLITE_MISMATCH, SQLITE_MISUSE,
  SQLITE_RANGE, SQLITE_NOTADB : ResultCode
SQLITE_ERROR      = MkResultCode 1
SQLITE_BUSY       = MkResultCode 5
SQLITE_LOCKED     = MkResultCode 6
SQLITE_NOMEM      = MkResultCode 7
SQLITE_READONLY   = MkResultCode 8
SQLITE_INTERRUPT  = MkResultCode 9
SQLITE_IOERR      = MkResultCode 10
SQLITE_CORRUPT    = MkResultCode 11
SQLITE_FULL       = MkResultCode 13
SQLITE_CANTOPEN   = MkResultCode 14
SQLITE_SCHEMA     = MkResultCode 17
SQLITE_TOOBIG     = MkResultCode 18
SQLITE_CONSTRAINT = MkResultCode 19
SQLITE_MISMATCH   = MkResultCode 20
SQLITE_MISUSE     = MkResultCode 21
SQLITE_RANGE      = MkResultCode 25
SQLITE_NOTADB     = MkResultCode 26

public export
SQLITE_CONSTRAINT_CHECK, SQLITE_CONSTRAINT_FOREIGNKEY, SQLITE_CONSTRAINT_NOTNULL,
  SQLITE_CONSTRAINT_PRIMARYKEY, SQLITE_CONSTRAINT_UNIQUE : ResultCode
SQLITE_CONSTRAINT_CHECK      = MkResultCode 275
SQLITE_CONSTRAINT_FOREIGNKEY = MkResultCode 787
SQLITE_CONSTRAINT_NOTNULL    = MkResultCode 1299
SQLITE_CONSTRAINT_PRIMARYKEY = MkResultCode 1555
SQLITE_CONSTRAINT_UNIQUE     = MkResultCode 2067

-------------------------------------------------------------------------------
-- Errors

public export
data SQLiteError : Type where
  ||| SQLite reported it: the (extended) code and its message.
  ResultError : (code : ResultCode) -> (message : String) -> SQLiteError
  ||| The parameter (1 is the first, as in SQL) has no value SQLite can hold.
  ParameterError : (index : Nat) -> (message : String) -> SQLiteError
  ||| The column (0 is the first, as in SQLite) is not what the row type asks for.
  ColumnError : (index : Nat) -> (name : String) -> (message : String) -> SQLiteError
  ||| The library was used in a way it refuses: a closed database, a wrong number
  ||| of parameters or columns, more than one statement in a query.
  UsageError : (message : String) -> SQLiteError

public export
Eq SQLiteError where
  ResultError c m == ResultError d n = c == d && m == n
  ParameterError i m == ParameterError j n = i == j && m == n
  ColumnError i a m == ColumnError j b n = i == j && a == b && m == n
  UsageError m == UsageError n = m == n
  _ == _ = False

export
Show SQLiteError where
  show (ResultError c m) = show c ++ ": " ++ m
  show (ParameterError i m) = "parameter " ++ show i ++ ": " ++ m
  show (ColumnError i n m) = "column " ++ show i ++ " (" ++ n ++ "): " ++ m
  show (UsageError m) = m

||| Whether SQLite reported this primary code (`hasCode SQLITE_BUSY err`).
public export
hasCode : ResultCode -> SQLiteError -> Bool
hasCode c (ResultError d _) = c == d || c == primaryCode d
hasCode _ _ = False

-------------------------------------------------------------------------------
-- Values

||| What a column holds or a parameter is given: the five storage classes of
||| SQLite.
public export
data SQLValue : Type where
  SQLNull : SQLValue
  SQLInteger : Int64 -> SQLValue
  ||| SQLite stores NaN as NULL.
  SQLReal : Double -> SQLValue
  SQLText : String -> SQLValue
  ||| The whole of the buffer.
  SQLBlob : Buffer -> SQLValue

||| The name SQL has for the storage class.
export
storageClass : SQLValue -> String
storageClass SQLNull = "NULL"
storageClass (SQLInteger _) = "INTEGER"
storageClass (SQLReal _) = "REAL"
storageClass (SQLText _) = "TEXT"
storageClass (SQLBlob _) = "BLOB"
