module Main

import System

-- rc2/doc/join-points.md: tails written out twice become jumps to one
-- join point. In `walk` the copies end in the recursive call, which Loop
-- makes a `continue`, so the join point is inside the loop; `finish` has
-- no loop. `acc` and `m` are native Ints passed as native parameters.
-- The copies are not whole alternatives of one `case` (`CmpMerge` folds those into
-- the default, or into one `0 | 2 ->` alternative): in `walk` and `finish` one copy is
-- the branch of a comparison inside another alternative.
-- In `pick`, the last alternative does not read `d`, so `Sink` copies its `let` into each
-- of the others: two join points at one place then bind the same local.

%noinline
walk : Int -> Int -> Int -> Int
walk 0 _ acc = acc
walk n m acc = case mod n 3 of
  0 => if acc > 1000000000 then acc else walk (n - 1) (m + 1) (acc + n * m + 3 * (m - n) + 7 * (n + m) - (acc `div` 7))
  1 => walk (n - 1) m (acc + 1)
  2 => walk (n - 1) (m + 1) (acc + n * m + 3 * (m - n) + 7 * (n + m) - (acc `div` 7))
  _ => walk (n - 1) m (acc + 2)

%noinline
finish : Int -> Int -> String
finish a b = case compare a b of
  LT => "r" ++ show (a - b)
  EQ => "e" ++ show a
  GT => if a > 1000000 then "huge" else "r" ++ show (a - b)

%noinline
pick : Int -> Int -> Int -> String -> String
pick m a b s =
  let d : Integer = cast s
  in case m of
       0 => show (d + 1) ++ "+" ++ show (a + b) ++ "+" ++ show d
       1 => "<" ++ show (a - b) ++ "-" ++ show (d * d)
       2 => if b > 1000 then "big" else show (d + 1) ++ "+" ++ show (a + b) ++ "+" ++ show d
       3 => if b > 2000 then "BIG" else "<" ++ show (a - b) ++ "-" ++ show (d * d)
       _ => "none"

main : IO ()
main = do
  k <- cast . length <$> getArgs
  printLn (walk (20 * k) (3 * k) (k - 1))
  traverse_ (\(a, b) => putStrLn (finish (a * k) (b * k))) [(1, 2), (2, 2), (5, 3)]
  traverse_ (\m => putStrLn (pick (m * k) (7 * k) (3 * k) (show (k + 40)))) [0, 1, 2, 3, 4]
