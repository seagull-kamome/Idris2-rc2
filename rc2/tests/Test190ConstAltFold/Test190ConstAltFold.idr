module Main

import Data.String

-- In a constant-case alt the scrutinee is its constant, so a comparison
-- of it folds; a comparison of a local with itself folds too, but for a
-- Double `==` (NaN), and a Double matching 0.0 may be -0.0.

%noinline
sign : Int -> String
sign n = case n of
  0 => "zero"
  -2 => if n >= 0 then "bad" else "minus two"
  _ => if n == n then (if n < n then "bad" else "other") else "never"

%noinline
dsign : Double -> String
dsign x = case x of
  0.0 => "zero " ++ show (isPrefixOf "-" (show (1.0 / x)))
  2.5 => if x > 1.0 then "big" else "small"
  _ => if x == x then "num" else "nan"

main : IO ()
main = do
  traverse_ (putStrLn . sign) [0, -2, 5]
  traverse_ (putStrLn . dsign) [0.0, -0.0, 2.5, 1.0, 0.0 / 0.0]
