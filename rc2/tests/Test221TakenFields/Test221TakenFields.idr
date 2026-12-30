module Main

import Debug.Trace
import Data.String

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- See rc2/doc/inlining.md, "Taking fields at a case". A reader of an
-- orderBy call can use just the selected fields. The two arguments
-- still run in order, even if the first field is unused. The outer
-- sortedBy case in readNested can leave a let-bound order behind.
--
-- A constant record with a lazy field keeps its result for every
-- reader: `table`'s `sumTo 1000` is computed once here, however many
-- of `firstOf`/`secondOf` ask for it. idris2-chez and refc give the
-- constant to every reader instead and compute it four times, so the
-- one `computed` line below is rc2's own output -- the test is in
-- NO_REFC_DIFF_TESTS for exactly that divergence, and check.sh
-- re-counts it.

%foreign "C:idris2rc2_test221_feed,libc,Test221TakenFields.h"
prim__feed : PrimIO Int

-- Nine fields: more than a C struct holds, so the record is one heap
-- cell at every `case` on it, and the pass can take its fields.
record Order a where
  constructor MkOrder
  same : a -> a -> Bool
  cmp : a -> a -> Ordering
  below, above, upTo, from : a -> a -> Bool
  least, most, worst : a -> a -> a

-- Seven closures over two of the arguments: what making a dictionary
-- of an interface from other dictionaries does.
orderBy : (a -> a -> Bool) -> (a -> a -> Ordering) -> Order a
orderBy same cmp = MkOrder same cmp
  (\x, y => cmp x y == LT) (\x, y => cmp x y == GT)
  (\x, y => cmp x y /= GT) (\x, y => cmp x y /= LT)
  (\x, y => if cmp x y == GT then y else x)
  (\x, y => if same x y then x else if cmp x y == LT then y else x)
  (\x, y => if same x y then y else if cmp x y == GT then y else x)

-- A record in a record, whose two fields are both values.
record Sorted a where
  constructor MkSorted
  order : Order a
  name : String

sortedBy : String -> Order a -> Sorted a
sortedBy name order = MkSorted order name

%noinline
sameNumber : Int32 -> Int32 -> Bool
sameNumber x y = x == y

%noinline
compareNumbers : Int32 -> Int32 -> Ordering
compareNumbers x y = compare (x `mod` 1000) (y `mod` 1000)

-- One field. The dictionary's fields' closures capture `m`, a run-time
-- value, so the record is built at run time, per call.
%noinline
readCmp : Int32 -> Int32 -> Int32 -> Ordering
readCmp m x y =
  (orderBy (trace "first argument" (\a, b => sameNumber (a + m) b))
           (trace "second argument" (\a, b => compareNumbers (a + m) (b + m)))).cmp x y

-- One field twice, two fields at once, at a `case` with no default.
%noinline
readMany : Int32 -> Int32 -> Int32 -> Int32 -> Bool
readMany m x y z = case orderBy (\a, b => sameNumber (a + m) b)
                                (\a, b => compareNumbers (a + m) (b + m)) of
  MkOrder _ _ below _ upTo _ _ most _ => below x y && upTo y z && most x z == z

-- A field of a record in a record; the name of the outer one is not read.
%noinline
readNested : Int32 -> Int32 -> Int32 -> Bool
readNested m x y =
  (sortedBy "order" (orderBy (\a, b => sameNumber (a + m) b)
                             (\a, b => compareNumbers (a + m) (b + m)))).order.from x y

-- A field whose closure captures what the recursion computes.
%noinline
readNearest : Int32 -> List Int32 -> Int32
readNearest at [] = at
readNearest at (x :: xs) =
  let far : Int32 -> Int32
      far y = if y > at then y - at else at - y
  in (orderBy (\a, b => far a == far b)
              (\a, b => compare (far a) (far b))).least x (readNearest at xs)

-- The whole record is still built where it is passed on.
%noinline
countUpTo : Order Int32 -> Int32 -> List Int32 -> Nat
countUpTo o x ys = length (filter (o.upTo x) ys)

-- A constant record with a lazy field keeps its result for every reader.
record Table where
  constructor MkTable
  whole : Lazy Integer
  scale : Integer -> Integer

%noinline
sumTo : Integer -> Integer
sumTo n = trace "computed" (if n <= 0 then 0 else n * (n + 1) `div` 2)

table : Table
table = MkTable (sumTo 1000) (* 2)

%noinline
firstOf : Integer -> Integer
firstOf x = x + table.whole

%noinline
secondOf : Integer -> Integer
secondOf x = table.scale (x * table.whole)

main : IO ()
main = do
  _ <- primIO prim__feed
  n <- cast {to = Int32} . trim <$> getLine
  let m = n `mod` 7
  printLn (readCmp m 7 3, readCmp m 3 7, readCmp m 4 4)
  printLn (readMany m 1 5 3, readMany m 5 1 3, readMany m 3 3 9)
  printLn (readNested m 7 3, readNested m 3 7)
  printLn (readNearest n [n + 1, n + 3, n + 2])
  printLn (countUpTo (orderBy sameNumber compareNumbers) 4 [1 .. 9])
  printLn (firstOf 2, secondOf 2, firstOf (secondOf 2))
