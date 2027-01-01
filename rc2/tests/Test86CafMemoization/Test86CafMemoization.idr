module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Regression test for RMemoize (rc2/doc/caf-memoization.md): a plain
-- top-level unsafePerformIO CAF used to compile to an ordinary
-- 0-argument C function, re-run (and re-allocating its own IORef) on
-- every reference -- three independent counters instead of one shared
-- one (TODO.md's own former "Semantics: a plain unsafePerformIO CAF
-- isn't memoized either" entry: `0 0 0`, confirmed identically on both
-- --cg rc2 and upstream --cg refc before this fix). Expects `0 1 2`,
-- the same result --cg chez already gave.

import Data.IORef

counter : IORef Int
counter = unsafePerformIO (newIORef 0)

bump : IO Int
bump = do
  n <- readIORef counter
  writeIORef counter (n + 1)
  pure n

-- Each call allocates under its own world and forwards the caller's token.
%noinline
seven : PrimIO (IORef Int)
seven t = let MkIORes c _ := toPrim (newIORef 7) %MkWorld in MkIORes c t

-- The argument stays live. Specializing the inner action can remove
-- the last parameter of the call that reads the counter.
%noinline
offset : Int -> Int
offset n = n + unsafePerformIO (readIORef counter)

main : IO ()
main = do
  a <- bump
  b <- bump
  c <- bump
  printLn a
  printLn b
  printLn c

  first <- fromPrim seven
  second <- fromPrim seven
  writeIORef first 5
  printLn !(readIORef first)
  printLn !(readIORef second)

  printLn (offset 10)
  writeIORef counter 8
  printLn (offset 20)
