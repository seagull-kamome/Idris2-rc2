module Main

-- Compiler.RC2.Opts.StaticEval (rc2/doc/static-eval.md): a CAF or a call with constant arguments is
-- evaluated at compile time. check.sh looks at which ones were, and at the ones that must stay:
-- one past a bound (a string doubled, an Integer squared, a shift, a long pack) and one that
-- prints. The program prints the same as without the directive.

import Data.List
import Data.String
import System
import System.Info

%cg rc2 staticeval

dbl : Nat -> String -> String
dbl Z s = s
dbl (S k) s = dbl k (s ++ s)

sq : Nat -> Integer -> Integer
sq Z x = x
sq (S k) x = sq k (x * x)

shiftBy : Integer -> Integer
shiftBy n = prim__shl_Integer 1 n

smallStr : String
smallStr = dbl 3 "ab"

table : List Int
table = map (* 2) [1 .. 5]

wordCount : Nat
wordCount = length (words "one two three")

onWindows : Bool
onWindows = os `elem` ["windows", "mingw32", "cygwin32"]

bigStr : String
bigStr = dbl 30 "ab"

bigInt : Integer
bigInt = sq 30 3

shifted : Integer
shifted = shiftBy 100000000

longStr : String
longStr = pack (replicate 15000 'a')

noisy : Nat
noisy = unsafePerformIO (do putStrLn "noisy"; pure 1)

main : IO ()
main = do
  putStrLn smallStr
  printLn table
  printLn wordCount
  printLn onWindows
  printLn (length longStr)
  printLn noisy
  printLn (show (sum table))
  -- Never taken when run without arguments: these only have to be compiled.
  args <- getArgs
  when (length args > 5) $ do
    printLn (shifted > 0)
    printLn (bigInt > 0)
    printLn (length bigStr > 0)
