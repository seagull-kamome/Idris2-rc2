module Main

import System
import Data.List

-- A comparison is a native Bits8: a bare one as a function's result makes
-- a Bool worker, one bound by a let is not boxed. Operand types: native
-- (Int, Double, Char), Boxed (Integer via Nat, String). Inlining is off
-- so that the functions below stay functions.

%cg rc2 noinline

data T = A Nat | B String | C

eqT : T -> T -> Bool
eqT (A x) (A y) = x == y
eqT (B x) (B y) = x == y
eqT _ _ = False

ltDbl : Double -> Double -> Bool
ltDbl a b = a < b

-- the comparison outlives the operands' last other use
bound : Integer -> Integer -> String
bound a b = let c = a == b in
            let s = show (a + b) in
            if c then "eq " ++ s else "ne " ++ s

-- a comparison joined with Int literals
mixed : Nat -> Nat -> Int
mixed a b = if a > 10 then 7 else (if a == b then 1 else 0)

main : IO ()
main = do
  args <- getArgs
  let n = length args
      nan = 0.0 / 0.0
  -- Keep calls with unknown tags so eqT still needs a worker.
  let left = if n > 0 then A n else C
      right = if n == 1 then A 1 else B "y"
      other = if n == 1 then A 0 else C
  printLn (eqT left right, eqT left other, eqT (B "x") (B "x"), eqT C C)
  printLn (ltDbl nan 1.0, ltDbl 1.0 nan, ltDbl 1.0 2.0, nan == nan, nan /= nan)
  printLn ('a' < 'b', cast {to = Int} n < 3, "ab" < "b", "b" < "ab")
  putStrLn (bound (cast n) 1)
  putStrLn (bound 12345678901234567890 12345678901234567890)
  printLn (mixed n 1, mixed n 0, mixed 20 0)
  printLn (length (filter (== n) [0, 1, n, 2, n]))
  printLn (map (\k => k == n) [0, 1, 2], zipWith (<) [1, 2, 3] [the Nat 3, 2, 1])
