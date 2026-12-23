module Main

import System
import System.Info

-- Compiler.RC2.Opts.NamedFold (rc2/doc/named-fold.md): the constants the inlining exposes are folded
-- on the named case trees. check.sh looks at the CAFs in the named dump: the ones folded to a
-- value, the ones that must stay, and the same program with `noconstfold`.

-- Folded: a `case` on the `==String` of two literals, once `Eq String` is inlined.
backend : String
backend = if codegen == "rc2" then "native" else "other"

-- Folded: operations on literals.
arith : Int
arith = 3 * 4 + 1

-- Folded: a `let` of a literal, then the operation on it.
twice : Int
twice = let x : Int
            x = 21
         in x * 2

-- Folded: a `case` on a constructor of literals.
known : Int
known = orZero (Just 7) + 1
  where
    orZero : Maybe Int -> Int
    orZero (Just x) = x
    orZero Nothing = 0

-- Kept: an operation on a `Double` (ConstFold's exclusion).
half : Double
half = 1.5 * 2.0

-- Kept: an Integer past 2^256 (2^200 squared), once `square` is inlined. Upstream folds an
-- operation on literals it sees, so the operands only meet in the inlining.
square : Integer -> Integer
square x = x * x

bigInt : Integer
bigInt = square 1606938044258990275541962092341162602522202993782792835301376

-- Folded: two string literals appended, once `dbl` is inlined.
dbl : String -> String
dbl s = s ++ s

twoCopies : String
twoCopies = dbl "abc"

-- Kept past 4,096 characters: 2^13 of them.
longStr : String
longStr = dbl (dbl (dbl (dbl (dbl (dbl (dbl (dbl (dbl (dbl (dbl (dbl (dbl "x"))))))))))))

-- Kept: the number of arguments is only known when it runs.
runtime : IO Int
runtime = do
  args <- getArgs
  pure (cast (length args) * 10)

main : IO ()
main = do
  putStrLn backend
  printLn arith
  printLn twice
  printLn known
  printLn half
  printLn bigInt
  putStrLn twoCopies
  printLn (length longStr)
  printLn !runtime
