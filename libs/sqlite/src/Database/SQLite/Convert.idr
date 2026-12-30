||| Between Idris values and what SQLite holds: `ToSQL` and `Params` for the
||| parameters of a statement, `FromSQL`, `RowParser` and `FromRow` for the rows
||| of its result. A number that does not fit the type asked for is an error,
||| never cut.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Database.SQLite.Convert

import Data.Buffer
import Data.List

import Database.SQLite.Handle
import Database.SQLite.Raw
import Database.SQLite.Types

%default total

-------------------------------------------------------------------------------
-- Parameters

||| A type whose values can be given to a parameter. `Left` says why this value
||| cannot.
public export
interface ToSQL a where
  toSQL : a -> Either String SQLValue

minInt64, maxInt64 : Integer
minInt64 = -9223372036854775808
maxInt64 = 9223372036854775807

integerToSQL : Integer -> Either String SQLValue
integerToSQL n =
  if n >= minInt64 && n <= maxInt64 then Right (SQLInteger (cast n))
     else Left (show n ++ " does not fit in 64 bits")

export
ToSQL SQLValue where
  toSQL = Right

export
ToSQL String where
  toSQL = Right . SQLText

export
ToSQL Double where
  toSQL = Right . SQLReal

export
ToSQL Buffer where
  toSQL = Right . SQLBlob

||| 1 or 0.
export
ToSQL Bool where
  toSQL b = Right (SQLInteger (if b then 1 else 0))

export
ToSQL Int where
  toSQL = Right . SQLInteger . cast

export
ToSQL Int8 where
  toSQL = Right . SQLInteger . cast

export
ToSQL Int16 where
  toSQL = Right . SQLInteger . cast

export
ToSQL Int32 where
  toSQL = Right . SQLInteger . cast

export
ToSQL Int64 where
  toSQL = Right . SQLInteger

export
ToSQL Bits8 where
  toSQL = Right . SQLInteger . cast

export
ToSQL Bits16 where
  toSQL = Right . SQLInteger . cast

export
ToSQL Bits32 where
  toSQL = Right . SQLInteger . cast

export
ToSQL Bits64 where
  toSQL = integerToSQL . cast

export
ToSQL Nat where
  toSQL = integerToSQL . cast

export
ToSQL Integer where
  toSQL = integerToSQL

||| `Nothing` is NULL.
export
ToSQL a => ToSQL (Maybe a) where
  toSQL = maybe (Right SQLNull) toSQL

||| A value for the parameter of this name.
export
data NamedParam = MkNamedParam String (Either String SQLValue)

export infix 1 .=

||| `":age" .= 30`: the name as it is in the SQL, with its `:`, `@` or `$`.
export
(.=) : ToSQL a => String -> a -> NamedParam
name .= x = MkNamedParam name (toSQL x)

||| The values for all the parameters of a statement: in their order, written as a
||| list of values of any `ToSQL` types (`["Alice", 30, Just 1.5]`), or by name
||| (`named [":name" .= "Alice", ":age" .= 30]`).
export
data Params : Type where
  Positional : List (Either String SQLValue) -> Params
  Named : List NamedParam -> Params

||| Values that are only known as a list at run time.
export
values : List SQLValue -> Params
values = Positional . map Right

export
named : List NamedParam -> Params
named = Named

namespace Params
  export
  Nil : Params
  Nil = Positional []

  ||| In front of `named` parameters a value has no place of its own, and
  ||| becomes one with no name, which no statement has.
  export
  (::) : ToSQL a => a -> Params -> Params
  x :: Positional xs = Positional (toSQL x :: xs)
  x :: Named ps = Named (MkNamedParam "" (toSQL x) :: ps)

||| Give the parameters of the statement their values. Every parameter has to get
||| one: SQLite takes NULL for the others without a word.
export
bindParams : Ptr Connection -> GCPtr RawStatement -> Params -> IO (Either SQLiteError ())
bindParams conn st ps = do
    count <- parameterCount st
    case ps of
      Positional xs =>
        if cast (length xs) /= count then pure (Left (wrongCount count (length xs))) else go 1 xs
      Named xs => do
        names <- traverse (parameterName st) (if count == 0 then [] else [1 .. count])
        case find (\(MkNamedParam n _) => n == "" || not (elem n names)) xs of
          Just (MkNamedParam n _) => pure (Left (UsageError ("the statement has no parameter named " ++ show n)))
          Nothing => byName xs 1 names
  where
    wrongCount : Int32 -> Nat -> SQLiteError
    wrongCount want got = UsageError
      ("parameters in the statement: " ++ show want ++ ", values given: " ++ show got)

    bind1 : Nat -> Either String SQLValue -> IO (Either SQLiteError ())
    bind1 i (Left why) = pure (Left (ParameterError i why))
    bind1 i (Right v) = bindValue conn st (cast i) v

    go : Nat -> List (Either String SQLValue) -> IO (Either SQLiteError ())
    go _ [] = pure (Right ())
    go i (x :: xs) = do
      Right () <- bind1 i x
        | Left e => pure (Left e)
      go (S i) xs

    byName : List NamedParam -> Nat -> List String -> IO (Either SQLiteError ())
    byName _ _ [] = pure (Right ())
    byName xs i (n :: ns) = do
      let Just (MkNamedParam _ x) = find (\(MkNamedParam m _) => m == n) xs
        | Nothing => pure (Left (UsageError ("no value was given for the parameter " ++ (if n == "" then "?" ++ show i else n))))
      Right () <- bind1 i x
        | Left e => pure (Left e)
      byName xs (S i) ns

-------------------------------------------------------------------------------
-- Columns

||| A type that a column can be read as. `Left` says what was expected.
public export
interface FromSQL a where
  fromSQL : SQLValue -> Either String a

expected : String -> SQLValue -> Either String a
expected what v = Left ("expected " ++ what ++ ", found " ++ storageClass v)

export
FromSQL SQLValue where
  fromSQL = Right

export
FromSQL String where
  fromSQL (SQLText s) = Right s
  fromSQL v = expected "TEXT" v

||| An INTEGER is read too: `SELECT 1` gives one where a REAL column does not.
export
FromSQL Double where
  fromSQL (SQLReal d) = Right d
  fromSQL (SQLInteger n) = Right (cast n)
  fromSQL v = expected "REAL" v

export
FromSQL Buffer where
  fromSQL (SQLBlob b) = Right b
  fromSQL v = expected "BLOB" v

||| 0 is `False`, 1 is `True`.
export
FromSQL Bool where
  fromSQL (SQLInteger 0) = Right False
  fromSQL (SQLInteger 1) = Right True
  fromSQL (SQLInteger n) = Left ("expected 0 or 1, found " ++ show n)
  fromSQL v = expected "INTEGER" v

export
FromSQL Int64 where
  fromSQL (SQLInteger n) = Right n
  fromSQL v = expected "INTEGER" v

-- For a type whose range [lo, hi] is within that of `Int64`.
ranged : Cast Int64 a => (name : String) -> (lo, hi : Int64) -> SQLValue -> Either String a
ranged name lo hi (SQLInteger n) =
  if n >= lo && n <= hi then Right (cast n) else Left (show n ++ " does not fit in " ++ name)
ranged _ _ _ v = expected "INTEGER" v

export
FromSQL Int where
  fromSQL = map cast . fromSQL {a = Int64}

export
FromSQL Integer where
  fromSQL = map cast . fromSQL {a = Int64}

export
FromSQL Int8 where
  fromSQL = ranged "Int8" (-128) 127

export
FromSQL Int16 where
  fromSQL = ranged "Int16" (-32768) 32767

export
FromSQL Int32 where
  fromSQL = ranged "Int32" (-2147483648) 2147483647

export
FromSQL Bits8 where
  fromSQL = ranged "Bits8" 0 255

export
FromSQL Bits16 where
  fromSQL = ranged "Bits16" 0 65535

export
FromSQL Bits32 where
  fromSQL = ranged "Bits32" 0 4294967295

export
FromSQL Bits64 where
  fromSQL = ranged "Bits64" 0 9223372036854775807

export
FromSQL Nat where
  fromSQL = ranged "Nat" 0 9223372036854775807

||| NULL is `Nothing`.
export
FromSQL a => FromSQL (Maybe a) where
  fromSQL SQLNull = Right Nothing
  fromSQL v = map Just (fromSQL v)

-------------------------------------------------------------------------------
-- Rows

||| Reads a row column by column, from the left.
export
record RowParser a where
  constructor MkRowParser
  run : GCPtr RawStatement -> (count, at : Int32) -> IO (Either SQLiteError (Int32, a))

export
Functor RowParser where
  map f (MkRowParser run) = MkRowParser $ \st, count, at => do
    Right (next, x) <- run st count at
      | Left e => pure (Left e)
    pure (Right (next, f x))

export
Applicative RowParser where
  pure x = MkRowParser $ \_, _, at => pure (Right (at, x))
  MkRowParser runF <*> MkRowParser runX = MkRowParser $ \st, count, at => do
    Right (next, f) <- runF st count at
      | Left e => pure (Left e)
    Right (end, x) <- runX st count next
      | Left e => pure (Left e)
    pure (Right (end, f x))

export
Monad RowParser where
  MkRowParser run >>= f = MkRowParser $ \st, count, at => do
    Right (next, x) <- run st count at
      | Left e => pure (Left e)
    let MkRowParser rest = f x
    rest st count next

||| The next column.
export
column : FromSQL a => RowParser a
column = MkRowParser $ \st, count, at =>
  if at >= count
     then pure (Left (UsageError ("columns in the result: " ++ show count ++ ", the row type reads more")))
     else do
       Just v <- columnValue st at
         | Nothing => pure (Left (ResultError SQLITE_NOMEM "out of memory"))
       case fromSQL v of
         Right x => pure (Right (at + 1, x))
         Left why => do
           name <- columnName st at
           pure (Left (ColumnError (cast at) name why))

||| All the columns that are left.
export
columns : RowParser (List SQLValue)
columns = MkRowParser $ \st, count, at => go st count (cast (count - at)) at []
  where
    go : GCPtr RawStatement -> Int32 -> Nat -> Int32 -> List SQLValue -> IO (Either SQLiteError (Int32, List SQLValue))
    go _ _ Z at acc = pure (Right (at, reverse acc))
    go st count (S k) at acc = do
      let MkRowParser run = column {a = SQLValue}
      Right (next, v) <- run st count at
        | Left e => pure (Left e)
      go st count k next (v :: acc)

||| A type that a whole row is read as. For a record,
||| `fromRow = [| MkUser column column column |]`.
public export
interface FromRow a where
  fromRow : RowParser a

||| A row of one column.
export
FromSQL a => FromRow a where
  fromRow = column

||| `(a, b, c)` is a row of three columns.
export
FromSQL a => FromRow b => FromRow (a, b) where
  fromRow = [| MkPair column fromRow |]

||| A row of any number of columns.
export
FromRow (List SQLValue) where
  fromRow = columns

||| Read the row of the last `step`. A row with more columns than the type reads is
||| an error too: it is the sign of a query and a type that have gone apart.
export
parseRow : FromRow a => GCPtr RawStatement -> (count : Int32) -> IO (Either SQLiteError a)
parseRow st count = do
  let MkRowParser run = fromRow {a}
  Right (end, x) <- run st count 0
    | Left e => pure (Left e)
  pure $ if end == count then Right x
         else Left (UsageError ("columns in the result: " ++ show count ++ ", the row type reads: " ++ show end))
