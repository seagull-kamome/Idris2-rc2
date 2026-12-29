module Main

data Point = P Int Int

move : Point -> Point
move (P x y) =
  let a = (x * 31 + 1) `mod` 1000003
      b = (y * 17 + a) `mod` 1000003
  in P a b

-- One call out of three unpacks the result. The loop can reuse the cell.
walk : Int -> Point -> Int
walk 0 p = case move p of P x y => x + y
walk k p = walk (k - 1) (move (move p))

shift : Point -> Point
shift (P x y) =
  let a = (x * 17 + 1) `mod` 1000003
      b = (y * 31 + a) `mod` 1000003
  in P a b

-- One out of two is enough to keep the struct worker.
half : Int -> Point -> Int
half 0 p = case shift p of P x y => x + y
half k p = half (k - 1) (shift p)

main : IO ()
main = do
  printLn (walk 1000 (P 1 0))
  printLn (half 1000 (P 1 0))
