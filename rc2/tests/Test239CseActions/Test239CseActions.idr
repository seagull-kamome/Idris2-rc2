module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Equal terms without variables in several functions, one definition for upstream's CSE
-- (rc2/doc/caf-memoization.md, "What CSE shares"): each runs its effects every time it is reached.

import Data.IORef

say : String -> PrimIO ()
say s = toPrim (putStrLn s)

-- The end of both functions.
%noinline
greet : String -> PrimIO ()
greet name w = case say name w of
  MkIORes _ w1 => case say "b" w1 of
    MkIORes _ w2 => say "c" w2

%noinline
count : Int -> PrimIO ()
count n w = case say (show n) w of
  MkIORes _ w1 => case say "b" w1 of
    MkIORes _ w2 => say "c" w2

%noinline
ask : String -> Int -> Int -> PrimIO Int
ask s j k = toPrim (do putStrLn s; pure (j * k))

-- In front of more work: the first result is dropped, the second is read.
%noinline
before : String -> PrimIO ()
before s w = case say s w of
  MkIORes _ w1 => case ask "ask" 1 2 w1 of
    MkIORes _ w2 => case ask "again" 10 2 w2 of
      MkIORes n w3 => say (s ++ show n) w3

%noinline
between : String -> PrimIO ()
between s w = case say s w of
  MkIORes _ w1 => case ask "ask" 1 2 w1 of
    MkIORes _ w2 => case ask "again" 10 2 w2 of
      MkIORes n w3 => case say (show n) w3 of
        MkIORes _ w4 => say s w4

-- An equal part inside a larger equal one.
%noinline
outer : String -> PrimIO ()
outer s w = case say s w of
  MkIORes _ w1 => case say "o" w1 of
    MkIORes _ w2 => case say "b" w2 of
      MkIORes _ w3 => say "c" w3

%noinline
outer2 : Int -> PrimIO ()
outer2 n w = case say (show n) w of
  MkIORes _ w1 => case say "o" w1 of
    MkIORes _ w2 => case say "b" w2 of
      MkIORes _ w3 => say "c" w3

-- The rest of an action behind a `Lazy` that is used once.
%noinline
force : (1 _ : Lazy (IORes ())) -> IORes ()
force x = Force x

%noinline
later : String -> PrimIO ()
later s w = case say s w of
  MkIORes _ w1 => force (Delay (case say "l" w1 of MkIORes _ w2 => say "m" w2))

%noinline
later2 : Int -> PrimIO ()
later2 n w = case say (show n) w of
  MkIORes _ w1 => force (Delay (case say "l" w1 of MkIORes _ w2 => say "m" w2))

-- Two cells from equal definitions.
left, right : IORef Int
left = unsafePerformIO (newIORef 5)
right = unsafePerformIO (newIORef 5)

-- No effect, but an unknown function is applied: one evaluation for the program (check.sh). The
-- `()` of `nothing` is erased like a world.
%foreign "C:abs,libc 6,stdlib.h"
size : Int32 -> Int32

%noinline
applied : (Int -> a) -> Int -> List a
applied f 0 = []
applied f n = f n :: applied f (n - 1)

%noinline
listed : Int -> List Int
listed n = n :: applied (+ 1) (cast (size (-3)))

%noinline
listed2 : Int -> List Int
listed2 n = applied (+ 1) (cast (size (-3))) ++ [n]

%noinline
nothing : (Int -> ()) -> Int -> ()
nothing f n = f n

%noinline
units : Nat -> Nat
units n = n + length (applied (nothing (const ())) (cast (size (-4))))

%noinline
units2 : Nat -> Nat
units2 n = n * length (applied (nothing (const ())) (cast (size (-4))))

main : IO ()
main = do
  fromPrim (greet "x")
  fromPrim (greet "y")
  fromPrim (count 1)
  fromPrim (count 2)
  fromPrim (before "p")
  fromPrim (between "q")
  fromPrim (before "r")
  fromPrim (between "s")
  fromPrim (outer "t")
  fromPrim (outer2 3)
  fromPrim (outer "u")
  fromPrim (later "v")
  fromPrim (later "w")
  fromPrim (later2 4)
  writeIORef left 1
  printLn !(readIORef right)
  printLn (listed 7)
  printLn (listed 8)
  printLn (listed2 9)
  printLn (units 1)
  printLn (units 2)
  printLn (units2 3)
