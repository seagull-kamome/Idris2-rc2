module Test168NumericEdge.DoubleEq

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

import Data.String
import System

-- `==` on `Double` is exact: neighbouring values differ, `-0.0 == 0.0` and
-- NaN equals nothing. Each way rc2 compiles an equality compares every pair of
-- `values` and prints 0 or 1, so a wrong True shows as well as a wrong False.
-- Other tests may then compare Doubles with `==` instead of printing them.

bit : Bool -> String
bit b = if b then "1" else "0"

-- Known only at run time, so that no comparison folds.
values : Double -> List Double
values one = [ 0.0 * one, -0.0 * one, one, one + 2.220446049250313e-16
             , 0.3 * one, 0.1 * one + 0.2 * one, 9007199254740992.0 * one
             , 9007199254740992.0 * one + 2.0, 1.0e300 * one, 1.0e-300 * one
             , -one, one / (0.0 * one), -one / (0.0 * one)
             , (0.0 * one) / (0.0 * one) ]

data Box = MkBox Double Int

boxEq : Box -> Box -> Bool
boxEq (MkBox a _) (MkBox b _) = a == b

-- The comparison is a run-time argument: `==` is called as a closure.
viaDict : (a -> a -> Bool) -> List a -> a -> String
viaDict f [] _ = ""
viaDict f (y :: ys) x = bit (f x y) ++ viaDict f ys x

-- Both operands are literals once this is inlined: `Compiler.RC2.Opts.ConstFold`
-- folds the comparison.
known : (Double, Double) -> Bool
known (a, b) = a == b

-- A constant on one side, and a constant `case`.
near, matches : Double -> String
near x = concatMap bit [x == 0.0, x == 1.0, x == 0.3, 9007199254740992.0 == x, x == 1.0e300, x == 1.0e-300]
matches x = case x of
  1.0 => "one"
  0.3 => "third"
  9007199254740992.0 => "big"
  _ => "-"

export
run : IO ()
run = do
  args <- getArgs
  let one = if length args > 5 then 2.0 else 1.0
      vs = values one
  for_ vs $ \x => putStrLn $ unwords
    [ concatMap (\y => bit (x == y)) vs
    , concatMap (\y => bit (x /= y)) vs
    , concatMap (\y => bit (boxEq (MkBox x 1) (MkBox y 2))) vs
    , concatMap (\y => bit (Just x == Just y)) vs
    , viaDict (if length args > 5 then (<) else (==)) vs x
    , near x, matches x ]
  putStrLn $ concatMap bit
    [ known (MkPair 1.0 1.0), known (MkPair 1.0 1.0000000000000002)
    , known (MkPair 0.0 (-0.0)), known (MkPair 0.3 0.30000000000000004) ]
