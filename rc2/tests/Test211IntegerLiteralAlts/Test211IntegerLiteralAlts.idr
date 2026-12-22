module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- A `case` alternative on an Integer literal outside the immediate range
-- compares the scrutinee with the literal's read-only GMP static, never
-- parsing the literal at run time (check.sh). A wide scrutinee matches its
-- own literal only, and an immediate one matches no wide literal. Checked
-- against a saved .expected: RefC writes such a literal as a C integer
-- constant, which no C integer type holds.

classify : Integer -> String
classify 18446744073709551616 = "2^64"
classify (-9223372036854775809) = "-2^63 - 1"
classify 340282366920938463463374607431768211456 = "2^128"
classify 5 = "5"
classify _ = "other"

wide : Nat -> Integer -> Integer
wide k x = cast k * x

main : IO ()
main = do
  printLn (map classify [ wide 1 18446744073709551616, wide 1 (-9223372036854775809)
                        , wide 2 170141183460469231731687303715884105728
                        , wide 5 1, wide 1 18446744073709551617, wide 0 1 ])
  for_ [1, 2, 3] $ \k => putStrLn (classify (wide k 18446744073709551616))
