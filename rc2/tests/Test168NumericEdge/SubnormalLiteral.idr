module Test168NumericEdge.SubnormalLiteral

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

import Data.Buffer

-- A `Double` literal below the smallest normal number (2.2250738585072014e-308)
-- keeps its value wherever it is written. `show` is not used: Chez and rc2
-- spell these numbers differently.

bit : Bool -> String
bit b = if b then "1" else "0"

literals : List Double
literals = [ 5.0e-324, -5.0e-324, 1.0e-310, 1.0e-308, 2.225073858507201e-308
           , 2.2250738585072014e-308 ]

tiny : Double
tiny = 1.0e-310

compared : Double -> String
compared x = concatMap bit
  [ x < 1.0e-310, x <= 1.0e-310, x == 1.0e-310, x >= 1.0e-310, x > 1.0e-310
  , 1.0e-310 > x, 1.0e-310 == x, x < tiny, x == -5.0e-324 ]

name : Double -> String
name x = case x of
  5.0e-324 => "min"
  1.0e-310 => "tiny"
  2.225073858507201e-308 => "max"
  0.0 => "zero"
  _ => "-"

printBits : Buffer -> Double -> IO ()
printBits buf x = do
  setDouble buf 0 x
  printLn !(getBits64 buf 0)

export
run : IO ()
run = do
  Just buf <- newBuffer 8 | Nothing => putStrLn "buffer allocation failed"
  traverse_ (printBits buf) literals
  -- Read at run time, so that nothing below folds.
  let inputs : List Double = map cast
        [ "0.0", "5.0e-324", "-5.0e-324", "1.0e-310", "2.225073858507201e-308", "1.0" ]
  for_ inputs $ \x => do
    putStrLn $ compared x ++ " " ++ name x
    printBits buf (x + 5.0e-324)
