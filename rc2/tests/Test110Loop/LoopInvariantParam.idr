module Test110Loop.LoopInvariantParam

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Exercises Compiler.RC2.Opts.Loop's invariant-loop-param elision: `tag`
-- (Boxed) and `limit` (native-shadow-eligible) are both threaded
-- through every continue completely unchanged -- both should disappear
-- from the loop's own loopParams/initial/continue-args, with `limit`
-- additionally getting hoisted into a one-time RLet+RDrop native read
-- ahead of the loop (mirroring Compiler.RC2.Opts.ConAltNative's own field
-- caching). Also covers loop-invariant EXPRESSION hoisting, the same
-- pass's next stage building on this (formerly a separate
-- Test20LoopInvariantExpr.idr, merged in below as `sumBounded`), and
-- its own further extension to recurse into branch arms rather than
-- stopping at the first one (`sumWithArmLocalBonus`/
-- `sumWithArmLocalBonusNat`).
sumWithTag : String -> Int -> Int -> Int -> Int
sumWithTag tag limit acc n =
  if n >= limit
     then acc + cast (length tag)
     else sumWithTag tag limit (acc + n) (n + 1)

data Box = MkBox Int Int

showBox : Box -> Int
showBox (MkBox l a) = l + a

-- `limit` (native-shadow-eligible, invariant) is also read in a Boxed
-- context (`MkBox limit acc`) on the loop's own *continue* path --
-- exercises `dupInvariantBoxed`'s own unconditional-dup rule: every
-- iteration that actually reaches this arm re-`dup`s `limit`'s own
-- original Boxed identity rather than moving it (a move here would be
-- a use-after-free on the *next* iteration's own read).
sumWithBoxedContinuePath : Int -> Int -> Int -> Int
sumWithBoxedContinuePath limit acc n =
  if n >= limit
     then acc
     else sumWithBoxedContinuePath limit (showBox (MkBox limit acc)) (n + 1)

-- `limit` is read in a Boxed context only once, on the loop's own
-- *exit* arm -- the shape where `dupInvariantBoxed`'s own
-- unconditional dup costs one extra (but still correct) reference
-- versus a hypothetical move-on-last-use optimisation this pass
-- deliberately doesn't attempt (see this module's own header note on
-- why).
sumWithBoxedExitOnly : Int -> Int -> Int -> Int
sumWithBoxedExitOnly limit acc n =
  if n >= limit
     then acc + showBox (MkBox limit acc)
     else sumWithBoxedExitOnly limit (acc + n) (n + 1)

-- Also covers Compiler.RC2.Opts.Loop's loop-invariant EXPRESSION hoisting
-- (ROp/RCon in the loop body's own unconditional prefix, depending
-- only on non-loop-carried ids -- formerly Test20LoopInvariantExpr.idr,
-- merged in here since it's the same pass's own next stage, building
-- directly on the parameter-elision this file already covers): `bound`
-- is recomputed from `limit` (itself a loop-invariant native shadow
-- hoisted by the parameter-elision pass above) on every iteration but
-- never actually changes, so it should get hoisted to a one-time
-- computation ahead of the loop too.
sumBounded : Int -> Int -> Int -> Int
sumBounded limit acc n =
  let bound = limit * 2
  in if n >= bound
        then acc
        else sumBounded limit (acc + n) (n + 1)

-- Regression test for a real double-free found while implementing the
-- expression-hoisting stage above (formerly a separate
-- Test21BoxedInvariantNotHoisted.idr, merged in below): a Boxed (never
-- native-shadowed) constructor built from invariant fields, used only
-- on the loop's own exit arm and never on the continuing arm, must NOT
-- be hoisted out of the loop -- the continuing arm's own ownership
-- bookkeeping still contains a per-iteration `drop` for it (it's
-- dead/unused on that arm in the *original*, per-iteration
-- construction), which would double-free the one, shared, hoisted
-- value on every iteration that takes it if hoisting fired here.
-- Confirmed via valgrind before this test existed: `malloc(): unaligned
-- tcache chunk detected` without the `isNativeRep` guard in
-- `hoistInvariantPrefix`.
data Ctx = MkCtx String Int

sumOrCtx : String -> Int -> Int -> Int -> Int -> Ctx
sumOrCtx tag extra acc n limit =
  let ctx = MkCtx tag extra
  in if n >= limit
        then ctx
        else sumOrCtx tag extra (acc + n) (n + 1) limit

-- `hoistInvariantPrefix` now also recurses into branch arms instead of
-- stopping at the first one it reaches: `bonus` sits inside the loop's
-- own continuing (`else`) arm, not the function's unconditional prefix
-- (there is none -- the fused `RCmpCase` is the very first thing in
-- the body), yet only reads `limit`'s own already-hoisted native
-- shadow -- so it should still get pulled out to a one-time
-- computation ahead of the loop instead of recomputed every iteration.
sumWithArmLocalBonus : Int -> Int -> Int -> Int
sumWithArmLocalBonus limit acc n =
  if n >= limit
     then acc
     else let bonus = limit * 2
          in sumWithArmLocalBonus limit (acc + n + bonus) (n + 1)

-- Same extension, `RConCase` path: `bonus` sits inside the `S k` arm,
-- reading only `limit` -- never `k`, the arm's own pattern-bound field
-- (which must stay excluded from hoisting, unlike `limit`).
sumWithArmLocalBonusNat : Int -> Nat -> Int -> Int
sumWithArmLocalBonusNat limit Z acc = acc
sumWithArmLocalBonusNat limit (S k) acc =
  let bonus = limit * 2
  in sumWithArmLocalBonusNat limit k (acc + bonus)

-- An unguarded division in a loop arm must not be hoisted ahead of the
-- `y == 0` exit that protects it (`prim__div_Int` traps on 0).
partial
sumDivGuarded : Int -> Int -> Int -> Int -> Int
sumDivGuarded x y acc n =
  if n >= 3 then acc
  else if y == 0 then acc
  else let q = prim__div_Int x y in sumDivGuarded x y (acc + q * q) (n + 1)

partial
sumModGuarded : Int -> Int -> Int -> Int -> Int
sumModGuarded x y acc n =
  if n >= 3 then acc
  else if y == 0 then acc
  else let r = prim__mod_Int x y in sumModGuarded x y (acc + r * r) (n + 1)

%noinline
partial
sumDivLiteral : Int -> Int -> Int -> Int
sumDivLiteral x acc n =
  if n >= 3 then acc
  else let q = prim__div_Int x 7 in sumDivLiteral x (acc + q * q) (n + 1)

export
partial
run : IO ()
run = do
  printLn (sumWithTag "ctx" 1000 0 0)
  printLn (sumWithBoxedContinuePath 1000 0 0)
  printLn (sumWithBoxedExitOnly 1000 0 0)
  printLn (sumBounded 500 0 0)
  -- absorbed from former Test21BoxedInvariantNotHoisted
  case sumOrCtx "hello" 42 0 0 3 of
       MkCtx s e => putStrLn (s ++ show e)
  printLn (sumWithArmLocalBonus 500 0 0)
  printLn (sumWithArmLocalBonusNat 1000 5 0)
  printLn (sumDivGuarded 100 5 0 0)
  printLn (sumDivGuarded 100 0 0 0)
  printLn (sumModGuarded 100 7 0 0)
  printLn (sumModGuarded 100 0 0 0)
  printLn (sumDivLiteral 100 0 0)
