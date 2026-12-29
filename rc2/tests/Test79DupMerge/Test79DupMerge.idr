module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Merged regression suite for Compiler.RC2.Opts.DupMerge -- three formerly
-- separate tests, one per structural property the pass has to get
-- right. Each section below keeps its own original doc comment
-- verbatim; `main` runs all three in order and the saved .expected is
-- their concatenation.
--
--   * straight-line  (was Test79DupMergeStraightLine)
--   * branch boundary (was Test80DupMergeBranchBoundary)
--   * RLet scope      (was Test81DupMergeLetScope)
--   * dup/drop cancellation (`cancelDupDrop`)
--   * unused constructor fields (`DeadVars`, Section 7)

import Data.IORef
import Data.List
import System

-- ============================================================
-- Section 1: straight-line region (was Test79DupMergeStraightLine)
-- ============================================================
-- `s` is used three times in a row inside one straight-line region (no
-- intervening branch/loop) -- two borrows (the first two `putStrLn`
-- calls) plus one final move (the last `putStrLn` call). `annotate`
-- (Phase 2) would otherwise insert two individual `RDup s 0` nodes
-- ahead of the first two calls; DupMerge should collapse both into a
-- single `RDup s 1` (i.e. one `idris2rc2_dup_n(v, 2)` call,
-- incrementing by 2 in one shot) ahead of the first use, with the
-- second occurrence spliced out entirely.
--
-- Confirmed by hand via `--directive dumprcexpr`: the dump shows one
-- `RDup` for `s` with `extra=1` (not two separate `RDup ... 0` nodes),
-- and the generated `.c` has exactly one `idris2rc2_dup_n(v..., 2)`
-- call for the local holding `s`, no separate `idris2rc2_dup` calls for
-- it at all.

useThrice : String -> IO ()
useThrice s = do
  putStrLn s
  putStrLn s
  putStrLn s

-- ============================================================
-- Section 2: branch-boundary safety (was Test80DupMergeBranchBoundary)
-- ============================================================
-- `s` is used three times in a row on the `True` arm only, with an
-- unrelated `False` arm that never even reads `s` (just drops it).
-- DupMerge must merge the `True` arm's own three uses of `s` into one
-- batched `RDup` WITHIN that arm alone -- collectDupCounts is run
-- separately per region (RConCase/RCmpCase/etc. alt bodies are each
-- their own fresh region, see DupMerge.idr's own module note), so the
-- `False` arm's own handling of `s` (an ordinary `RDrop`, since `s` is
-- unused there) must stay completely untouched: merging across the
-- branch would over-count `s`'s refcount on whichever arm is NOT taken
-- at runtime, a permanent leak.
--
-- Confirmed by hand via `--directive dumprcexpr`: the `True` alt's own
-- three uses of `s` collapse into one `RDup s 1` inside that alt only;
-- the `False` alt still shows its own plain `RDrop [s, ...]`, entirely
-- unaffected by the other alt's own count.

maybeThrice : Bool -> String -> IO ()
maybeThrice b s =
  if b
     then do putStrLn s; putStrLn s; putStrLn s
     else putStrLn "no"

-- ============================================================
-- Section 3: RLet-scope safety (was Test81DupMergeLetScope)
-- ============================================================
-- `s` is bound by its own `let` (inside a `do`-block, guarded by a
-- runtime-only condition so `Compiler.RC2.Opts.ConstFold`/normalize can't
-- fold the whole `let` away into a bare string literal the way a plain
-- `let s = "literal"` would -- `getArgs`'s own result is only known at
-- runtime, so the `if` deciding `s`'s value can't be constant-folded,
-- keeping `s` a genuine RLet-bound `RCLoc` all the way through this
-- pipeline) and then used three times in a row. Since `s`'s own
-- newly-bound variable can never be referenced inside its own `RLet`'s
-- `value` (it doesn't exist yet at that point -- see DupMerge.idr's own
-- module note and RCExp.idr's `RLet`), every `RDup` targeting it can
-- only ever appear inside `body`, so merging must never hoist the
-- merged dup earlier than `s`'s own binding site.
--
-- Confirmed by hand via `--directive dumprcexpr`: the merged `RDup s`
-- appears strictly AFTER the `RLet` that binds `s` to its own value,
-- never before it (in fact, given `RLet`'s value/body split into
-- separate C statements, the merged dup can only ever land inside the
-- `body` half in the first place -- exactly the safety property this
-- test regression-checks).
--
-- A normal invocation (no extra command-line arguments) always takes
-- the `else` branch, so `s` is always "let-bound" here, deterministic
-- across runs.

letThrice : IO ()
letThrice = do
  args <- getArgs
  let s = if length args > 100 then "unreachable" else "let-bound"
  putStrLn s
  putStrLn s
  putStrLn s

-- ============================================================
-- Section 4: dup/drop cancellation (DupMerge's own cancelDupDrop)
-- ============================================================
-- A `where`-bound helper is lifted with EVERY one of its parent's own
-- arguments as its own parameters, whether or not it reads them.
-- `prefixPart` ignores `x` entirely, so once the helper is inlined back
-- into its single caller the inlined body opens with the caller's own
-- `RDup x` (the call protocol's borrow for an argument the caller still
-- owns) immediately followed by the callee's own `RDrop [x]` (it never
-- reads it): two atomic RMWs on the same counter with nothing in
-- between that could observe it. `cancelDupDrop` removes both.
--
-- This is the exact shape idris2-lsp's own
-- `Compiler.Opts.Constructor.mkIntrinsicName` produces -- its
-- `where`-bound `intrinsicNS = mkNamespace "_builtin"` ignores its
-- parent's `x` the same way. 1,539 such increment/decrement pairs came
-- out of a whole idris2-lsp build.
--
-- The `case Just ... of` keeps `prefixPart`'s own result from folding
-- straight into the `++`, and `getArgs` keeps the branch runtime-only,
-- the same trick Section 3 uses (`getArgs` counts the program name
-- itself, so the threshold is a plain "far more arguments than anyone
-- passes", not zero). A normal invocation always yields "zero",
-- deterministic across runs.
--
-- Confirmed by hand via `--directive dumprcexpr`: under
-- `--directive nodupmerge` the dump shows `dup v<x>` directly followed
-- by `drop [v<x>]` ahead of the inlined `prefixPart` body; without it
-- both are gone. verify.sh re-checks that absence on every run (see its
-- own Test79DupMerge case) -- nothing else in the suite exercises this
-- peephole at all, so without that check it could stop firing entirely
-- and every test would still pass.

%noinline
mkTag : String -> String
mkTag x = case Just prefixPart of
               Nothing => "u:" ++ x
               Just p  => p ++ "/" ++ x
  where
    prefixPart : String
    prefixPart = pack (reverse (unpack "nitliub_"))

tagOnce : IO ()
tagOnce = do
  args <- getArgs
  putStrLn (mkTag (if length args > 100 then "unreachable" else "zero"))

-- ============================================================
-- Section 5: dup + postDrop cancellation, alias lets
-- ============================================================
-- `annotate` treats the read-only operand of an `op`/`extprim`/
-- comparison as consumed, so a local that is used again afterwards got
-- `dup v` ahead of the node plus a `postDrop=[v]` on the node: +1,
-- read, -1. `cancelRun` cancels that pair (doc/reading-the-ir.md,
-- "Dup and postDrop"). Each function below puts the shape in a
-- different context: the operand read and used later, the same local in
-- two operand positions (one `dup v xN` against several entries), a
-- boxed local read inside a loop, a comparison, an `IORef` read by an
-- `extprim`. `integerLater` is the one that must NOT change: the
-- Integer arithmetic primitives consume their operands themselves
-- (`isReuseConsumingOp`), so its `dup` is a real reference handed over
-- and cancelling it would free `a` before the later use.
--
-- The alias lets: `readElems` is lifted with the parent's `tag` as an
-- extra, unchanged parameter and called from one place, so LateInline
-- splices it in and binds `tag` through `let tag' = tag`; the exit arm
-- never reads it, leaving `let tag' = tag; drop [tag']`, which
-- `cancelDupDrop` turns into `drop [tag]`.
--
-- check.sh counts the dup/postDrop pairs and the alias drops left in
-- the dump (zero), and checks `integerLater` still keeps its `dup`.

%noinline
readThenUse : String -> String -> String
readThenUse a b = (a ++ b) ++ a

%noinline
twoOperands : String -> String
twoOperands a = (a ++ a) ++ a

%noinline
lenThenUse : String -> String -> Int
lenThenUse a b = cast (length a) + cast (length b) + cast (length a)

%noinline
loopRead : Int -> String -> Int -> Int
loopRead i s acc =
  if i <= 0 then acc + cast (length s)
  else loopRead (i - 1) s (acc + cast (length (s ++ s)))

%noinline
integerLater : Integer -> Integer -> Integer
integerLater a b = (a * b) + a

%noinline
refTwice : IORef Integer -> IO Integer
refTwice r = do
  x <- readIORef r
  writeIORef r (x + 1)
  y <- readIORef r
  pure (x + y)

readAll : String -> Nat -> IO (List String)
readAll tag len = readElems [] len
  where
    readElems : List String -> Nat -> IO (List String)
    readElems xs Z = pure (reverse xs)
    readElems xs (S k) = do
      v <- pure (tag ++ show k)
      readElems (v :: xs) k

shapes : IO ()
shapes = do
  args <- getArgs
  let n = if length args > 100 then "unreachable" else "ab"
  let big = if length args > 100 then 1 else 10000000000000000000000
  putStrLn (readThenUse n "-")
  putStrLn (twoOperands n)
  printLn (lenThenUse n "xyz")
  printLn (loopRead 3 n 0)
  printLn (integerLater big 3)
  r <- newIORef (cast (length args))
  v <- refTwice r
  printLn v
  xs <- readAll n 3
  printLn xs

-- ============================================================
-- Section 6: dup/drop push-down (Compiler.RC2.Opts.PushDown)
-- ============================================================
-- A nested pattern keeps the outer match's field `f` alive across the
-- parent's drop (`dup f; drop [parent]`), and the inner `case f` then
-- drops `f` again on every arm. PushDown moves the run into the arms,
-- where each `dup f` meets the arm's own `drop [f]`: the dump has the
-- parent's drop at the head of each arm and no `dup` of `f` at all
-- (doc/pushdown.md). `headHead` is the shape, `second` the same with
-- two scrutinees; check.sh asserts the hoisted shape is gone.
--
-- The lists are built from `getArgs` under a runtime-only condition (as
-- in Sections 3 and 4) so nothing folds. A normal invocation prints
-- "ab" and 5.

%noinline
headHead : List (List String) -> String
headHead ((x :: _) :: _) = x
headHead _ = "none"

%noinline
second : List String -> List String -> Nat
second (a :: _) (b :: bs) = length a + length b + length bs
second _ _ = 0

pushDown : IO ()
pushDown = do
  args <- getArgs
  let n = if length args > 100 then "unreachable" else "ab"
  let xs = if length args > 100 then [] else [n, "cd"]
  putStrLn (headHead (map (\a => [a, "y"]) xs))
  printLn (second xs (reverse xs))

-- ============================================================
-- Section 7: unused constructor fields (Compiler.RC2.Opts.DeadVars)
-- ============================================================
-- A match that keeps only some of a record's fields: DeadVars blanks the
-- binder of every field nothing in the arm refers to (not even a drop),
-- which the dump prints as `_` (doc/dead-vars.md). `middle` keeps field 1
-- (`[_, vN, _]`), `firstOf` keeps field 0 (`[vN, _, _]`); check.sh
-- asserts those two shapes among the `MkTriple` alts. The records come
-- out of a list built under a runtime-only condition (as in Sections 3
-- to 6), so the matches are not folded away. Prints 42 and "dead".

data Triple = MkTriple String Int String

%noinline
middle : Triple -> Int
middle (MkTriple _ b _) = b

%noinline
firstOf : Triple -> String
firstOf (MkTriple a _ _) = a

deadVars : IO ()
deadVars = do
  args <- getArgs
  let n = if length args > 100 then "unreachable" else "dead"
  let ts = if length args > 100 then [] else [MkTriple n 42 n]
  traverse_ (printLn . middle) ts
  traverse_ (putStrLn . firstOf) ts

-- ============================================================
-- Section 8: push-down into a let's value, canonical runs
-- ============================================================
-- `leftLens` matches a pair inside a list cell, then takes the length of
-- a field of the pair's first field: that last match is the value of a
-- `let` (its result is still added to), not the arm's tail. PushDown
-- moves the run into the arms of that value's `case` too, so each field
-- `dup` meets its own `drop` there and only the parent's drop is left
-- (doc/pushdown.md). Every refcount-only run that is left is put in
-- canonical form, all its dups before its drops, when Emit then writes it
-- in fewer calls: `largest` (the shape of Compiler.Inline.largest) dups
-- the cell's fields, drops the cell and dups the accumulator, which
-- becomes one batched dup and a drop. check.sh asserts both. Prints 14,
-- 7 and "7".

data Two = MkTwo (List Int) (List Int)

leftOf : Two -> List Int
leftOf (MkTwo a _) = a

leftLens : List (Two, Nat) -> Nat
leftLens [] = 0
leftLens ((t, n) :: rest) = length (leftOf t) + n + leftLens rest

largest : Ord a => a -> List a -> a
largest x [] = x
largest x (y :: ys) = if y > x then largest y ys else largest x ys

letPushDown : IO ()
letPushDown = do
  args <- getArgs
  let k = if length args > 100 then 0 else 3
  printLn (leftLens [(MkTwo [1, 2, k] [4], 10), (MkTwo [] [5], 1)])
  printLn (largest (the Int 0) [3, cast k + 4, 5])
  putStrLn (largest "" (map show [cast {to = Int} k + 4, 2]))

-- ============================================================
-- Section 9: a dup that leads every arm moves in front of the case
-- ============================================================
-- `around` appends `s` in both arms of the `if` and again after it, so
-- each arm opens with a `dup` of `s`. One `dup` in front of the `case`
-- does the same on every path (doc/pushdown.md, "Common dups");
-- check.sh asserts no `case` is left whose arms all open with a `dup` of
-- the same local. Prints "ab<ab>ab<ab".

around : Nat -> Bool -> String -> String
around Z _ s = s
around (S k) b s = (if b then s ++ "<" else s ++ ">") ++ around k (not b) s

commonDups : IO ()
commonDups = do
  args <- getArgs
  let s = if length args > 100 then "" else "ab"
  putStrLn (around 3 (length args < 100) s)

-- ============================================================
-- Section 10: dups merged across a match that does not branch
-- ============================================================
-- `compare` on pairs (inlined into `countLess`) matches both pairs, each a
-- `case` of one alt, and uses the first field of the first pair once more
-- after the second match. DupMerge counts the alt of a one-alt `case` in
-- the same region, so the two `dup`s of that field become one `dup x2`;
-- check.sh asserts no local of `countLess` is `dup`'d in two places.
-- Prints 2.

countLess : List ((List Int, List Int), (List Int, List Int)) -> Nat
countLess [] = 0
countLess ((p, q) :: rest) = (if compare p q == LT then 1 else 0) + countLess rest

mergedDups : IO ()
mergedDups = do
  args <- getArgs
  let k = if length args > 100 then 0 else 1
  printLn (countLess [(([k], [2]), ([k], [3])), (([k, 1], [2]), ([2], [1]))])

-- ============================================================
-- Section 11: a dup in an arm's first let value, a fill nothing reads
-- ============================================================
-- TRMC makes `upTo` a loop that fills the last cell's hole with the new
-- one, or starts the list with it. In both arms the new cell is `dup`'d
-- (it is the loop's next last cell too); in the arm that fills, the
-- `dup` sits in the value of the `let` that binds the fill, where
-- PushDown put it. It still moves in front of the `case` (doc/pushdown.md,
-- "Common dups"), and the fill, whose unit result nothing reads, is only
-- its statement in the C (doc/dead-vars.md). check.sh asserts both.
-- Prints [1, 2, 3, 4].

upTo : Int -> List Int -> List Int
upTo n [] = []
upTo n (x :: xs) = if x > n then [x] else x :: upTo n xs

storeOnly : IO ()
storeOnly = do
  args <- getArgs
  let k = if length args > 100 then 0 else 3
  printLn (upTo k [1, 2, 3, 4, 5, 6])

-- ============================================================
-- Section 12: three references to one local in a memoized body.
-- ============================================================
-- Matching the whole argument list puts the constructor in its own
-- branch. Keep the string live afterwards so all three fields need
-- a dup. The IORef keeps the constructor visible in the dump.
data Three = MkThree String String String

memoDups : IO ()
memoDups = do
  [arg] <- getArgs | _ => pure ()
  r <- newIORef (MkThree arg arg arg)
  MkThree x _ _ <- readIORef r
  printLn (x == arg)

main : IO ()
main = do
  useThrice "dup-merge"
  maybeThrice True "left"
  maybeThrice False "left"
  letThrice
  tagOnce
  shapes
  pushDown
  deadVars
  letPushDown
  commonDups
  mergedDups
  storeOnly
  memoDups
