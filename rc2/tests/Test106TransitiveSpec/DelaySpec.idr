module Test106TransitiveSpec.DelaySpec

-- A top-level function that a `delay` captures: the tail of a stream
-- `walk step n = n :: walk step (step n)` holds both `step` and the next `n`.
-- With a function that captures nothing (`bump`, the step of `[k ..]` in
-- Prelude's `countFrom`) the thunk is redirected to a clone specialised for it, and
-- the cell keeps only `n` (`Compiler.RC2.Opts.SpecClosure`, `RDelay`;
-- doc/speculative-closure-specialization.md, "A delayed cell"). A closure that
-- captures something (`\x => x + k`, the step of `[k, k + 2 ..]`) stays generic.
-- The counts depend on the run-time arguments, so nothing folds away at compile time.

import System

walk : (Int -> Int) -> Int -> Stream Int
walk step n = n :: walk step (step n)

bump : Int -> Int
bump x = x + 3

sumFirst : Nat -> Int -> Stream Int -> Int
sumFirst Z acc _ = acc
sumFirst (S k) acc (x :: xs) = sumFirst k (acc + x) xs

export
run : IO ()
run = do
  args <- getArgs
  let k = cast (length args)
  let n = cast (length args) + 99
  printLn (sumFirst n 0 (walk bump k))
  printLn (sumFirst n 0 (walk (\x => x + k) 0))
  printLn (sumFirst n 0 [k ..])
  printLn (sumFirst n 0 [k, k + 2 ..])
