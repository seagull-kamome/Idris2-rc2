module Test113DeepRecursion.TrmcWrapped

-- Tail recursion modulo constructor through a wrapper (rc2/doc/trmc.md,
-- "Through a wrapper"): the recursive result comes back in a `Right`, a `Just`
-- or a pair. Each shape runs a million deep.

import Data.List

sum' : Int -> List Int -> Int
sum' acc [] = acc
sum' acc (x :: xs) = sum' (acc + x) xs

%noinline
checked : List Int -> Either String (List Int)
checked [] = Right []
checked (x :: xs) =
  if x < 0 then Left ("negative " ++ show x) else do
    ys <- checked xs
    Right (x + 1 :: ys)

%noinline
pairUp : List Int -> Maybe (List (Int, Int))
pairUp [] = Just []
pairUp [x] = Nothing
pairUp (x :: y :: xs) = case pairUp xs of
  Nothing => Nothing
  Just ps => Just ((x, y) :: ps)

-- Two cells per element, and a tail that is another function's result.
%noinline
stretch : Int -> List Int -> Maybe (List Int)
stretch n [] = if n > 0 then stretch' n else Just []
  where
    %noinline
    stretch' : Int -> Maybe (List Int)
    stretch' 13 = Nothing
    stretch' n = Just [n, n]
stretch n (x :: xs) = do
  ys <- stretch n xs
  pure (x :: 0 :: ys)

-- A chain for each field, in either branch.
%noinline
parted : List Int -> (List Int, List Int)
parted [] = ([], [])
parted (x :: xs) =
  let (a, b) = parted xs in if mod x 3 == 0 then (x :: a, b) else (a, x * 2 :: b)

-- One field is chained, another only handed on, and one of the wrapper's
-- other constructors has no field.
data Parse : Type where
  Done : List Int -> (rest : List Int) -> Parse
  Empty : Parse
  Bad : Int -> Parse

%noinline
upTo : Int -> List Int -> Parse
upTo k [] = Empty
upTo k (x :: xs) =
  if x < 0 then Bad x
  else if x == k then Done [] xs
  else case upTo k xs of
    Done ys rest => Done (x :: ys) rest
    Empty => Empty
    Bad e => Bad e

showParse : Parse -> String
showParse (Done ys rest) = "done " ++ show (sum' 0 ys) ++ " " ++ show (length ys) ++ " " ++ show (length rest)
showParse Empty = "empty"
showParse (Bad e) = "bad " ++ show e

-- What follows the recursive call is not run when the recursion fails, so it
-- must not run before it: this divides by zero.
%noinline
shares : List Int -> Either String (List Int)
shares [] = Left "no end"
shares [x] = if x == 1 then Right [] else Left "bad end"
shares (x :: xs) = do
  ys <- shares xs
  Right (100 `div` x :: ys)

covering
forever : Int -> Int
forever x = if x == 0 then forever x else x

covering %noinline
guarded : List Int -> Maybe (List Int)
guarded [] = Nothing
guarded [x] = if x == 1 then Just [] else Nothing
guarded (x :: xs) = do
  ys <- guarded xs
  Just (forever x :: ys)

-- The error is changed on the way out, so this one stays a recursion.
%noinline
located : Int -> List Int -> Either String (List Int)
located n [] = Right []
located n (x :: xs) = if x < 0 then Left "here" else case located (n + 1) xs of
  Left e => Left (show n ++ "." ++ e)
  Right ys => Right (x :: ys)

export covering
run : IO ()
run = do
  let big = 1000000
  let xs = [1 .. big]
  printLn (map (sum' 0) (checked xs), map (sum' 0) (checked (xs ++ [-1])))
  printLn (checked [1, 2, 3], checked [1, -2, -3], checked [])
  printLn (map (sum' 0 . map fst) (pairUp xs), map length (pairUp (0 :: xs)), pairUp [1, 2, 3, 4])
  printLn (map (sum' 0) (stretch 0 xs), map (sum' 0) (stretch 5 xs), map (sum' 0) (stretch 13 xs), stretch 2 [7])
  let (a, b) = parted xs
  printLn (sum' 0 a, sum' 0 b, parted [1, 2, 3, 4, 5, 6])
  let (a, b) = partition (> 10) xs
  printLn (sum' 0 a, sum' 0 b)
  let (a, b) = unzip (map (\x => (x, x + 1)) xs)
  printLn (sum' 0 a, sum' 0 b)
  let (a, b) = span (< 900000) xs
  printLn (sum' 0 a, sum' 0 b)
  putStrLn (showParse (upTo 999990 xs))
  putStrLn (showParse (upTo 0 xs))
  putStrLn (showParse (upTo 0 (xs ++ [-4])))
  printLn (shares [5, 0, 2], shares [5, 20, 1], shares [0])
  printLn (guarded [5, 0, 2], guarded [5, 20, 1])
  printLn (located 0 [1, 2, -3], located 0 [1, 2, 3])
