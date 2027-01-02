module Test169Strings.SubstrRange

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- strSubstr with a start or a length outside the String gives what the type
-- checker computes, which is what Chez gives: a negative one is 0. rc2 gave ""
-- for every negative start. Chez prints the saved output too.

import Data.String
import Decidable.Equality

-- The type checker works these out itself; the program prints the same.
proofs : ( strSubstr (-1) 3 "hello" = "hel", strSubstr (-1) 9 "aあé" = "aあé"
         , strSubstr 1 (-1) "hello" = "", strSubstr 9 3 "hello" = "" )
proofs = (Refl, Refl, Refl, Refl)

-- For a start that turns out to be -1 the type checker knows the answer, so it
-- accepts that the last clause can't happen. The program used to get there.
answer : (start : Int) -> start = -1 -> Dec (strSubstr start 3 "hello" = "hel") -> String
answer _ _ (Yes _) = "hel, as the type checker says"
answer _ prf (No contra) = void (contra (rewrite prf in Refl))

known : Int -> String
known start = case decEq start (-1) of
  Yes prf => answer start prf (decEq (strSubstr start 3 "hello") "hel")
  No _ => "another start"

intMin, intMax : Int
intMin = -9223372036854775808
intMax = 9223372036854775807

-- The lists keep the operands for the run time.
table : String -> List Int -> List Int -> IO ()
table s starts lens = for_ starts $ \start =>
  putStrLn (show start ++ ": " ++ unwords (map (\len => show (strSubstr start len s)) lens))

export
run : IO ()
run = do
  printLn [strSubstr (-1) 3 "hello", strSubstr (-1) 9 "aあé", strSubstr 1 (-1) "hello", strSubstr 9 3 "hello"]
  printLn (map known [-1, 0])
  for_ ["hello", "aあé😀z", "x\0yz", ""] $ \s => do
    printLn s
    table s [intMin, -5, -1, 0, 1, 4, 5, intMax] [intMin, -1, 0, 1, 3, 5, intMax]
  -- Long enough for the result to share the String (string-positions.md).
  for_ ["0123456789", "aあé😀z"] $ \piece => do
    let long = concat (replicate 300 piece)
    printLn (map (\len => strSubstr (-7) len long == substr 0 (cast len) long) [3, 1100, intMax])
    printLn (strSubstr intMin intMax long == long, strLength (strSubstr (-7) 1100 long), strSubstr 2 (-7) long)
