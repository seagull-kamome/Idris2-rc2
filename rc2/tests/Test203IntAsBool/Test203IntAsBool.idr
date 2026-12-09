module Main

import System

-- Upstream's natHack makes `==` on `Nat` a bare `Int` comparison, and its constant folding makes
-- that a `0` or `1` of type `Int`, used where a `Bool` is (rc2/doc/immediate-ints.md). Each line
-- passes such a value through a place that boxes it: the join of a `case`, a list cell, a field.

data Speed = Slow | Normal | Fast

delay : Speed -> Nat
delay Slow = 32
delay Normal = 16
delay Fast = 8

record R where
  constructor MkR
  flag : Bool

flagJoin : Bool
flagJoin = (the Nat 3 == 3) && (the Nat 8 == 8)

check : String -> Bool -> IO ()
check n b = putStrLn ((if b then "ok   " else "FAIL ") ++ n)

main : IO ()
main = do
  args <- getArgs
  let k = length args
  check "join of inlined comparisons" (delay Slow == 32 && delay Normal == 16 && delay Fast == 8)
  check "join in a CAF" flagJoin
  check "join after a run-time test" (k > 0 && the Nat 8 == 8)
  check "list cell" (all id [the Nat 8 == 8, k == 1])
  check "field" (MkR (the Nat 8 == 8)).flag
  check "false stays false" (not (k > 0 && the Nat 8 == 9))
