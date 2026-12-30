module Main

import System

-- The fallback returns the same comparison result that the case inspects.
order : List Int -> List Int -> Ordering
order [] [] = EQ
order [] _ = LT
order _ [] = GT
order (x :: xs) (y :: ys) =
  let r = compare x y in
  case r of
    EQ => order xs ys
    _ => r

count : Int -> List Int -> List Int -> Int -> Int
count 0 _ _ k = k
count i xs ys k =
  let a = case order xs ys of
            LT => 1
            EQ => 2
            GT => 0
      b = case order ys xs of
            LT => 0
            EQ => 2
            GT => 1
  in count (i - 1) ys xs (k + a + b)

main : IO ()
main = do
  args <- getArgs
  let n = case args of
            [_, arg] => cast arg
            _ => 1000
  printLn (count n [1, n, 3] [1, n, 4] 0)
  printLn (order [n] [n], order [] [n], order [n] [])
