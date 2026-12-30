module Main

import Data.IORef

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

-- The boxed call repeats. Only the exit unpacks the result.
half : Int -> Point -> Int
half 0 p = case shift p of P x y => x + y
half k p = half (k - 1) (shift p)

totalPoint : Point -> Int
totalPoint (P x y) = x + y

mix : Point -> Point
mix (P x y) =
  let a = (x * 23 + 1) `mod` 1000003
      b = (y * 39 + a) `mod` 1000003
  in P a b

-- Both calls repeat. Exactly half the results are unpacked.
balanced : Int -> Point -> Int
balanced 0 p = totalPoint p
balanced k p = case mix (mix p) of P x y => balanced (k - 1) (P y (x + 1))

turn : Point -> Point
turn (P x y) =
  let a = (x * 25 + 1) `mod` 1000003
      b = (y * 37 + a) `mod` 1000003
  in P a b

-- Three boxed calls set up the loop. Its one unpack runs every iteration.
hotLoop : Int -> Point -> Int
hotLoop 0 p = totalPoint p
hotLoop k p = case turn p of P x y => hotLoop (k - 1) (P y (x + 1))

start : Int -> Point -> Int
start k p = hotLoop k (turn (turn (turn p)))

before : Point -> Point
before (P x y) =
  let a = (x * 27 + 1) `mod` 1000003
      b = (y * 35 + a) `mod` 1000003
  in P a b

after : Point -> Point
after (P x y) =
  let a = (x * 29 + 1) `mod` 1000003
      b = (y * 33 + a) `mod` 1000003
  in P a b

-- Both sides of a non-tail self-call run once per level.
recur : Int -> Point -> Int
recur 0 p = totalPoint p
recur k p =
  let v = totalPoint (before p)
      r = recur (k - 1) (P v k)
  in r + totalPoint (after p)

begin : Int -> Point -> Int
begin k p =
  recur k (before (before (before (after (after (after p))))))

main : IO ()
main = do
  printLn (walk 1000 (P 1 0))
  printLn (half 1000 (P 1 0))
  printLn (balanced 1000 (P 1 0))
  -- A literal Point lets early inlining remove the boxed setup calls.
  -- Read it through an IORef so struct-return analysis still sees them.
  ref <- newIORef (P 1 0)
  seed <- readIORef ref
  printLn (start 1000 seed)
  printLn (begin 1000 seed)
