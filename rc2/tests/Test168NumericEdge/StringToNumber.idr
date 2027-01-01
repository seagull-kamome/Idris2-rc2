module Test168NumericEdge.StringToNumber

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- A cast from String to a number gives what the type checker computes, which
-- is what Chez reads: the whole string is one number, or the answer is 0, for
-- every target type. rc2 used C's atoi and friends, which differ from type to
-- type: "1 2" was 12 as an Integer and 1 as an Int, "3.7" was 0 and 3.
--
-- Chez prints the saved output up to "--- no answer ---" too, but for how it
-- writes an infinity, NaN or a very small Double. At the strings after it a
-- Chez program stops (an infinity as an Integer), or the value is not real.

-- The type checker works these out itself; the program prints the same.
proofs : ( the Integer (cast "1 2") = 0, the Integer (cast "+5") = 5
         , the Integer (cast "3.7") = 3, the Int (cast "12abc") = 0
         , the Int (cast "1e3") = 1000, the Integer (cast "7/2") = 3 )
proofs = (Refl, Refl, Refl, Refl, Refl, Refl)

proofDouble : (the Double (cast "1/2") = 0.5, the Double (cast " 5") = 0.0)
proofDouble = (Refl, Refl)

literals : List Integer
literals = [cast "1 2", cast "+5", cast "3.7", cast (the Int (cast "12abc")), cast (the Int (cast "1e3")), cast "7/2"]

integers : String -> List Integer
integers s =
  [ cast s, cast (the Int (cast s)), cast (the Nat (cast s))
  , cast (the Int8 (cast s)), cast (the Int16 (cast s)), cast (the Int32 (cast s)), cast (the Int64 (cast s))
  , cast (the Bits8 (cast s)), cast (the Bits16 (cast s)), cast (the Bits32 (cast s)), cast (the Bits64 (cast s)) ]

row : String -> IO ()
row s = putStrLn (show s ++ " " ++ show (integers s))

rowDouble : String -> IO ()
rowDouble s = putStrLn (show s ++ " " ++ show (the Double (cast s)))

export
run : IO ()
run = do
  putStrLn "--- String to number: literals ---"
  printLn literals
  putStrLn "--- numbers ---"
  traverse_ row
    [ "12", "-12", "+5", "0012", "-0", "3.7", "-3.7", "3.", ".5", "1e3", "1E+3", "-25e-1", "300", "-129", "70000"
    , "4611686018427387904", "-4611686018427387905", "9223372036854775807", "9223372036854775808"
    , "-9223372036854775809", "18446744073709551615", "18446744073709551616", "+340282366920938463463374607431768211457"
    , "1e19", "123456789012345678901.5" ]
  putStrLn "--- not numbers ---"
  traverse_ row
    [ "", " ", "+", "-", ".", "-.", "e5", " 5", "5 ", "\t7", "7\n", "1 2", "12abc", "12e", "1e+", "1.2.3", "--1", "+-1"
    , "1_000", "1,000", "0x10", "#x10", "5L", "nan", "inf", "12\0", "\0", "１２" ]
  putStrLn "--- Double ---"
  traverse_ rowDouble
    [ "12", "+5", "-0.0", "-0", "3.7", "3.", ".5", "-.5", "1e3", "25e-1", " 5", "5 ", "1 2", "12abc", "12e", "-abc", "12\0", "" ]
  putStrLn "--- Scheme's other numbers ---"
  traverse_ row
    [ "1/2", "7/2", "-7/2", "123456789012345678901/7", "1/0", "1/2e3", "1d2", "1S2", "1f2", "1l2", "1t2", "1#", "12##.#"
    , "1|24", "1.5e2|10", "1+0i", "-3-0i", "+0i", "1@0", "0@1" ]
  traverse_ rowDouble
    [ "1/2", "-7/2", "1/3", "1/10e-5", "1/7e5", "1#/3", "1d2", "1.5|24", "+inf.0", "-INF.0", "+nan.0", "1/0e2", "1+0i", "2.5@0", "1e400" ]
  putStrLn "--- no answer ---"
  traverse_ row [ "+inf.0", "-inf.0", "+nan.0", "1e400", "-1e400", "1/0e2", "1+2i", "+i", "1@1" ]
  traverse_ rowDouble [ "1+2i", "+i", "1@1" ]
