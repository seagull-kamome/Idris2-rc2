module Test168NumericEdge.ShiftCount

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- A shift by a count of any size or sign gives what the type checker computes,
-- which is what Chez gives (rc2/doc/shifts.md). rc2 kept the low 64 bits of an
-- Integer's count, so that a shift right by 2^64 gave the value itself, and
-- took a negative count for its magnitude, or for one past the type's width.
--
-- Chez prints the saved output up to "--- wrapped ---" too. There the type
-- checker's answer, and Chez's, is not a number of the type.

import Data.Bits
import Data.String
import Decidable.Equality

two64 : Integer
two64 = 18446744073709551616

-- The type checker works these out itself; the program prints the same.
proofInteger : ( prim__shr_Integer 12345 18446744073709551616 = 0, prim__shr_Integer (-12345) 18446744073709551617 = -1
               , prim__shl_Integer 5 (-1) = 2, prim__shr_Integer 5 (-1) = 10 )
proofInteger = (Refl, Refl, Refl, Refl)

proofFixed : (prim__shl_Int 5 (-1) = 2, prim__shr_Int 5 (-1) = 10, prim__shl_Int8 (-100) (-8) = -1)
proofFixed = (Refl, Refl, Refl)

-- For a count that turns out to be 2^64 the type checker knows the answer, so
-- it accepts that the last clause can't happen. The program used to get there.
answer : (n : Integer) -> n = 18446744073709551616 -> Dec (prim__shr_Integer 12345 n = 0) -> String
answer _ _ (Yes _) = "0, as the type checker says"
answer _ prf (No contra) = void (contra (rewrite prf in Refl))

known : (n : Integer) -> String
known n = case decEq n 18446744073709551616 of
  Yes prf => answer n prf (decEq (prim__shr_Integer 12345 n) 0)
  No _ => "another count"

integers : List Integer
integers =
  [ 0, 1, -1, 5, -12345, 4611686018427387903, -4611686018427387904, 4611686018427387904
  , 123456789012345678901234567890, -123456789012345678901234567890 ]

near, far : List Integer
near = [0, 1, 2, 61, 62, 63, 64, 65, 200]
far = [ 4611686018427387903, 4611686018427387904, 9223372036854775808, 18446744073709551615, 18446744073709551616
      , 18446744073709551617, 36893488147419103235 ]

-- The lists keep the operands for the run time.
table : Show a => String -> (a -> a -> a) -> List a -> List a -> IO ()
table name f xs ns = do
  putStrLn name
  for_ xs $ \x => putStrLn (show x ++ ": " ++ unwords (map (show . f x) ns))

int : Int -> Int -> String
int x c = show (prim__shl_Int x c) ++ "/" ++ show (prim__shr_Int x c)

export
run : IO ()
run = do
  putStrLn "--- Integer: shifts by any count ---"
  printLn [ prim__shr_Integer 12345 18446744073709551616, prim__shr_Integer (-12345) 18446744073709551617
          , prim__shl_Integer 5 (-1), prim__shr_Integer 5 (-1) ]
  printLn (map known [two64, two64 - 1])
  table "shr" prim__shr_Integer integers (near ++ far)
  table "shr by a negative count" prim__shr_Integer integers (map negate near)
  table "shl by a negative count" prim__shl_Integer integers (map negate (near ++ far))
  printLn (shiftR (the Integer 12345) (cast two64), shiftR (the Integer (-12345)) (cast two64))
  putStrLn "--- fixed width: a negative count ---"
  printLn (prim__shl_Int 5 (-1), prim__shr_Int 5 (-1), prim__shl_Int8 (-100) (-8))
  table "Int8 shl" prim__shl_Int8 [0, 5, -5, 127, -128] [-1, -2, -7, -8, -9, -128]
  table "Int16 shl" prim__shl_Int16 [0, 5, -5, 32767, -32768] [-1, -2, -15, -16, -17, -32768]
  table "Int32 shl" prim__shl_Int32 [0, 5, -5, 2147483647, -2147483648] [-1, -2, -31, -32, -33, -2147483648]
  table "Int64 shl" prim__shl_Int64 [0, 5, -5, 9223372036854775807, -9223372036854775808] [-1, -2, -63, -64, -65, -9223372036854775808]
  table "Int shl" prim__shl_Int [0, 5, -5, 9223372036854775807, -9223372036854775808] [-1, -2, -63, -64, -65, -9223372036854775808]
  table "Int8 shr" prim__shr_Int8 [0, 5, -5] [-1, -2, -4]
  table "Int16 shr" prim__shr_Int16 [0, 5, -5] [-1, -2, -12]
  table "Int32 shr" prim__shr_Int32 [0, 5, -5] [-1, -2, -28]
  table "Int64 shr" prim__shr_Int64 [0, 5, -5] [-1, -2, -60]
  putStrLn (unwords (map (int 5) [-60, -2, -1, 0, 1, 2]))
  putStrLn "--- wrapped ---"
  table "Int8 shr" prim__shr_Int8 [5, 100, -128] [-1, -6, -7, -8, -128]
  table "Int64 shr" prim__shr_Int64 [5, -5] [-61, -63, -64, -9223372036854775808]
