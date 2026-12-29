module Main

import Data.IORef
import System

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- A `let` of a call in front of a branch that reads its result in one arm only
-- (doc/branch-sinking.md, "Calls"). A callee that can do nothing but return
-- its result moves into that arm (`lazyFib`, `lazyText`); any other
-- stays in front, so an action whose result is not read still runs
-- (`report`, `bumped`), and so does a function that may trap (`shared`) or
-- applies a function it does not know (`mapped`).
--
-- What each call prints or counts is the output; `check.sh` looks in the dump
-- for the place of every call. The values sit beyond the immediate-Int range
-- where a reference count could go wrong. `main` also calls every callee
-- itself: one with a single caller is spliced into it and is no call.

%noinline
fib : Int -> Integer
fib n = if n < 2 then cast n else fib (n - 1) + fib (n - 2)

%noinline
lazyFib : Bool -> Int -> Integer
lazyFib loud n =
  let w = fib n
  in if loud then w * w else 1

%noinline
glue : List String -> String -> String
glue [] acc = acc
glue (s :: ss) acc = glue ss (acc ++ s)

-- `ss` and `pre` are the call's alone: the arm without the call drops them.
%noinline
lazyText : Bool -> List String -> String -> String
lazyText loud ss pre =
  let t = glue ss pre
  in if loud then t ++ t else "quiet"

-- `ss` is read again after the branch: the call spends a copy of the reference.
%noinline
lazyTextShared : Bool -> List String -> String -> (Nat, String)
lazyTextShared loud ss pre =
  let r = lazyText loud ss pre
  in (length ss, r)

covering %noinline
countdown : IORef Int -> Int -> IO Int
countdown r 0 = readIORef r
countdown r n = do
  putStrLn ("tick " ++ show n)
  modifyIORef r (+ 1)
  countdown r (n - 1)

covering %noinline
report : Bool -> IORef Int -> Int -> IO ()
report loud r n = do
  cnt <- countdown r n
  if loud then putStrLn ("total " ++ show cnt) else pure ()

-- An action that prints nothing: only the count shows that it ran.
%noinline
bump : IORef Int -> Int -> IO Int
bump r n = do
  old <- readIORef r
  writeIORef r (old + n)
  pure old

%noinline
bumped : Bool -> IORef Int -> Int -> IO Int
bumped loud r n = do
  old <- bump r n
  if loud then pure (old * 2) else pure n

%noinline
share : Int -> Int -> Int
share n k = if n > 1000 then share (n - k) k else n `div` k

%noinline
shared : Bool -> Int -> Int -> Int
shared loud n k =
  let q = share n k
  in if loud then q + q else 0

%noinline
applyAll : List (Int -> Int) -> Int -> Int
applyAll [] n = n
applyAll (f :: fs) n = applyAll fs (f n)

%noinline
mapped : Bool -> List (Int -> Int) -> Int -> Int
mapped loud fs n =
  let m = applyAll fs n
  in if loud then m + m else 0

covering
main : IO ()
main = do
  args <- getArgs
  let n = the Int (cast (length args))
      loud = n > 0
      quiet = n > 100
      big = n * 9000000000000000000
      words = [show n, show big, show (n + 1)]
  printLn (lazyFib loud (n + 19), lazyFib quiet (n + 19))
  printLn (lazyText loud words (show big), lazyText quiet words (show big))
  printLn (lazyTextShared loud words (show n), lazyTextShared quiet words (show n))
  r <- newIORef 0
  report loud r (n + 1)
  report quiet r (n + 1)
  printLn !(bumped loud r 10)
  printLn !(bumped quiet r 10)
  printLn !(readIORef r)
  printLn (shared loud 5000 (n + 6), shared quiet 5000 (n + 6))
  printLn (glue words "", share 5000 (n + 4), applyAll [(+ n)] big)
  printLn !(countdown r n)
  printLn !(bump r n)
  printLn (mapped loud [(+ n), (* 3)] big, mapped quiet [(+ n), (* 3)] big)
