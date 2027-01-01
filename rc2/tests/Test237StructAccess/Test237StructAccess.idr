module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- What the C compiler does with the struct accesses rc2 writes
-- (rc2/doc/c-struct-support.md, "What the C compiler may assume of a field").

import System.FFI

Cell : Type
Cell = Struct "test237_cell" [("x", Int64), ("done", Int32)]

%foreign "C:idris2rc2_test237_make,libc,Test237StructAccess.h"
prim__make : Int64 -> PrimIO Cell

%foreign "C:idris2rc2_test237_read,libc,Test237StructAccess.h"
prim__read : Cell -> PrimIO Int64

%foreign "C:idris2rc2_test237_add,libc,Test237StructAccess.h"
prim__add : Cell -> Int64 -> PrimIO ()

%foreign "C:idris2rc2_test237_finish,libc,Test237StructAccess.h"
prim__finish : Cell -> PrimIO ()

%foreign "C:free,libc 6,stdlib.h"
prim__free : Cell -> PrimIO ()

-- `setField`, then an inline C function that reads the field.
%noinline
written : Cell -> Int64 -> IO ()
written c k = do
  setField c "x" k
  n <- primIO (prim__read c)
  setField c "x" (k + 1)
  m <- primIO (prim__read c)
  printLn (n, m)

-- `getField` before and after an inline C function that writes the field.
%noinline
readBack : Cell -> Int64 -> IO ()
readBack c k = do
  let v : Int64 = getField c "x"
  primIO (prim__add c k)
  let w : Int64 = getField c "x"
  printLn (v, w)

-- Reads the field until another thread has set it. Gives up after far more
-- reads than that takes.
%noinline
waitFor : Cell -> Int -> IO Int32
waitFor c n = do
  let v : Int32 = getField c "done"
  if v /= 0 then pure v else if n == 0 then pure (-1) else waitFor c (n - 1)

main : IO ()
main = do
  c <- primIO (prim__make 10)
  written c 5
  readBack c 100
  primIO (prim__finish c)
  printLn !(waitFor c 100000000000)
  primIO (prim__free c)
