module Main

import Debug.Trace
import System

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- A `let` of a call in front of a branch that reads only one arm keeps the
-- call in front (doc/branch-sinking.md, "Deciding whether `value` is even a
-- candidate"). The call may have an effect, or trap, and the arm that does
-- not read its result would lose both.
--
-- `traced` leaves the `Nothing` path its two `trace`s. `divided` and `crashy`
-- leave a call that divides by zero and one that crashes. A trap ends the
-- process, so only one of the three can be the run's output: `run` prints the
-- `traced` pair, and `check.sh` runs the program again with `div` or `crash`
-- to reach the two traps and asserts on the dump for all three.
--
-- Every argument comes from the companion C file rather than from a literal,
-- so that no arm of the program folds away (as in Test202).

%foreign "C:idris2rc2_test220_feed,libc,Test220SinkEffects.h"
prim__feed : PrimIO Int

%noinline
traced : Int -> Int -> Maybe Int
traced n k =
  let a = trace "a" n
      b = trace "b" n
  in if k > 10 then Just (a + b) else Nothing

%noinline
zeroK : Int -> Int
zeroK n = n - n

%noinline
divBy : Int -> Int -> Int
divBy n k = n `div` k

%noinline
divided : Int -> Int
divided n =
  let k = zeroK n
      q = divBy n k
  in if k < 0 then q + 1 else 0

%noinline
boom : Int -> Bool -> Int
boom n go = if go then assert_total (idris_crash "boom") else n * 3

%noinline
crashy : Int -> Bool -> Int
crashy n go =
  let v = boom n go
  in if n > 100 then v else 0

export
run : IO ()
run = do
  _ <- primIO prim__feed
  s <- getLine
  args <- getArgs
  let n = cast (length s)
  case args of
       (_ :: "div" :: _) => printLn (divided n)
       (_ :: "crash" :: _) => printLn (crashy n True)
       _ => printLn (traced n n, traced n (n * 3))

main : IO ()
main = run