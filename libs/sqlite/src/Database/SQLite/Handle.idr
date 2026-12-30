||| The two handles a program holds, `Database` and `Statement`. Their constructors
||| are private: only a module below this one sees them, and that is
||| `Database.SQLite.Handle.Raw`. A program can't take a handle apart, nor put a
||| statement together with a database that is not its own. How they are locked and
||| released: libs/sqlite/doc/sqlite.md, "Handles".
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Database.SQLite.Handle

%default total

||| What a `Database` points to, a `void *[4]`: the connection (NULL once closed),
||| its lock, and the two results of `Raw`'s `prim__prepare` (the statement, and
||| where the SQL after it starts).
export
data Cell : Type where [external]

||| A `sqlite3_stmt`.
export
data RawStatement : Type where [external]

||| A connection to a database. It is closed when nothing refers to it any more,
||| or by `closeDatabase`. Any thread may use it, one operation at a time.
export
data Database = MkDatabase (GCPtr Cell)

||| A compiled SQL statement of a `Database`. It is released when nothing refers
||| to it any more.
export
data Statement = MkStatement Database (GCPtr RawStatement)
