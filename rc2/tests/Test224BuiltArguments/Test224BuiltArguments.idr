module Main

import Data.List
import System
import Debug.Trace

%default covering

data Key = Cell Integer Integer | Plain String

%noinline
offset : Key -> Maybe Integer
offset (Cell b o) = if b == 7 then Just (mod o 100) else Nothing
offset (Plain _) = Nothing

-- Each step compares with a `Just` that nothing else reads.
%noinline
hits : Integer -> List Key -> Nat
hits j ks = count (\k => offset k == Just j) ks

-- The comparison is used elsewhere too, so it has several calls.
%noinline
none : List Key -> Nat
none ks = count (\k => offset k == Nothing) ks

data Shape = Dot | Line Integer | Box Integer Integer

-- Small, and the constructor of its argument decides everything.
area : Shape -> Integer
area Dot = 0
area (Line _) = 1
area (Box a b) = a * b

%noinline
areas : Integer -> Integer
areas n = area (Box n (n + 1)) + area (Line n) + area (if n > 3 then Dot else Box n n)

-- The argument is also returned as a whole, so its constructor is made once.
orElse : Maybe Integer -> Maybe Integer -> Maybe Integer
orElse Nothing d = d
orElse x _ = x

%noinline
kept : Integer -> List (Maybe Integer)
kept n = [orElse (Just (trace "field" (n + 1))) Nothing, orElse Nothing (Just n), orElse (offset (Cell 7 n)) (Just 0)]

-- A field does its work once, also where the taken arm drops it.
first : (Integer, Integer) -> Integer
first (a, _) = a

%noinline
effects : Integer -> Integer
effects n = first (trace "one" n, n + 1) + first (n * 2, trace "two" n)

main : IO ()
main = do
  args <- getArgs
  let n = cast {to = Integer} (length args) + 10
  let ks = concatMap (\i => [Cell 7 i, Cell i 7, Plain (show i)]) [1 .. n]
  printLn (map (\j => hits j ks) [0 .. 5], hits 7 ks, none ks)
  printLn (map areas [1 .. 6])
  printLn (kept n)
  printLn (effects n)
