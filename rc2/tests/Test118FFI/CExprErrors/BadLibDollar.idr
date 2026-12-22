module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- The shell syntax in the name is a no-op (`:`), so that nothing happens even if
-- the name were ever to reach a shell. Must fail to compile with the message in BadLibDollar.err (checked by
-- ../check.sh); never imported by Test118FFI.

%foreign "CExpr:O_CREAT,libc;libfoo$(:),fcntl.h"
prim__bad : Int

main : IO ()
main = printLn prim__bad
