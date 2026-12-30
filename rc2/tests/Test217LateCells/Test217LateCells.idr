module Main

import Debug.Trace

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- A `let` of a constructor, a closure or a delayed value that only some arms of
-- the branch that follows it read is made in those arms, before ownership is
-- assigned (doc/branch-sinking.md, "Before ownership"). `applySink` runs after
-- `annotate`, where an operand has already had its last use and a cell may have
-- claimed another for reuse; either stops it.
--
-- `found` steps through a list, looking into the pair it makes at every step and
-- handing that pair on only where the search ends. `chosen` builds a closure one
-- branch needs. `delayed` skips forcing the lazy sum on the empty list.
-- `worked` and `inner` leave one arm without the pair, and its fields still do
-- their work in order. `both` reads the pair in every arm, so it stays in front,
-- made once.
--
-- Each function reads its argument from `main`'s input rather than from a literal,
-- so that no arm of the whole program folds away (as in Test202). `check.sh`
-- compares the shape of these definitions with `--directive nosink`.

%foreign "C:idris2rc2_test217_feed,libc,Test217LateCells.h"
prim__feed : PrimIO Int

%noinline
found : Int -> Nat -> List Int -> Maybe (Nat, Int)
found n i [] = Nothing
found n i (x :: xs) =
  let p = (i, x) in
  case p of (_, y) => if y > n then Just p else found n (S i) xs

%noinline
chosen : Int -> Int -> List (Int -> Int) -> List (Int -> Int)
chosen k n fs =
  let f = \x => x * k + n in
  if n > 3 then f :: fs else fs

%noinline
delayed : Integer -> List Integer -> Integer
delayed n xs =
  let d : Lazy Integer = sum xs * n in
  case xs of
    [] => n
    [x] => x + d
    _ => d * 2

-- Both arms need the pair, so it is made once, in front.
%noinline
both : Int -> Int -> List (Int, Int) -> List (Int, Int)
both a b ps = let p = (a, b) in if a > b then p :: ps else ps ++ [p]

-- The fields do their work, once and in this order, on the paths without the
-- pair too.
%noinline
worked : Int -> Maybe (Int, Int)
worked n =
  let p = (trace "first" (n * 2), trace "second" (n + 1)) in
  if n > 10 then Just p else Nothing

%noinline
inner : Int -> List Int -> List (Int, List Int)
inner n xs =
  let p = (n, xs) in
  case xs of
    [] => []
    (x :: ys) => if x == n then [p, p] else if x > n then [(x, ys)] else [p]

export
run : IO ()
run = do
  _ <- primIO prim__feed
  s <- getLine
  let n = cast (length s)
      xs = map (* 3) [1 .. n]
  printLn (found 7 0 xs, found 100 0 xs, found 0 5 xs)
  printLn (map (\f => f n) (chosen 2 n []), map (\f => f n) (chosen 2 1 []), sum xs)
  let none = if n > 0 then [] else [1]
      one = if n > 0 then [9] else []
  printLn (delayed 2 none, delayed 2 one, delayed 2 (map cast xs))
  printLn (both n 2 [(1, 1)], both 2 n [(1, 1)])
  printLn (worked n, worked (n * 3))
  printLn (inner 3 xs, inner 2 xs, inner 9 xs, inner 1 [])

main : IO ()
main = run
