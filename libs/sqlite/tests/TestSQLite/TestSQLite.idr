module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Database.SQLite on one thread: values of every storage class there and back,
-- parameters by place and by name, rows as tuples, records and lists, every kind
-- of error, transactions and savepoints, closing, and the order in which the
-- handles go. Files are made in the current directory and removed again.

import Data.Buffer
import Data.IORef
import Data.List
import Data.String
import System.File

import Database.SQLite

%default covering

-------------------------------------------------------------------------------
-- Helpers

section : String -> IO ()
section name = putStrLn ("-- " ++ name)

report : Show a => String -> Either SQLiteError a -> IO ()
report what (Right x) = putStrLn (what ++ ": " ++ show x)
report what (Left e) = putStrLn (what ++ ": error: " ++ show e)

bytes : List Bits8 -> IO Buffer
bytes xs = do
    Just b <- newBuffer (cast (length xs))
      | Nothing => assert_total (idris_crash "newBuffer")
    go b 0 xs
    pure b
  where
    go : Buffer -> Int -> List Bits8 -> IO ()
    go _ _ [] = pure ()
    go b i (x :: rest) = setBits8 b i x *> go b (i + 1) rest

showValue : SQLValue -> IO String
showValue SQLNull = pure "NULL"
showValue (SQLInteger n) = pure ("INTEGER " ++ show n)
showValue (SQLReal d) = pure ("REAL " ++ show d)
showValue (SQLText s) = pure ("TEXT " ++ show s)
showValue (SQLBlob b) = pure ("BLOB " ++ show !(bufferData' b))

with_ : String -> (Database -> IO ()) -> IO ()
with_ path act = do
  Right db <- openDatabase path
    | Left e => putStrLn ("cannot open " ++ path ++ ": " ++ show e)
  act db

-- One value through a parameter and back, as SQLite sees it and as we read it.
there : Database -> String -> SQLValue -> IO ()
there db what v = do
  Right [(t, x)] <- query {a = (String, SQLValue)} db "SELECT typeof(?1), ?1" [v]
    | Right rows => putStrLn (what ++ ": " ++ show (length rows) ++ " rows")
    | Left e => putStrLn (what ++ ": error: " ++ show e)
  putStrLn (what ++ ": " ++ t ++ ", " ++ !(showValue x))

record User where
  constructor MkUser
  id : Int
  name : String
  age : Maybe Nat
  admin : Bool

FromRow User where
  fromRow = [| MkUser column column column column |]

Show User where
  show u = "#" ++ show u.id ++ " " ++ u.name ++ " " ++ show u.age ++ (if u.admin then " admin" else "")

users : Database -> IO (Either SQLiteError ())
users db = do
  Right () <- executeScript db """
    -- a comment; with a semicolon
    CREATE TABLE users(id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, age INTEGER CHECK (age < 200), admin INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE posts(user INTEGER NOT NULL REFERENCES users(id), body TEXT);
    """
    | Left e => pure (Left e)
  executeMany db "INSERT INTO users(name, age, admin) VALUES (?, ?, ?)"
    [ ["Alice", 30, True], ["ぼぶ", the (Maybe Nat) Nothing, False], ["Carol", Just 41, False] ]

countUsers : Database -> IO (Either SQLiteError (Maybe Nat))
countUsers db = queryFirst db "SELECT count(*) FROM users" []

-------------------------------------------------------------------------------
-- Tests

testValues : IO ()
testValues = with_ ":memory:" $ \db => do
  section "values"
  there db "null" SQLNull
  there db "least Int64" (SQLInteger (-9223372036854775808))
  there db "greatest Int64" (SQLInteger 9223372036854775807)
  there db "real" (SQLReal 0.1)
  there db "infinity" (SQLReal (1.0 / 0.0))
  there db "NaN" (SQLReal (0.0 / 0.0))
  there db "text" (SQLText "日本語 🐈")
  there db "empty text" (SQLText "")
  there db "text with NUL" (SQLText "a\NULb")
  there db "blob" (SQLBlob !(bytes [0, 1, 0, 255]))
  there db "empty blob" (SQLBlob !(bytes []))
  report "length of a long text" (map (map (\s => (length s, s == replicate 100000 'あ')))
    !(queryFirst {a = String} db "SELECT ?1 || ''" [replicate 100000 'あ']))
  report "text that is not UTF-8" !(queryFirst {a = String} db "SELECT CAST(x'41ff42' AS TEXT)" [])

testRows : IO ()
testRows = with_ ":memory:" $ \db => do
  section "rows"
  report "users" !(users db)
  report "records" !(query {a = User} db "SELECT id, name, age, admin FROM users ORDER BY id" [])
  report "tuples" !(query {a = (String, Maybe Int, Double)} db "SELECT name, age, id / 2.0 FROM users ORDER BY id" [])
  report "one column" !(query {a = String} db "SELECT name FROM users WHERE age > ? ORDER BY name" [35])
  report "no row" !(query {a = String} db "SELECT name FROM users WHERE 0" [])
  report "first" !(queryFirst {a = String} db "SELECT name FROM users ORDER BY id DESC" [])
  report "first of none" !(queryFirst {a = String} db "SELECT name FROM users WHERE 0" [])
  Right rows <- query {a = List SQLValue} db "SELECT * FROM users WHERE id = 2" []
    | Left e => printLn e
  traverse_ (\row => traverse showValue row >>= printLn) rows
  report "fold" !(foldRows {a = Int} db "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 100000) SELECT i FROM n" []
                   (\sum, i => pure (sum + i)) 0)
  report "rowid" !(lastInsertRowId db)
  report "update" !(execute db "UPDATE users SET age = 1" [])
  report "changes" !(changes db)
  report "RETURNING" !(query {a = (Int, String)} db "INSERT INTO users(name) VALUES (?) RETURNING id, name" ["Dave"])

testParameters : IO ()
testParameters = with_ ":memory:" $ \db => do
  section "parameters"
  let q : Params -> IO (Either SQLiteError (List (Int, String)))
      q = query db "SELECT :n + 1, @s || :n"
  report "by name" !(q (named ["@s" .= "x", ":n" .= 1]))
  report "by place" !(q [1, "x"])
  report "a name too many" !(q (named ["@s" .= "x", ":n" .= 1, ":m" .= 2]))
  report "a name missing" !(q (named ["@s" .= "x"]))
  report "a name without its sign" !(q (named ["s" .= "x", ":n" .= 1]))
  report "too few" !(q [1])
  report "too many" !(q [1, "x", 2])
  report "none wanted" !(query {a = Int} db "SELECT 1" [1])
  report "a list" !(query {a = (Int, Int)} db "SELECT ?, ?" (values [SQLInteger 1, SQLInteger 2]))
  report "too large" !(query {a = Integer} db "SELECT ?, ?" [1, the Integer 9223372036854775808])
  report "too large Bits64" !(query {a = Integer} db "SELECT ?" [the Bits64 18446744073709551615])

testErrors : IO ()
testErrors = with_ ":memory:" $ \db => do
  section "errors"
  report "users" !(users db)
  report "syntax" !(execute db "SELEKT 1" [])
  report "no table" !(query {a = Int} db "SELECT x FROM nowhere" [])
  report "script" !(executeScript db "CREATE TABLE t(x); INSERT INTO nowhere VALUES (1); DROP TABLE t")
  report "the script stopped there" !(query {a = String} db "SELECT name FROM sqlite_schema WHERE name = 't'" [])
  report "two statements" !(execute db "DELETE FROM users; SELECT 1" [])
  report "none of them ran" !(countUsers db)
  report "a second one that is wrong" !(execute db "SELECT 1; SELEKT 2" [])
  report "a comment after it" !(queryFirst {a = Int} db "SELECT 1; -- one ;\n /* two */ ;  " [])
  report "no statement" !(execute db " -- nothing" [])
  report "NUL in SQL" !(execute db "SELECT 1\NUL garbage" [])
  report "NUL in a script" !(executeScript db "SELECT 1;\NUL garbage")
  let code : ResultCode -> Either SQLiteError () -> IO ()
      code expect = putStrLn . either (\e => if hasCode expect e then "as expected" else show e) (const "no error")
  dup <- execute db "INSERT INTO users(name) VALUES ('Alice')" []
  report "unique" dup
  code SQLITE_CONSTRAINT dup
  code SQLITE_CONSTRAINT_UNIQUE dup
  code SQLITE_CONSTRAINT_NOTNULL dup
  code SQLITE_CONSTRAINT_NOTNULL !(execute db "INSERT INTO users(name) VALUES (NULL)" [])
  code SQLITE_CONSTRAINT_CHECK !(execute db "INSERT INTO users(name, age) VALUES ('Eve', 200)" [])
  code SQLITE_CONSTRAINT_PRIMARYKEY !(execute db "INSERT INTO users(id, name) VALUES (1, 'Eve')" [])
  report "foreign keys on" !(execute db "PRAGMA foreign_keys = ON" [])
  code SQLITE_CONSTRAINT_FOREIGNKEY !(execute db "INSERT INTO posts VALUES (99, '')" [])
  report "wrong type" !(query {a = (Int, Int)} db "SELECT id, name FROM users" [])
  report "NULL" !(query {a = (String, Int)} db "SELECT name, age FROM users ORDER BY id" [])
  report "out of range" !(query {a = Bits8} db "SELECT 256" [])
  report "negative Nat" !(query {a = Nat} db "SELECT -1" [])
  report "not a Bool" !(query {a = Bool} db "SELECT 2" [])
  report "too few columns" !(query {a = (Int, Int)} db "SELECT 1" [])
  report "too many columns" !(query {a = Int} db "SELECT 1, 2" [])
  report "an error in the middle" !(query {a = Int} db "SELECT abs(-9223372036854775807 - (id = 2)) FROM users ORDER BY id" [])
  report "still works" !(countUsers db)

testStatements : IO ()
testStatements = with_ ":memory:" $ \db => do
  section "prepared statements"
  report "users" !(users db)
  Right byId <- prepare db "SELECT name FROM users WHERE id = ?"
    | Left e => printLn e
  report "1" !(queryPrepared {a = String} byId [1])
  report "3" !(queryPrepared {a = String} byId [3])
  report "wrong count" !(queryPrepared {a = String} byId [])
  report "2, after an error" !(queryPrepared {a = String} byId [2])
  Right add <- prepare db "INSERT INTO users(name) VALUES (?)"
    | Left e => printLn e
  report "add" !(executePrepared add ["Dave"])
  report "add again" !(executePrepared add ["Dave"])
  report "add another" !(executePrepared add ["Eve"])
  Right list <- prepare db "SELECT id FROM users"
    | Left e => printLn e
  Right wide <- prepare db "SELECT * FROM posts"
    | Left e => printLn e
  report "posts" !(executeScript db "INSERT INTO posts VALUES (1, 'x')")
  report "every column" !(map (map (map length)) (queryPrepared {a = List SQLValue} wide []))
  report "one more" !(executeScript db "ALTER TABLE posts ADD COLUMN more INTEGER")
  report "every column, again" !(map (map (map length)) (queryPrepared {a = List SQLValue} wide []))
  report "within its own rows" !(foldPrepared {a = Int} list [] (\_, _ => queryPrepared {a = Int} list []) (Right []))
  report "another within the rows" !(foldPrepared {a = Int} list []
    (\acc, i => do
      Right names <- queryPrepared {a = String} byId [i]
        | Left e => pure acc
      pure (acc ++ names)) (the (List String) []))

testTransactions : IO ()
testTransactions = with_ ":memory:" $ \db => do
  section "transactions"
  report "users" !(users db)
  let add : String -> IO (Either SQLiteError ())
      add name = execute db "INSERT INTO users(name) VALUES (?)" [name]
  report "commit" !(transaction db (add "Dave"))
  report "count" !(countUsers db)
  report "rollback" !(transaction db (do
    Right () <- add "Eve"
      | Left e => pure (Left e)
    report "inside" !(countUsers db)
    add "Eve"))
  report "count" !(countUsers db)
  report "nested" !(transaction db (do
    Right () <- add "Eve"
      | Left e => pure (Left e)
    inner <- transaction db (do
      _ <- add "Frank"
      add "Alice")
    report "inner" inner
    report "inner that works" !(transaction db (add "Grace"))
    pure (Right ())))
  report "names" !(query {a = String} db "SELECT name FROM users ORDER BY id" [])
  r <- transactionWith show Immediate db (do
    _ <- add "Heidi"
    pure (the (Either String ()) (Left "changed my mind")))
  printLn r
  report "count" !(countUsers db)
  _ <- execute db "PRAGMA foreign_keys = ON" []
  _ <- executeScript db "CREATE TABLE late(u REFERENCES users(id) DEFERRABLE INITIALLY DEFERRED)"
  report "commit that fails" !(transaction db (execute db "INSERT INTO late VALUES (99)" []))
  report "nothing is left open" !(transaction db (add "Ivan"))

testClosing : IO ()
testClosing = do
  section "closing"
  with_ ":memory:" $ \db => do
    report "users" !(users db)
    Right st <- prepare db "SELECT name FROM users"
      | Left e => printLn e
    closeDatabase db
    report "query" !(query {a = Int} db "SELECT 1" [])
    report "script" !(executeScript db "SELECT 1")
    report "prepare" !(map (map (const ())) (prepare db "SELECT 1"))
    report "statement" !(queryPrepared {a = String} st [])
    report "transaction" !(transaction db (pure (Right ())))
    report "rowid" !(lastInsertRowId db)
    closeDatabase db
  -- the statement outlives every other reference to its database
  Right st <- (do
    Right db <- openDatabase ":memory:"
      | Left e => pure (Left e)
    _ <- users db
    prepare db "SELECT name FROM users WHERE id = 1")
    | Left e => printLn e
  report "statement alone" !(queryPrepared {a = String} st [])
  report "closed within a fold" !(withDatabase ":memory:" (\db => do
    _ <- users db
    foldRows {a = Int} db "SELECT id FROM users" [] (\n, _ => closeDatabase db *> pure (n + 1)) 0))

path : String
path = "TestSQLite.scratch.db"

testFiles : IO ()
testFiles = do
  section "files"
  putStrLn ("version 3: " ++ show (isPrefixOf "3." !sqliteVersion))
  _ <- removeFile path
  report "missing, read only" !(map (map (const ())) (openDatabaseWith ({ mode := ReadOnly } defaultOpenOptions) path))
  report "missing, read and write" !(map (map (const ())) (openDatabaseWith ({ mode := ReadWrite } defaultOpenOptions) path))
  report "NUL in the path" !(map (map (const ())) (openDatabase "a\NULb"))
  report "made" !(withDatabase path users)
  report "read again" !(withDatabase path countUsers)
  Right ro <- openDatabaseWith ({ mode := ReadOnly } defaultOpenOptions) path
    | Left e => printLn e
  report "write, read only" !(execute ro "DELETE FROM users" [])
  let quick = { busyTimeoutMs := 0 } defaultOpenOptions
  Right a <- openDatabaseWith quick path
    | Left e => printLn e
  Right b <- openDatabaseWith quick path
    | Left e => printLn e
  report "two writers" !(transactionWith id Immediate a (do
    r <- transactionWith id Immediate b (pure (Right ()))
    putStrLn ("the second: " ++ either (\e => if hasCode SQLITE_BUSY e then "busy" else show e) (const "no error") r)
    pure (Right ())))
  report "the second, later" !(transactionWith id Immediate b (pure (Right ())))
  -- a statement that is still there must not keep the lock of the transaction
  Right st <- prepare a "SELECT 1"
    | Left e => printLn e
  report "closed in a transaction" !(transaction a (do
    _ <- execute a "DELETE FROM users" []
    closeDatabase a
    pure (Right ())))
  report "the second, after that" !(transactionWith id Immediate b (countUsers b))
  report "the statement left over" !(queryPrepared {a = Int} st [])
  Right () <- writeFile path "this is not a database, but it is long enough to be looked at"
    | Left e => printLn e
  report "not a database" !(withDatabase path countUsers)
  Right () <- removeFile path
    | Left e => printLn e
  pure ()

main : IO ()
main = do
  testValues
  testRows
  testParameters
  testErrors
  testStatements
  testTransactions
  testClosing
  testFiles
