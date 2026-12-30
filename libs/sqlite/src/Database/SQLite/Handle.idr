||| The two handles a program holds, `Database` and `Statement`. A module of their
||| own so that `Database.SQLite` can show the types without the calls of
||| `Database.SQLite.Raw`, which alone looks inside them. How they are locked and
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
public export
data Database = MkDatabase (GCPtr Cell)

||| A compiled SQL statement of a `Database`. It is released when nothing refers
||| to it any more.
public export
data Statement = MkStatement Database (GCPtr RawStatement)
