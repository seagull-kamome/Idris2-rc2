module Main

-- Workers that only read their arguments take them borrowed
-- (rc2/doc/borrow-params.md): recursion, loops, calls into each other,
-- shared, unique and frame-built arguments, and boxed literals.

import Data.IORef
import Data.List

data Ty = V Int | Str String | Arr Ty Ty | Con String (List Ty) | Num Double

covering
Eq Ty where
  V a == V b = a == b
  Str a == Str b = a == b
  Arr a b == Arr c d = a == c && b == d
  Con n as == Con m bs = n == m && as == bs
  Num a == Num b = a == b
  _ == _ = False

covering
Ord Ty where
  compare (V a) (V b) = compare a b
  compare (V _) _ = LT
  compare _ (V _) = GT
  compare (Str a) (Str b) = compare a b
  compare (Str _) _ = LT
  compare _ (Str _) = GT
  compare (Arr a b) (Arr c d) = case compare a c of
    EQ => compare b d
    r => r
  compare (Arr _ _) _ = LT
  compare _ (Arr _ _) = GT
  compare (Con n as) (Con m bs) = case compare n m of
    EQ => compare as bs
    r => r
  compare (Con _ _) _ = LT
  compare _ (Con _ _) = GT
  compare (Num a) (Num b) = compare a b

-- Its string is built at run time, so a missing or extra drop shows.
mk : Nat -> Int -> Ty
mk Z n = Str ("leaf" ++ show n)
mk (S k) n = Arr (Con ("c" ++ show n) [mk k n, V n]) (mk k (n + 1))

-- A read-only loop over a list, long enough to need one.
%noinline
allBig : List Integer -> Bool
allBig [] = True
allBig (x :: xs) = if x > 5 then allBig xs else False

-- Two read-only workers that call each other, not in tail position.
mutual
  %noinline
  evens : List String -> String -> Bool
  evens [] _ = True
  evens (x :: xs) k = if odds xs k then x == k else x < k

  %noinline
  odds : List String -> String -> Bool
  odds [] _ = False
  odds (x :: xs) k = if evens xs k then x < k else x == k

record P where
  constructor MkP
  name : String
  ty : Ty

%noinline
samePair : P -> P -> Bool
samePair (MkP a s) (MkP b t) = a == b && s == t

-- The `MkP` built here is only lent: it can live in the frame.
%noinline
probe : String -> Ty -> P -> Int
probe n t p = if samePair (MkP n t) p then 1 else 0

-- The type of a small enum with a payload, compared under `Maybe`.
data K = KInt Int | KPtr | KNone

Eq K where
  KInt a == KInt b = a == b
  KPtr == KPtr = True
  KNone == KNone = True
  _ == _ = False

-- Every round lends a `Just` built in the frame, whose field the C compiler
-- must not take for unread (doc/stack-con.md).
%noinline
allJust : List (Maybe K) -> Maybe K
allJust [] = Nothing
allJust (Nothing :: _) = Nothing
allJust (Just t :: rest) = if all (== Just t) rest then Just t else Nothing

-- Counts the elements equal to `t`, which every round lends again.
covering
count : Ty -> List Ty -> Int -> Int
count t [] acc = acc
count t (x :: xs) acc = count t xs (if t == x then acc + 1 else acc)

-- `compare` tail-calls the one on lists and back, so the two are one merged
-- loop with a Boxed result: not borrowed, and still right.
%noinline
covering
largest : Ty -> List Ty -> Ty
largest t [] = t
largest t (x :: xs) = case compare t x of
  LT => largest x xs
  _ => largest t xs

-- The same comparison through a closure, which owns what it is given.
%noinline
anyBy : (a -> a -> Bool) -> a -> List a -> Bool
anyBy f x [] = False
anyBy f x (y :: ys) = f x y || anyBy f x ys

covering
main : IO ()
main = do
  r <- newIORef (the Int 3)
  n <- readIORef r
  let t = mk 4 n
  let u = mk 4 (n + 1)
  -- shared, the same one twice, and one that dies in the call
  printLn (t == u, t == t, t == mk 4 n, mk 3 n == mk 3 n)
  printLn (compare t u == LT, compare u t == GT, compare t (mk 4 n) == EQ)
  printLn (count t [u, t, mk 4 n, V 1] 0)
  printLn (largest t [V 1, u, mk 2 n] == u, compare (largest u [t]) u == EQ)
  printLn (allBig [cast (n * i) | i <- [2 .. 100000]], allBig [9, cast n])
  let ks = map (\i => "k" ++ show (i `mod` 3)) [1 .. n * 4]
  printLn (evens ks "k1", evens (drop 1 ks) ("k" ++ show (n - 1)))
  let p = MkP ("p" ++ show n) t
  printLn (probe ("p" ++ show n) t p, probe "q" t p, probe p.name u p)
  printLn (samePair p p, samePair p (MkP p.name (mk 4 n)))
  printLn (anyBy (==) t [u, V 2], anyBy (==) t [u, mk 4 n])
  let ofK = \i => Just (KInt (n + i `mod` 1))
  printLn (allJust (map ofK [1 .. n]) == Just (KInt n), allJust [ofK 0, Just KPtr] == Nothing)
  -- literals that are boxed afresh where they are read
  printLn (Num 1.5 == Num (cast n / 2), compare (Num 2.5) (Num (cast n)) == LT)
  printLn (Con "x" [Num 0.25, V 9223372036854775807] == Con "x" [Num 0.25, V n])
  printLn (t == u)
