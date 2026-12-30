module Main

-- Struct return (rc2/doc/struct-return.md). verify.sh checks which
-- workers return a struct in the dump; the output itself is diffed against
-- refc.

-- Every level cases on the level below and rebuilds the same Either:
-- eligible (a one-field constructor in every tail), and its own
-- recursive call is a site that gains. Every `Right` carries a native
-- `Int`, so the struct holds it unboxed (`Ret1:1=Int`); `step 4 1000`
-- returns values past the small-int cache, which would each need a box.
step : Int -> Int -> Either String Int
step 0 x = if x < 0 then Left "neg" else Right x
step d x = case step (d - 1) (x + 1) of
             Left e => Left e
             Right v => Right (v + 1)

-- A `Nothing` tail is `RCNull` in the IR: accepted, next to `Just`.
-- `describe` and `known` switch on its result straight away (two callers,
-- so it is not inlined), so it keeps a worker.
lookupAge : String -> List (String, Int) -> Maybe Int
lookupAge _ [] = Nothing
lookupAge k ((n, a) :: rest) = if k == n then Just a else lookupAge k rest

describe : String -> List (String, Int) -> String
describe k xs = case lookupAge k xs of
                  Nothing => k ++ ": unknown"
                  Just a => k ++ ": " ++ show a

known : String -> List (String, Int) -> Bool
known k xs = case lookupAge k xs of
               Nothing => False
               Just _ => True

-- Eligible, but only ever called as `map`'s argument, i.e. as a closure
-- (twice, so it is not inlined): no caller gains, so it keeps no worker.
halfOf : Int -> Maybe Int
halfOf x = if mod x 2 == 0 then Just (div x 2) else Nothing

-- A two-field constructor in every tail, switched on by its own
-- recursive call: both fields Boxed (`Ret2`).
halves : List Int -> (List Int, List Int)
halves [] = ([], [])
halves (x :: xs) = let (l, r) = halves xs in (x :: r, l)

-- Both fields native Ints (`Ret2:1=Int,Int`: `MkPair` is tag 1).
qr : Int -> Int -> Int -> (Int, Int)
qr q a b = if a < b then (q, a) else qr (q + 1) (a - b) b

quotient : Int -> Int -> Int
quotient a b = case qr 0 a b of (q, _) => q

remainder : Int -> Int -> Int
remainder a b = case qr 0 a b of (_, r) => r

data Shape = Dot | Seg Int Int | Tri Int Int Int

-- Two fields wide by itself, but `shapeOf` tail-calls it and returns
-- a three-field `Tri` too: both share one three-field struct
-- (`Ret3:1=Int,Int,Boxed:2=Int,Int,Int`), `Seg`'s third field unused.
segOf : Int -> Shape
segOf n = if n > 10 then segOf (n - 10) else if n < 0 then Dot else Seg n (n * 2)

shapeOf : Int -> Shape
shapeOf n = if n > 100 then Tri n (n + 1) (n + 2) else segOf n

measure : Int -> Int
measure n = case shapeOf n of
              Dot => 0
              Seg a b => a * b
              Tri a b c => a + b + c

segLength : Int -> Int
segLength n = case segOf n of
                Seg a b => b - a
                _ => -1

measureTwice : Int -> Int
measureTwice n = case shapeOf n of
                   Tri a _ c => c - a
                   _ => measure (n + 1)

-- Mutually tail-recursive: `MutualLoop` merges the pair and `Loop` turns
-- the calls between them into `goto`s, yet the exits are still
-- constructors, so the merged function returns a struct like any other
-- (`--directive nomutualstruct` keeps it a cell). Two callers, so
-- neither the pair nor its users are inlined.
mutual
  seekEven : Int -> List Int -> Maybe Int
  seekEven _ [] = Nothing
  seekEven n (x :: xs) = if mod x 2 == 0 then Just (x + n) else seekOdd (n + 1) xs

  seekOdd : Int -> List Int -> Maybe Int
  seekOdd _ [] = Nothing
  seekOdd n (x :: xs) = if mod x 2 /= 0 then seekEven (n + 1) xs else Just (x * 100 + n)

firstEven : List Int -> String
firstEven xs = case seekEven 0 xs of
                 Nothing => "none"
                 Just v => "found " ++ show v

hasEven : List Int -> Bool
hasEven xs = case seekOdd 0 xs of
               Nothing => False
               Just _ => True

-- Mutual recursion that is no tail loop (the calls are not in tail
-- position, so `MutualLoop` leaves the pair alone): each level cases on
-- the other function's pair.
mutual
  splitA : List Int -> (List Int, List Int)
  splitA [] = ([], [])
  splitA (x :: xs) = case splitB xs of (l, r) => (x :: l, r)

  splitB : List Int -> (List Int, List Int)
  splitB [] = ([], [])
  splitB (x :: xs) = case splitA xs of (l, r) => (l, x :: r)

-- A three-way mutual loop with a small record at its exits.
data Acc = MkAcc Int Int

mutual
  runA : Int -> Int -> Int -> Acc
  runA 0 s c = MkAcc s c
  runA n s c = runB (n - 1) (s + n) (c + 1)

  runB : Int -> Int -> Int -> Acc
  runB 0 s c = MkAcc c s
  runB n s c = runC (n - 1) (mod (s * 2) 1000003) c

  runC : Int -> Int -> Int -> Acc
  runC n s c = runA n (s + 1) c

sumAcc : Int -> Int
sumAcc n = case runA n 0 0 of MkAcc a b => a * 3 + b

diffAcc : Int -> Int
diffAcc n = case runB n 1 1 of MkAcc a b => a - b

-- One holds a boxed Int. Two holds two native Ints. Both arms of
-- rounds pass their fields to the same worker's native parameters.
data Result = One Int | Two Int Int

advance : Int -> Int -> Int -> Result
advance n x y =
  if n > 1 then Two (x + y) (x - y)
  else if x > 10 then Two x y else One (x * y)

rounds : Int -> Int -> Result
rounds n x =
  if n <= 0 then One x
  else case rounds (n - 1) x of
         One a => advance n a (a + 1)
         Two a b => advance n a b

valueOf : Result -> Int
valueOf (One x) = x
valueOf (Two x y) = x + y

main : IO ()
main = do
  printLn (step 3 10)
  printLn (step 2 (-5))
  printLn (step 4 1000)
  putStrLn (describe "b" [("a", 1), ("b", 2)])
  putStrLn (describe "z" [("a", 1)])
  printLn (known "a" [("a", 1)])
  printLn (map halfOf [1, 2, 3, 4])
  printLn (map halfOf [10, 11])
  printLn (halves [1, 2, 3, 4, 5])
  printLn (quotient 17 5, remainder 17 5, quotient 3 7, remainder 3 7)
  printLn (map measure [-3, 4, 25, 250])
  printLn (map segLength [-1, 7, 33])
  printLn (measureTwice 5, measureTwice 500)
  printLn (firstEven [1, 3, 5, 8, 9], firstEven [1, 3], firstEven [])
  printLn (hasEven [1, 3, 4], hasEven [2], hasEven [1, 3])
  printLn (splitA [1, 2, 3, 4, 5, 6, 7], splitB [1, 2, 3])
  printLn (map sumAcc [0, 1, 7, 100], map diffAcc [0, 1, 6, 100000])
  printLn (valueOf (rounds 3 3), valueOf (rounds 1 12))
