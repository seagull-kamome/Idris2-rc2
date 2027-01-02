module Main

-- Reusing the result of outer should reuse the work done before its lambda.
%noinline
mk : Int -> Int -> (Int -> Int)
mk n k = let t = go n 0 in \y => t + y + k
  where
    go : Int -> Int -> Int
    go 0 acc = acc
    go i acc = go (i - 1) ((acc * 31 + i) `mod` 1000003)

%noinline
outer : Int -> (Int -> Int)
outer n = let h = mk n 1 in \y => h (y + 1)

%noinline
useMany : (Int -> Int) -> List Int -> Int
useMany g [] = 0
useMany g (x :: xs) = g x + useMany g xs

main : IO ()
main = do
  let n = cast {to=Int} "1000"
  printLn (useMany (outer n) [1 .. 5])
  printLn (useMany (outer (n + 1)) [1 .. 5])
