# sqlite

`Database.SQLite` -- SQLite for programs compiled with rc2: run SQL with
parameters, read the rows as tuples or records, transactions, prepared
statements. `rc2` backend only (the package type-checks on Chez, but its
foreign calls are `CExpr:`).

```idris2
import Database.SQLite

record User where
  constructor MkUser
  id : Int
  name : String
  age : Maybe Nat

FromRow User where
  fromRow = [| MkUser column column column |]

main : IO ()
main = do
  r <- withDatabase "app.db" $ \db => do
    Right () <- executeScript db "CREATE TABLE IF NOT EXISTS users(id INTEGER PRIMARY KEY, name TEXT, age INTEGER)"
      | Left e => pure (Left e)
    Right () <- execute db "INSERT INTO users(name, age) VALUES (?, ?)" ["Alice", 30]
      | Left e => pure (Left e)
    query {a = User} db "SELECT id, name, age FROM users WHERE age > ?" [20]
  case r of
    Left e => printLn e
    Right users => traverse_ (putStrLn . name) users
```

The design, what the types guarantee, threads and `Control.Task`: [`doc/sqlite.md`](doc/sqlite.md).
What is missing: [`TODO.md`](TODO.md).

## Build & test

The package has no C of its own. It needs `rc2base` installed, and a program
that uses it needs `sqlite3.h` and `libsqlite3` when it is compiled
(`libsqlite3-dev` on Debian, `sqlite` in nixpkgs), 3.20 or later, built
thread-safe as every distribution does.

```sh
source ./env.sh                                       # at the repo root
(cd libs/rc2base && idris2 --install rc2base.ipkg)    # if not already installed
(cd libs/sqlite && idris2 --install sqlite.ipkg)
./rc2/build/exec/idris2-rc2 --cg rc2 -p sqlite -p rc2base -o app App.idr
```

`tests/verify.sh` installs the package, runs the tests and runs them again under
valgrind. `TestSQLiteTask` needs `control-async` installed too.
