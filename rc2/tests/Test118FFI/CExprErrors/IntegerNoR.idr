module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Must fail to compile with the message in IntegerNoR.err (checked by
-- ../check.sh); never imported by Test118FFI.

%foreign "CExpr:$1"
prim__bad : Int -> PrimIO Integer

main : IO ()
main = do { r <- primIO (prim__bad 1); printLn r }
