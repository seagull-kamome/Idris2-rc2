module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- An Integer literal outside the immediate range is one static, read-only
-- GMP value in the generated C (check.sh), never parsed at run time. Its
-- value is right however many limbs it takes and whichever sign it has,
-- and an operation whose other operand is unique never writes into it:
-- the same literal gives the same results on every use. A list of such
-- literals is a constant constructor: statics pointing at the literals'.

import System

loop : Nat -> Integer -> Integer
loop Z acc = acc
loop (S k) acc = loop k ((acc * 3 + 12345) `mod` 18446744073709551616)

scale : Nat -> Integer
scale k = cast k * (-9223372036854775809)

shift : Nat -> Integer
shift k = cast k + 340282366920938463463374607431768211457

flipBig : Nat -> Integer
flipBig k = negate (340282366920938463463374607431768211457 - cast k)

wides : List Integer
wides = [18446744073709551616, -9223372036854775809, 340282366920938463463374607431768211457]

main : IO ()
main = do
  printLn (loop 1000 1)
  for_ [1, 2, 3] $ \k => printLn (scale k, shift k, flipBig k)
  printLn (shift 1 == shift 1, loop 1000 1 == loop 1000 1)
  args <- getArgs
  printLn (map (+ cast (length args)) wides)
