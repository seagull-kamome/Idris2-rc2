module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- A struct field read can sink into the branch that uses it. If C code
-- can change the struct first, the read stays before that change
-- (rc2/doc/branch-sinking.md, "Not sinking a struct read past C code").

import Data.IORef
import System.FFI

Cell : Type
Cell = Struct "test236_cell" [("x", Int)]

%foreign "C:idris2rc2_test236_make,libc,Test236StructReadOrder.h"
prim__make : Int -> PrimIO Cell

-- Adds 100 to the cell made last, which it keeps in a C variable.
%foreign "C:idris2rc2_test236_bump,libc,Test236StructReadOrder.h"
prim__bump : PrimIO Int

%foreign "C:idris2rc2_test236_free,libc,Test236StructReadOrder.h"
prim__free : Cell -> PrimIO ()

%foreign "C:malloc,libc 6,stdlib.h"
prim__malloc : Bits64 -> PrimIO AnyPtr

-- With no intervening call, the read can sink into the True arm.
-- The False arm must then drop p without reading it.
sinkableStructGet : Bool -> Cell -> Int
sinkableStructGet flag p =
  let fx : Int = getField p "x"
  in if flag
        then fx + fx
        else 0

-- The C call is in the same function.
%noinline
direct : Cell -> Int -> IO ()
direct c k = do
  let v : Int = getField c "x"
  n <- primIO prim__bump
  if k > 0 then printLn (v, n) else putStrLn "-"

-- It is behind an action that could be anything.
%noinline
behindAction : Cell -> IO Int -> Int -> IO ()
behindAction c act k = do
  let v : Int = getField c "x"
  n <- act
  if k > 0 then printLn (v, n) else putStrLn "-"

-- The change is a `setField` under another name.
%noinline
otherName : Cell -> Cell -> Int -> IO ()
otherName a b k = do
  let v : Int = getField a "x"
  setField b "x" (the Int 1)
  if k > 0 then printLn v else putStrLn "-"

data Held : Type where
  Gone : Held
  MkHeld : GCAnyPtr -> Int -> Held

-- It is the finalizer of the pointer in `h`, which lives up to the match.
%noinline
finalizer : Cell -> Held -> Int -> IO ()
finalizer c h k = do
  let v : Int = getField c "x"
  case h of
       Gone => putStrLn "gone"
       MkHeld _ i => if k > 0 then printLn (v, i) else printLn i

main : IO ()
main = do
  p1 <- primIO (prim__make 3)
  printLn (sinkableStructGet True p1)
  primIO (prim__free p1)
  p2 <- primIO (prim__make 3)
  printLn (sinkableStructGet False p2)
  primIO (prim__free p2)
  a <- primIO (prim__make 10)
  direct a 1
  direct a 0
  r <- newIORef (primIO prim__bump)
  behindAction a !(readIORef r) 1
  writeIORef r (pure 5)
  behindAction a !(readIORef r) 1
  behindAction a !(readIORef r) 0
  otherName a a 1
  primIO (prim__free a)
  b <- primIO (prim__make 20)
  p <- primIO (prim__malloc 1)
  g <- onCollectAny p (\q => do ignore (primIO prim__bump); free q)
  finalizer b (MkHeld g 3) 1
  finalizer b Gone 1
  primIO (prim__free b)
