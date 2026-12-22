module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Must fail to compile with the message in ForeignReturnsFunction.err (checked by
-- ../check.sh); never imported by Test118FFI.

%foreign "C:make_adder,libc,adder.h"
prim__makeAdder : Int -> PrimIO (Int -> Int)

main : IO ()
main = do
  f <- primIO (prim__makeAdder 1)
  printLn (f 2)
