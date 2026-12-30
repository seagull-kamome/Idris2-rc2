# `Database.SQLite`: SQLite for rc2

| module | what it is |
|---|---|
| `Database.SQLite` | what programs import |
| `Database.SQLite.Types` | `ResultCode`, `SQLiteError`, `SQLValue` |
| `Database.SQLite.Convert` | `ToSQL`, `Params`, `FromSQL`, `RowParser`, `FromRow` |
| `Database.SQLite.Handle` | the types `Database` and `Statement`, their constructors private |
| `Database.SQLite.Handle.Raw` | the calls of libsqlite3, the lock |

## Why not `idris2-sqlite3`

[idris2-sqlite3](https://github.com/stefan-hoeck/idris2-sqlite3) is made for Chez.
Under rc2 it stops at two places:

- its `%foreign "C:..."` strings name a library and no header, so the generated C
  has no prototype and does not compile (`ffi-cexpr.md`, "Priority");
- a BLOB is a `ByteString`, which is made of `Data.Buffer.Core` and
  `Data.Array.Core` of the `array` package. Their primitives have Scheme and
  JavaScript implementations only.

Text also crosses as a NUL-terminated string there, and handles are released by
explicit calls. What would be left to share is the typed SQL language (`Expr`, `Cmd`,
`Table`), which is pure Idris and could be put on top of `execute` and `query`.

## No C shim

Every call is a `CExpr:` declaration (`rc2/doc/ffi-cexpr.md`) in `Handle.Raw`, so the
package has no Makefile and no `lib/`. The library is the system's: SQLite is
installed nearly everywhere, and a distribution updates it. A program that wants a
version of its own points `IDRIS2_CFLAGS` and `IDRIS2_LDFLAGS` at it.

## Handles

A `Database` is a `GCPtr` to a cell of four words: the `sqlite3 *`, a recursive
`sqlite3_mutex *`, and two words that `prim__prepare` writes its results to. A
`Statement` is its `Database` and a `GCPtr` to the `sqlite3_stmt`. rc2 runs the
finalizer of a `GCPtr` as soon as the last reference goes, so a database is closed
and a statement released at a known point, without a bracket.

- **Order.** The finalizer of a statement holds the cell, so the database outlives
  its statements whatever order the program drops them in.
- **`closeDatabase`** rolls back an open transaction, calls `sqlite3_close_v2` and
  clears the first word. Every operation looks at that word first, so using a closed
  database or a statement of one is a `UsageError` and never a use after free. If a
  `Statement` is still referred to, SQLite keeps the connection until it goes
  (`close_v2`'s "zombie"); left to `close_v2`, the rollback and the locks of the
  transaction would wait as long. Finalizing the statements in `closeDatabase` with
  `sqlite3_next_stmt` would close the file at once, but that also lists the
  statements that virtual tables (FTS) own, which they release again.
- **The lock.** An operation takes the mutex, looks at the word, makes all its calls
  and copies what they return before it gives the mutex back. The pointers of
  `sqlite3_errmsg` and `sqlite3_column_text` are only good until the next call, so
  a lock for each call (what SQLite does itself) would not be enough. The
  connection is therefore opened with `SQLITE_OPEN_NOMUTEX`, and the lock is
  taken once and not twice. It is a mutex of the cell and not the one of the
  connection (`sqlite3_db_mutex`), because that one goes with the connection, while
  another thread may be waiting for it.

## What the types guarantee

Checked by the compiler, so that no program that builds gets it wrong:

| what | by |
|---|---|
| A statement runs under the lock of its own database. | The constructors of `Database` and `Statement` are private; only `prepare` makes a `Statement`. |
| Every call of SQLite on a connection or a statement is made with the lock held, on a connection that was open when the lock was taken. | The calls want a `Session s`, a `Running s` or a `CurrentRow r`. Only `locked`, `running` and `nextRow` make one, for the action they are given: `s` and `r` are types that nothing outside the action can name, so it cannot be the action's result (as in Haskell's `ST`). |
| Values are bound and rows read only while the statement is in use, and it is reset afterwards. | `Running s`, as above. |
| A row is read before the next step ends it. | `CurrentRow r`, as above. |
| Only columns that are there are read: SQLite does not define the others. | `columnValue` and `columnName` want a proof of `So (inRow row i)`. |
| A connection that SQLite is called with is not NULL. | `NonNullPtr`. |
| The thread that takes the lock gives it back. | The body of a `transaction` is `IO`, not any `HasIO`. |

`tests/TestSQLiteTypes` holds a program for most of these that has to be refused.

The number of parameters, the number of columns, a database that is closed and a
statement that is in use are checked while the program runs and give a `UsageError`.
[`TODO.md`](../TODO.md) says which of these types could take over, what stands in the way,
and how an action could still smuggle a `Session` out.

## Values

| SQLite | `SQLValue` | `FromSQL` / `ToSQL` |
|---|---|---|
| NULL | `SQLNull` | `Maybe a` |
| INTEGER | `SQLInteger Int64` | `Int`, `Int8`..`Int64`, `Bits8`..`Bits64`, `Nat`, `Integer`, `Bool` |
| REAL | `SQLReal Double` | `Double` (reads an INTEGER too) |
| TEXT | `SQLText String` | `String` |
| BLOB | `SQLBlob Buffer` | `Buffer` |

- Text and blobs cross as a pointer and a length, so a NUL in them is data. They are
  copied once each way: bound with `SQLITE_TRANSIENT`, read into a fresh `String` or
  `Buffer`. Text that is not UTF-8 is read as it is; its characters come out as
  U+FFFD (`rc2/support/rc2/idris2rc2_utf8.h`).
- A number that does not fit is an error on both sides: an `Integer` over 64 bits as
  a parameter, 256 read as a `Bits8`. `cast` would cut it.
- SQL text and file names end at a NUL for SQLite, which would drop the rest without
  a word. They are refused.
- SQLite stores NaN as NULL.

## Parameters and rows

`Params` is written as a list whose elements may have any `ToSQL` types
(`["Alice", 30]`), or `named [":name" .= "Alice"]`. The number of values has to be the
number of parameters: SQLite takes NULL for the ones that get none.

`FromRow` reads a row from the left: a type with `FromSQL` is a row of one column, a
tuple one of several, a record is `[| MkUser column column column |]`, and
`List SQLValue` is any row. The row type has to read every column.

`execute` and `query` take exactly one statement and refuse text with another one after
it, so SQL that got into a string cannot add a statement. `executeScript` runs
any number, without parameters.

## Errors

Every call gives `Either SQLiteError`: `ResultError` with the extended result code and
SQLite's message, `ParameterError`, `ColumnError`, or `UsageError` for what the library
itself refuses. `hasCode SQLITE_BUSY e` compares the primary code, `hasCode
SQLITE_CONSTRAINT_UNIQUE e` the extended one.

## Transactions

`transaction db act` commits when `act` gives `Right` and rolls back when it gives
`Left`, or when the commit fails. Within another one it is a savepoint.
`transactionWith` has the mode (`Immediate` for a transaction that reads and then
writes on a file others write to) and errors of the caller's own type.

## Threads

A `Database` may be shared by threads. An operation is one step for the others, and so
is a whole `transaction` or `foldRows`, because they hold the lock from beginning to end.
The threads therefore take turns. For reads that run side by side, open a database for
each thread on the same file, in WAL mode (`PRAGMA journal_mode = WAL`).

An action that runs with the lock held (the body of a `transaction`, the function of a
`foldRows`) must not wait for a thread that needs the database.

## `Control.Task`

A call blocks its thread, so run it on a worker: `blocking (query db sql ps)`. A
transaction is one `blocking (transaction db ...)`: its body is `IO` and not a `Task`,
because the thread that takes the lock has to give it back, and a task may go on with
another thread between two steps. A task that is given up (`race`, `timeoutAt`) does
not stop a call that has started; the transaction is still committed or rolled back as
a whole. The package does not depend on `control-async`.

## Measured

1,000,000 rows of an INTEGER, a short TEXT and a REAL in a database in memory
(SQLite 3.45.1, x86-64), against the same calls written in C:

| | C | `Database.SQLite` |
|---|---|---|
| insert with a prepared statement, one transaction | 368 ms | 557 ms |
| read every column of every row (`foldRows`) | 79 ms | 361 ms |

What is missing is listed in [`TODO.md`](../TODO.md).
