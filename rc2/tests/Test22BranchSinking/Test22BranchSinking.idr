module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

import System.FFI

-- Exercises Compiler.RC2.Opts.Sink's branch-local sinking as a general,
-- loop-independent pass (unlike Test21BoxedInvariantNotHoisted.idr,
-- which exercises the same pass but specifically inside a self-tail
-- loop): `sinkable`'s `ctx` is only ever read on the `True` arm, so
-- its own construction should move into that arm entirely, leaving
-- the `False` arm untouched; `notSinkable`'s `ctx` is read on *both*
-- arms, so it must stay exactly where it is -- sinking it into either
-- one would leave the other with no value to read at all.
data Pair2 = MkPair2 Int Int

sinkable : Bool -> Int -> Int -> Int
sinkable flag a b =
  let ctx = MkPair2 a b
  in if flag
        then case ctx of MkPair2 x y => x + y
        else 0

notSinkable : Bool -> Int -> Int -> Int
notSinkable flag a b =
  let ctx = MkPair2 a b
  in if flag
        then case ctx of MkPair2 x y => x + y
        else case ctx of MkPair2 x y => x - y

-- Exercises applySinkExp re-feeding a successful sink through itself:
-- `ctx` is read only when *both* flags are True -- one sink moves it
-- into `flag`'s own True arm, landing it directly above another
-- branch (`flag2`), which should trigger a second sink one level
-- deeper in the very same pass.
deepSinkable : Bool -> Bool -> Int -> Int -> Int
deepSinkable flag flag2 a b =
  let ctx = MkPair2 a b
  in if flag
        then if flag2
                then case ctx of MkPair2 x y => x + y
                else 0
        else 0

-- Exercises a plain function call (RAppName), not just ROp/RCon:
-- `buildMsg tag n`'s own call is only read on the `True` arm, but a
-- named call is not a sinking candidate, so the call stays in front of
-- the branch and its own `cast` and `strAppend` run on both paths; the
-- `True` arm returns the result and the `False` arm drops it. Nothing
-- moves into an arm, and neither arm gets a `drop [tag, n]` of its own.
buildMsg : String -> Int -> String
buildMsg tag n = tag ++ show n

callSinkable : Bool -> String -> Int -> String
callSinkable flag tag n =
  let msg = buildMsg tag n
  in if flag
        then msg
        else "none"

-- Exercises sinking `x` *past* an unrelated `let y = ...` sitting
-- between it and the branch: `y` itself is read on both arms (so it
-- can't sink anywhere and stays exactly where it is), but `x` doesn't
-- appear in `y`'s own computation, so `x`'s own binding should still
-- reach through `y` and land inside the one arm (`True`) that reads
-- it.
skipUnrelatedLet : Bool -> Int -> Int -> Int -> Int
skipUnrelatedLet flag a b c =
  let x = a + b
      y = c * 2
  in if flag
        then x + y
        else y

-- Regression test for a real miscompile found while building the
-- "peel through an unrelated RLet" extension of the pass above
-- (formerly a separate Test23SinkPastSelfDrop.idr, merged in below --
-- see rc2/doc/branch-sinking.md's own "Sinking past an unrelated
-- let"/"Not peeling through var's own death" sections): a chain of
-- `do`-notation IO actions whose own `()` result is immediately
-- discarded lowers to `let v5 = call sideEffect [..] in drop [v5]; let
-- v6 = call sideEffect [..] in drop [v6]; ...` -- each one wrapped by
-- exactly one `RDrop [vN]` that's *its own* death, not an unrelated
-- ownership wrapper to see past. Before this fix, `trySinkInto`'s old
-- unconditional "peel through any RDrop" clause treated that as just
-- another wrapper, and kept searching straight through the whole
-- chain to a distant, unrelated branch -- producing a real miscompile
-- (`refc-suite/buffer`'s own `TestBuffer.idr`, which has exactly this
-- do-notation shape via `setByte`/`setBits8`/`setBits16`/...,
-- generated C referencing `var_5`/`var_6`/... without ever declaring
-- them). This test reproduces the same shape directly, independent of
-- Data.Buffer, so it stays a dedicated rc2/tests/ regression rather
-- than relying on refc-suite alone catching it again.
sideEffect : Int -> IO ()
sideEffect n = pure ()

chainThenBranch : Bool -> Int -> Int -> IO Int
chainThenBranch flag a b = do
  sideEffect a
  sideEffect b
  sideEffect a
  sideEffect b
  pure (if flag then a else b)

-- Regression test for three related Sink ownership bugs (found while
-- testing rc2base's Data.Double.Convert): `b` is both one of the
-- comparison's own operands *and* read again, twice, only inside the
-- `True` arm (via two separate `dup`+cast reads sunk into that arm).
-- All three were in how Sink accounts for what a sunk value's own
-- removal from an unconditional path changes for code around it, not
-- in the sinking condition itself -- see git log for the full writeup
-- (`rc2: fix three Compiler.RC2.Opts.Sink use-after-free/double-drop
-- bugs`).
sharedOperandBranch : Double -> Double -> String
sharedOperandBranch a b =
  if a == b
     then (the String (cast b)) ++ (the String (cast b))
     else "ne"

-- `sinkEligible`'s own `RStructGet` case: `fx` (a struct field read,
-- postDrop-owning its own structVar `p` -- `p`'s only use anywhere in
-- this function) is read only on the `True` arm, so it should sink
-- into that arm entirely. The `False` arm, which then never evaluates
-- the struct read at all, needs `consumedOperands`'s new `RStructGet`
-- case to prefix it with a compensating `drop [p]` -- without it, `p`'s
-- own last reference would leak on every call that takes that arm.
Pair2Struct : Type
Pair2Struct = Struct "test22_pair" [("x", Int), ("y", Int)]

%foreign "C:idris2rc2_test22_make_pair,libc,Test22BranchSinking.h"
prim__makePair : Int -> Int -> PrimIO Pair2Struct

%foreign "C:idris2rc2_test22_free_pair,libc,Test22BranchSinking.h"
prim__freePair : Pair2Struct -> PrimIO ()

sinkableStructGet : Bool -> Pair2Struct -> Int
sinkableStructGet flag p =
  let fx : Int = getField p "x"
  in if flag
        then fx + fx
        else 0

-- `sinkIntoBodies`'s own multi-arm extension: `bonus` is read on two
-- of the three `Tri` alts (`TriB`/`TriC`), not all three and not just
-- one -- previously left alone entirely (`usedCount == 2` failed the
-- old `== 1` check), now sunk into *both* using alts (duplicating
-- `bonus`'s own computation, which costs nothing at runtime since only
-- one alt ever runs per evaluation), with `TriA` getting a
-- compensating `drop [a]` instead of ever computing it.
data Tri = TriA | TriB Int | TriC Int

multiArmSink : Tri -> Int -> Int
multiArmSink t a =
  let bonus = a * 2
  in case t of
          TriA => 0
          TriB k => bonus + k
          TriC k => bonus - k

-- `sinkCallH`'s `r = sinkCallG xs ys` lowers to `dup xs; dup ys; call
-- sinkCallG [xs, ys]` and sinks into the one arm that reads it. The
-- call spends only the dups, so the other arm must not get a
-- compensating `drop [xs, ys]`; both lists are read again after the
-- branch, so a spurious drop is a double drop (rc2/doc/branch-sinking.md,
-- "Sinking a call whose operands were dup'd first"). `sinkCallTwiceH`
-- passes `xs` twice (`dup xs x2`). The values sit beyond the
-- immediate-Int range so the lists hold real heap cells.
sinkCallG : List Int -> List Int -> Int
sinkCallG [] ys = cast (length ys)
sinkCallG (_ :: t) ys = 1 + sinkCallG t ys

sinkCallH : Int -> List Int -> List Int -> Int
sinkCallH k xs ys =
  let r = sinkCallG xs ys
  in case k of
          0 => 0
          _ => r + 1

sinkCallF : Int -> List Int -> List Int -> Int
sinkCallF k xs ys = sinkCallH k xs ys + cast (length xs) + cast (length ys)

sinkCallTwiceG : List Int -> List Int -> List Int -> Int
sinkCallTwiceG [] ys zs = cast (length ys + length zs)
sinkCallTwiceG (_ :: t) ys zs = 1 + sinkCallTwiceG t ys zs

sinkCallTwiceH : Int -> List Int -> List Int -> Int
sinkCallTwiceH k xs ys =
  let r = sinkCallTwiceG xs xs ys
  in case k of
          0 => 0
          _ => r + 1

sinkCallTwiceF : Int -> List Int -> List Int -> Int
sinkCallTwiceF k xs ys = sinkCallTwiceH k xs ys + cast (length xs) + cast (length ys)

main : IO ()
main = do
  printLn (sinkable True 3 4)
  printLn (sinkable False 3 4)
  printLn (notSinkable True 10 3)
  printLn (notSinkable False 10 3)
  printLn (deepSinkable True True 5 6)
  printLn (deepSinkable True False 5 6)
  printLn (deepSinkable False True 5 6)
  putStrLn (callSinkable True "n=" 5)
  putStrLn (callSinkable False "n=" 5)
  printLn (skipUnrelatedLet True 3 4 5)
  printLn (skipUnrelatedLet False 3 4 5)
  -- absorbed from former Test23SinkPastSelfDrop
  r1 <- chainThenBranch True 3 4
  printLn r1
  r2 <- chainThenBranch False 3 4
  printLn r2
  putStrLn (sharedOperandBranch 3.0 3.0)
  putStrLn (sharedOperandBranch 3.0 4.0)
  p1 <- primIO (prim__makePair 3 4)
  printLn (sinkableStructGet True p1)
  primIO (prim__freePair p1)
  p2 <- primIO (prim__makePair 3 4)
  printLn (sinkableStructGet False p2)
  primIO (prim__freePair p2)
  printLn (multiArmSink TriA 5)
  printLn (multiArmSink (TriB 3) 5)
  printLn (multiArmSink (TriC 3) 5)
  let xs = [10000000000000000000, 2, 3]
      ys = [4000000000000000000, 5]
  printLn (sinkCallF 0 xs ys)
  printLn (sinkCallF 1 xs ys)
  printLn (sinkCallTwiceF 0 xs ys)
  printLn (sinkCallTwiceF 1 xs ys)
  printLn (sinkCallTwiceF 1 ys xs)
