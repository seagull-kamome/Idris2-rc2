module Test168NumericEdge.DoubleString

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- rc2's own, locale-independent Double <-> String casts
-- (support/rc2/idris2rc2_numeric.c). `show` gives what the type checker
-- computes, which is what Chez writes (rc2/doc/cast-fold-scope.md): the fewest
-- digits that read back as the same Double, and an exponent outside
-- [0.001, 10^10). Chez prints the saved output too.
--
-- In verify.sh's NO_REFC_DIFF_TESTS: real RefC uses "%f".

import Data.String
import Data.Buffer

showD : Double -> String
showD = show

roundTrips : Double -> Bool
roundTrips x = cast {to = Double} (show x) == x

-- The type checker works these out itself; the program prints the same.
asString : Double -> String
asString = cast

proofs : ( the String (cast 1.0e10) = "1e10", the String (cast 0.0001) = "1e-4"
         , the String (cast (1.0 / the Double 0.0)) = "+inf.0", the String (cast 5.0e-324) = "5e-324|1"
         , the String (cast 2.98023223876953125e-8) = "2.9802322387695313e-8" )
proofs = (Refl, Refl, Refl, Refl, Refl)

-- 2^n. Below a power of two the next Double is nearer than above it, and the
-- value can lie halfway between two candidates for the last digit.
powerOf2 : Int -> Double
powerOf2 n = if n < 0 then go (negate n) 0.5 1.0 else go n 2.0 1.0
  where
    go : Int -> Double -> Double -> Double
    go k by acc = if k <= 0 then acc else go (k - 1) by (acc * by)

parseBits : Buffer -> String -> IO ()
parseBits buf input = do
  setDouble buf 0 (cast input)
  printLn !(getBits64 buf 0)

export
run : IO ()
run = do
  putStrLn "--- show ---"
  putStrLn (showD 0.0)
  putStrLn (showD (-0.0))
  putStrLn (showD 1.0)
  putStrLn (showD (-1.0))
  putStrLn (showD 1.5)
  putStrLn (showD 0.1)
  putStrLn (showD 0.3)
  putStrLn (showD 3.14159)
  putStrLn (showD 100.0)
  putStrLn (showD 4000000000.0)
  putStrLn (showD 5000050000000.0)
  putStrLn (showD 1.0e21)
  putStrLn (showD 1.0e-6)
  putStrLn (showD 1.0e-7)
  putStrLn (showD 9007199254740992.0)   -- 2^53
  putStrLn (showD 1.7976931348623157e308)
  putStrLn (showD (0.0 / 0.0))
  putStrLn (showD (1.0 / 0.0))
  putStrLn (showD (-1.0 / 0.0))

  putStrLn "--- where the notation changes ---"
  traverse_ (putStrLn . showD)
    [ 9999999999.0, 9999999999.999998, 1.0e10, 12345678901.5, 123456789012345680000.0
    , 0.001, 0.0010000000000000002, 0.0009999999999999998, 0.00012345, -0.00001 ]

  putStrLn "--- last digit ---"
  putStrLn (unwords (map asString [1.0e10, 0.0001, 1.0 / 0.0, 5.0e-324, 2.98023223876953125e-8]))
  traverse_ (putStrLn . showD . powerOf2)
    [-1017, -140, -44, -25, -24, 0, 23, 24, 53, 62, 89, 1023]
  traverse_ (putStrLn . showD) [1.95990753173828125, 1.35468292236328125, 0.0136356353759765625, 5.0e22, 9.5367431640625e-7]

  putStrLn "--- subnormal ---"
  traverse_ (putStrLn . showD)
    [5.0e-324, -1.0e-323, 1.0e-310, 2.225073858507201e-308, 2.2250738585072014e-308]

  putStrLn "--- parse ---"
  printLn (cast {to = Double} "3.14159" == 3.14159)
  printLn (cast {to = Double} "+2.5" == 2.5)
  printLn (cast {to = Double} "1e10" == 1.0e10)
  printLn (cast {to = Double} "1E10" == 1.0e10)
  printLn (the (Maybe Double) (parseDouble "-123.5e2") == Just (-12350.0))

  putStrLn "--- subnormal parsing (binary64 bits) ---"
  Just buf <- newBuffer 8 | Nothing => putStrLn "buffer allocation failed"
  traverse_ (parseBits buf)
    [ "2.4703282292062327e-324", "2.4703282292062328e-324"
    , "-2.4703282292062327e-324", "-2.4703282292062328e-324"
    , "7.4109846876186981e-324", "7.4109846876186982e-324"
    , "2.22507385850720113e-308", "2.22507385850720114e-308" ]

  putStrLn "--- round trip ---"
  printLn (all roundTrips
    [ 0.1, 0.2, 0.3, 3.14159, 2.718281828459045
    , 1.0e21, 1.0e-7, 1.0e300, 1.0e-300
    , 9007199254740993.0, 1234567.891011, -0.000123456
    , 1.0 / 0.0, -1.0 / 0.0, 5.0e-324, 2.225073858507201e-308 ])
  putStrLn (showD (cast (showD (0.0 / 0.0))))

  putStrLn "--- done ---"
