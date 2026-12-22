module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Must fail to compile with the message in UnbalancedClose.err (checked by
-- ../check.sh); never imported by Test118FFI.

%foreign "CExpr:abs[$1),libc,stdlib.h"
prim__bad : Int32 -> Int32

main : IO ()
main = printLn (prim__bad 1)
