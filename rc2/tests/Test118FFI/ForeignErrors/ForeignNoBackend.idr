module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Must fail to compile with the message in ForeignNoBackend.err (checked by
-- ../check.sh); never imported by Test118FFI.

-- Only a Scheme implementation: there is nothing rc2 can call.
%foreign "scheme:blodwen-thing"
prim__thing : Int -> Int

main : IO ()
main = printLn (prim__thing 1)
