module Test113DeepRecursion.TrmcNested

import Data.List
import Data.SnocList

-- TRMC (rc2/doc/trmc.md, "Eligibility"): the hole is in a cell that the
-- tail constructor holds, and pure work follows the recursive call. Each
-- builder goes a million deep, which overflows the C stack unless it
-- becomes a loop.

data Chain = End | Pair Int (Maybe Chain) | Wrap (List Chain) Chain

twice : List Int -> List Int
twice [] = []
twice (x :: xs) = x :: x + 1 :: twice xs

-- The hole is two cells down on one path and three on the other.
stretch : List Int -> List Int
stretch [] = []
stretch (x :: xs) = if x `mod` 2 == 0 then x :: 0 :: stretch xs else x :: 1 :: 2 :: stretch xs

-- The cell with the hole is a field of another type.
chain : Int -> Chain
chain 0 = End
chain n = if n `mod` 3 == 0 then Pair n (Just (chain (n - 1))) else Wrap [chain 0] (Pair n (Just (chain (n - 1))))

sumChain : Int -> Chain -> Int
sumChain acc End = acc
sumChain acc (Pair n Nothing) = acc + n
sumChain acc (Pair n (Just c)) = sumChain (acc + n) c
sumChain acc (Wrap cs c) = sumChain (acc + cast (length cs)) c

collatz : Int -> Int -> Int
collatz steps 1 = steps
collatz steps n = if steps > 20 then steps else collatz (steps + 1) (if n `mod` 2 == 0 then n `div` 2 else 3 * n + 1)

-- The recursive call is the first field, so the call and the `if` for the
-- second one are evaluated after it.
steps : SnocList Int -> SnocList Int
steps [<] = [<]
steps (xs :< x) = steps xs :< (if x > 5 then collatz 0 x else x)

-- The last call evaluated is `collatz`, which leads nowhere: the recursive
-- one before it is the hole.
allSteps : SnocList Int -> SnocList Int
allSteps [<] = [<]
allSteps (xs :< x) = allSteps xs :< collatz 0 x

fromTo : SnocList Int -> Int -> Int -> SnocList Int
fromTo acc i n = if i > n then acc else fromTo (acc :< i) (i + 1) n

sumSnoc : Int -> SnocList Int -> Int
sumSnoc acc [<] = acc
sumSnoc acc (xs :< x) = sumSnoc (acc + x) xs

sum' : Int -> List Int -> Int
sum' acc [] = acc
sum' acc (x :: xs) = sum' (acc + x) xs

-- Work with an effect after the recursive call has to stay after it: these
-- print the elements from the last one to the first.
backwards : List Int -> IO (List Int)
backwards [] = pure []
backwards (x :: xs) = do
  rest <- backwards xs
  printLn x
  pure (x * 10 :: rest)

noisy : Int -> Int
noisy x = unsafePerformIO (do putStrLn ("noisy " ++ show x); pure (x + 1))

backwards' : SnocList Int -> SnocList Int
backwards' [<] = [<]
backwards' (xs :< x) = backwards' xs :< noisy x

export
run : IO ()
run = do
  let big = 1000000
  let xs = [1 .. big]
  printLn (sum' 0 (twice xs), sum' 0 (stretch xs))
  printLn (stretch [1, 2, 3], twice [7, 8])
  printLn (sumChain 0 (chain big))
  printLn (sumSnoc 0 (steps (fromTo [<] 1 big)), asList (steps [< 1, 5, 6, 27]))
  printLn (sumSnoc 0 (allSteps (fromTo [<] 1 big)))
  printLn (length (intersperse 0 xs), intersperse 0 [1, 2, 3])
  ys <- backwards [1, 2, 3]
  printLn ys
  printLn (asList (backwards' [< 1, 2, 3]))
