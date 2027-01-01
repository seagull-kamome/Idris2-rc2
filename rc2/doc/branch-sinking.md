# Branch-local sinking (`Compiler.RC2.Opts.Sink`)

## What this pass does, and why it's separate from loop conversion

`let var = value in <branch>` (an `RConCase`/`RConstCase`/`RCmpCase`
immediately following the `let`) where `var` is read on only *one* of
the branch's own arms gets rewritten so `value`'s own computation moves
into that one arm instead -- every other arm no longer knows `var`
exists at all, and its own now-stale `drop [var, ...]` (if it had one)
is removed.

Found while reading `tests/Test110Loop/LoopInvariantParam.idr`'s own
absorbed former `Test21BoxedInvariantNotHoisted.idr` dump (the
deliberately-not-hoisted negative case from
`rc2/doc/loop-conversion.md`'s "Loop-invariant expression hoisting"
section): `let v5 = MkCtx tag extra in (loop's own exit check) then v5
else (doesn't use v5) ...` rebuilds `v5` -- and immediately drops it,
unused -- on every single iteration that keeps looping, even though
it's only ever read on the loop's own exit arm.

**Deliberately not folded into `Compiler.RC2.Opts.Loop`.** Unlike hoisting,
this rewrite doesn't care whether `value` is loop-invariant at all --
`v5`'s own fields could be varying loop-carried values and the same
move would still be correct, since it only ever *reduces* how many
times `value` gets computed (down to "only on the one arm that
actually needs it, exactly when it's reached"). The motivating pattern
(`let X = ... in case/cmp ...`, one arm reads `X`, the other doesn't)
is entirely loop-independent; `tests/Test22BranchSinking.idr` exercises
it in an ordinary non-recursive function, with no loop anywhere in
sight.

**Sinking versus hoisting -- opposite directions, complementary
scopes.** `Compiler.RC2.Opts.Loop`'s own loop-invariant expression hoisting
(see `rc2/doc/loop-conversion.md`) moves a computation *out* of a loop
so it runs once per call instead of once per iteration; this pass moves
one *into* the one arm that needs it so it runs only when that arm is
actually reached, fewer times still. The two don't compete for the
same candidates in practice: hoisting only ever looks at a loop body's
own unconditional prefix (before any branch); sinking only ever fires
on a `let` immediately followed by a branch. A `let` sitting *between*
two branches, used by only one of the second branch's own arms, is
sunk first (this pass runs after `Compiler.RC2.Opts.Loop`, see "Pipeline
position" below) -- whether the value being sunk happened to be
loop-invariant or not never enters into it.

## Algorithm

`Compiler.RC2.Opts.Sink.applySinkExp` walks the whole tree, innermost-first:
an `RLet`'s own `body` is fully sunk *before* trying to sink the `RLet`
itself, so a chain `let a = .. in let b = f a in <branch>` resolves in
one pass -- `b` sinks into its one using arm first, then `a` (now only
reachable through that same arm's own already-sunk `let b = ...`) sinks
into the very same place right behind it. No fixed-point iteration
needed, mirroring `Compiler.RC2.Opts.Loop`'s own `hoistInvariantPrefix`
reasoning one level up (see that function's own doc comment) -- just in
the opposite direction (into a branch, not out of a loop).

### Sinking arbitrarily deep, not just one level

A successful sink re-feeds its own result through `applySinkExp` again
rather than returning it as-is. This matters whenever the one arm
`var` sinks into itself starts with another branch `var` is only read
on one side of: after the first sink, `var`'s own `RLet` now sits at
the top of that arm, wrapping a branch node -- exactly the shape
`applySinkExp`'s own `RLet` case looks for, so re-walking it lets
`trySinkInto` fire a second time, landing `var` one level deeper still.
This chains for arbitrarily many nested single-use branches, in the
same single pass, with no separate fixed-point driver: each success
strictly relocates `var`'s own binding into a strictly smaller
subtree of a finite tree, so the recursion always terminates.
`tests/Test22BranchSinking.idr`'s own `deepSinkable` is the dedicated
test for this -- `ctx` is read only when *two* nested flags are both
`True`, and sinks through both branches in one `Compiler.RC2.Opts.Sink` run.

### Deciding whether `value` is even a candidate (`sinkEligible`)

A bare `ROp`/`RCon`/`RAppName`/`RStructGet`/`RUnderApp`/`RDelay` (after peeling the same leading `RDup`/
`RDrop`/`RFree`/`RReleaseReuse` wrapper shapes
`Compiler.RC2.Opts.Loop.isInvariantExpr` already peels for an analogous
reason), with the same exclusions that function uses and for the same
reasons where they apply (kept in sync deliberately, not re-derived):

- `ROp`/`RAppName`'s own `lazy` field must be `Nothing` -- a deferred
  operation's evaluation *timing* is itself observable.
- `ROp` must be an operation that cannot fail: `opCannotFail fn args`,
  the same guard `isInvariantExpr` uses. A `Div`/`Mod` whose divisor may
  be `0` or `-1` traps, and `Crash` traps, so the arm that does not read
  the result would skip a trap the program has on every path today.
- `RCon`'s own `reuseFrom` must be `Nothing` -- entangled with a
  specific `RReuseOffer`'s own per-arm runtime uniqueness-check
  protocol, not this pass's to relocate.
- `RAppName`, which `isInvariantExpr` leaves out altogether, must call a
  function that can do nothing but give its result ("Calls" below).

`RApp` (closure application) and `RExtPrim` (genuine `%World`-threaded
effects) are never eligible. `RUnderApp`/`RDelay` are covered in
"Closures" below: they allocate and have no other effect.

### Calls

Sinking moves `value` from "runs before the branch, whichever arm is
taken" to "runs only in the arm that reads its result". What a call does
besides giving that result -- an effect, or a trap -- would be lost on the
other arms:

```idris
report loud r n = do
  cnt <- countdown r n        -- prints, and counts in `r`
  if loud then putStrLn (show cnt) else pure ()
```

`cnt` is read in one arm, but `countdown` must run on both paths.

`RAppName` holds only the callee's `Name`, so `applySink` takes the whole
program and looks at the callee's body, and at the body of every function
that one can reach (`Util.reachOnly`). The call may sink when none of them
has a node that may have an effect or trap. `quiet` lists the nodes that
have none; a node it does not list counts as one that may:

- an `RExtPrim`, an `RStructSet`, and a function with no body in the
  program: a C function, or another module's in an incremental compile;
- an `RApp` or an `RForce`: what runs is not known;
- an `RCrash` and an `ROp` that is not `opCannotFail`, the rule for a bare
  `ROp` above. The loop `Compiler.RC2.Opts.MutualLoop` makes of a group has a
  `RCrash` no run reaches, so a call into one stays too;
- an `RStructGet`. A bare one may sink, under a condition ("Not sinking a
  struct read past C code" below). A call gives no sign that a read is inside.

An `RFill` is not in the way: the chain of cells it completes is the callee's
own, or was handed over by the caller for the callee to return
(`doc/trmc.md`), so without the call there is no one to miss it.

Three things follow from the rule:

- `trace` runs `IO`, so a call that traces stays in front of the branch, as
  does one that crashes or divides by an unchecked divisor
  (`tests/Test220SinkEffects`).
- Recursion is allowed. A callee that never returns is not run on the arm
  that does not need it, where Chez would not end either way.
- A function applied to an unknown function, `map f xs` for one, stays. The
  copy that SpecClosure makes of it for a known `f` may sink.

`Trmc.effectFree` asks the same question with a rule of its own (`movable`):
TRMC runs such a call earlier but never leaves it out, so there an operation
that traps is no obstacle. The callees are searched only for a call about to
sink, and the search stops at the first node in the way. Classifying every
function of the program beforehand is the expensive way round (`doc/trmc.md`,
"Work after the recursive call").

A callee that is small or has one caller has been inlined by the time this pass
runs (`doc/inlining.md`). Its body is then no single node and stays where it is
(`tests/Test22BranchSinking.idr`'s own `callSinkable`).

`Sink.idr` threads a `SortedMap Int Rep` (`reps`) through
`applySinkExp`/`trySinkInto`/`trySinkIntoArms` -- seeded empty (every
top-level argument is genuinely `RBoxed`, matching `localRepIn`'s own
"missing id defaults to `RBoxed`" convention, mirrored directly from
`Compiler.RC2.Opts.DualABI`'s own function of the same name), extended
at every `RLet` (its own declared `Rep`) and `RLoop` (its own
`loopParams`) -- the same shape `Compiler.RC2.Opts.Loop.
fillLoopContinuePostDrop`/`Compiler.RC2.Opts.DualABI.
applyCallSiteRewriteBody` already thread. It exists for
`consumedOperands`' own benefit: unlike `ROp`, whose `postDrop` lists
exactly which of its operands are Boxed, a call consumes *all* of its
arguments, and `RCon`, `RUnderApp` and `RDelay` theirs, so
`consumedOperands` filters that list down to the ones `reps` confirms
are actually `RBoxed` before handing them to `addOperandDrops` -- an
already-native argument must never appear in an `RDrop`'s own `vars`
list. `tests/Test226SinkCalls`' own `lazyText` shows it: the call `glue ss
pre` sinks into the one arm that reads its result, and the other arm gets an
explicit `drop [ss, pre]` in its place.

### Classifying each arm (`stripIfUnused`, `genuinelyUsedR`)

For each arm, `var` is classified as **Used** (genuinely read
somewhere in that arm's own body), **DropOnly** (the arm doesn't read
it, but has a stale `drop [var, ...]` for it -- `Compiler.RC2.RC`'s own
`annotate` already decided it's unused there, before this pass ever
ran), or **Absent** (doesn't mention it at all). `genuinelyUsedR` is
deliberately distinct from `RCExp.idr`'s own `freeLocalsR`: an
`RDrop`/`RFree`/`RReleaseReuse`'s own target contributes *nothing* to
it (`freeLocalsR` counts it as a use, which would make every sink
candidate look used everywhere -- exactly wrong for this purpose).

Sinking fires when **some but not all arms are Used**: `value` is copied
into each Used arm, and every other arm is DropOnly or Absent. All arms
Used and zero Used are both left alone (the first has nothing to gain; the
second means `var` is truly dead code, not this pass's problem to clean up).

**`var` must not be the branch's own deciding operand**
(`isDecidingOperand`) -- an `RCmpCase`'s own comparison args, or an
`RConCase`/`RConstCase`'s own scrutinee. A scrutinee must be evaluated
*before* any arm ever runs, so sinking `value` into one specific arm is
structurally impossible when `value` computes the very thing being
branched on. This was a real bug caught during development: `let v1 =
v0 - 1 in case v1 of 0 => ...; _ => (uses v1 to compute v0's own fib)`
(`tests/Test111Basics/Recursion.idr`'s own `fib`) looks, to a check that only
scans each arm's own body, exactly like "one arm uses it (`_`), the
other doesn't (`0` never reads `v1` again)" -- sinking `v1`'s own
binding into the `_` arm produced `case v1 of ...` referencing `v1`
before it was ever declared, an undeclared-identifier compile error.
`trySinkInto` checks `isDecidingOperand` before ever calling
`trySinkIntoArms`.

### The rewrite itself, and the second real bug it took to get right

Once sinking is confirmed safe shape-wise, `value` (with its own `var`/
`rep`) is re-`RLet`-bound at the top of the one Used arm; every DropOnly
arm has `var` stripped from its own `RDrop`'s `vars` list (the whole
node removed if that empties it -- `removeVarDrop` walks the *whole*
arm to find it, not just a leading-wrapper peel, since this pass runs
after both `Compiler.RC2.Opts.Reuse` and `Compiler.RC2.Opts.Loop`, unlike
`Compiler.RC2.Opts.ConAltNative`'s own `peelWrappers`, which can assume a
shallower position because it runs before either).

**`value`'s own consumed operands need the same treatment, in every arm
it *doesn't* sink into** (`consumedOperands`, `addOperandDrops`). This
was the second real, `valgrind`-confirmed bug found while building this
pass: `tests/Test110Loop/SelfTailLoop.idr` transitively pulls in
`Prelude.Types.getAt`, which has (before sinking) `let v4 = op -Integer
[v0, #1] postDrop=[v0] in case v1 of Cons ... => ...v4...; Nil => (v4
unused, so `drop [v4]`)`. `postDrop=[v0]` means `value`'s own
computation is what releases `v0` -- previously that release happened
unconditionally, once per iteration, as part of the loop's own
unconditional prefix. Sinking `v4`'s binding into the `Cons` arm without
also addressing this leaves `v0` released *only* on iterations that
actually take that arm -- on `Nil`, `v0` is never read (nothing there
mentions `v4`, and `v0` was only ever reachable *through* computing it)
and never released either: a genuine leak. `consumedOperands` collects
every Boxed operand `value` itself would have consumed reading it --
an `ROp`'s own `postDrop` list, or (tracking which ids a leading
`RDup` already protected with an extra reference) any `RCon` field
*not* `dup`'d first, whose own sole remaining reference moves straight
into the new constructor rather than surviving independently
(`tests/Test110Loop/LoopInvariantParam.idr`'s own absorbed former
`Test21BoxedInvariantNotHoisted.idr` case, `dup v0; dup v1; con
_ [v0, v1]`, `dup`s both fields first, so correctly contributes nothing
here). `addOperandDrops` prefixes every arm `value` doesn't sink into
with a `drop` for these -- exactly replacing the release `value`'s own
`postDrop`/field-move used to unconditionally provide every time --
bailing out to not-sink-at-all (`Nothing`) in the vanishingly unlikely
case one of them is already independently read there (would risk a
double-drop; costs nothing to guard against, should never actually
fire in practice).

`consumedOperands` only considers `RCLoc` operands: a constant-shaped
`RCLocal` (`RCEmptyCon`/`RCConstCon`/`RCConstPartial`, or an `RCConst` that
`litRep` can't place natively) is never a real refcounted value with a `drop`
to balance, and `Emit.Util`'s `varName` has no rendering for one (an
"unreachable" placeholder), which is what a constant field of a sunk `RCon`
would otherwise reach.

### Sinking past an unrelated `let`

`trySinkInto` also sees through a leading `RLet` for some *unrelated*
local `y` sitting between `var`'s own binding and the eventual branch --
`let x = .. in let y = (doesn't read x) in <branch>` -- leaving `y`
exactly where it is and continuing the search for `x`'s own one
using arm past it. This case only ever fires for a `y` that couldn't
itself be sunk (if it could, `applySinkExp`'s own innermost-first walk
already rewrote that `let y = .. in <branch>` into the branch itself,
with `y`'s own binding moved inside one arm -- see "Algorithm" above --
so this `RLet` shape only survives when `y` is read on more than one
arm, or isn't itself `sinkEligible`). Bails (`Nothing`) if `y`'s own
value reads `var` -- that read happens unconditionally regardless of
which arm eventually runs, so `var` is genuinely needed before any
arm, the exact same reasoning `isDecidingOperand` already applies to a
branch's own scrutinee.
`tests/Test22BranchSinking.idr`'s own `skipUnrelatedLet` is the
dedicated test: `x`'s own binding reaches through `y`'s (`y` reads
both arms, `x` doesn't appear in `y`'s own computation) and lands
inside the one arm that reads `x`.

### Not peeling through `var`'s own death

**The single most important bug this whole pass produced, caught by
`refc-suite/buffer`'s own `TestBuffer.idr` -- a real miscompile, not
just a leak.** Every wrapper case in `trySinkInto` (`RDup`/`RDrop`/
`RFree`/`RReleaseReuse`/`RReuseOffer`) now checks whether *its own
target is `var` itself* before peeling through it, bailing to `Nothing`
if so.

`TestBuffer.idr` calls a chain of `IO ()`-returning `Data.Buffer`
functions in `do`-notation (`setByte buf 0 1; setBits8 buf 1 2;
setBits16 buf 2 3; ...`), each one's own `()` result immediately
discarded -- lowering to `let v5 = call prim__setByte [...] in drop
[v5]; let v6 = call prim__setBits8 [...] in drop [v6]; let v7 = ...;
let v8 = ...` before ever reaching an unrelated branch further down.
Each `RDrop [vN]` here is `vN`'s own, singular death, not some
unrelated ownership bookkeeping to see past on the way to a branch.
The *first* version of the wrapper-peeling clauses (`trySinkInto reps
var rep value (RDrop fc vs cont) = map (RDrop fc vs) (trySinkInto reps
var rep value cont)`, with no check on `vs`) didn't distinguish "an
unrelated drop sitting in the way" from "`var`'s own drop" -- it kept
searching straight through `v5`'s own death, through `v6`/`v7`/`v8`'s
identical chain, all the way to a distant, unrelated branch, and sank
`v5` there. The generated C referenced `var_5`/`var_6`/... in a scope
where they were never declared -- an undeclared-identifier compile
error, not a silent leak, since `v5` genuinely never reaches that far
in the real control flow at all.
`tests/Test22BranchSinking.idr`'s own absorbed former
`Test23SinkPastSelfDrop.idr` case reproduces the same shape directly
(a chain of `IO ()` calls whose result is discarded, followed by a
branch reading an unrelated value) as a dedicated regression,
independent of `Data.Buffer`.

### Not sinking a read past its operand's drop

The same wrapper clauses also bail when the wrapper releases a local
that `value` itself reads (`readBy`): a `drop`, `free`, `releaseReuse`
or `reuseOffer` of it. Found by `rcexpr-lint` on idris2-lsp after world
arity raising (2026-09-26) changed its shapes: in `searchType`,
`let v1 = (dup n; op -Integer [n, #1] postDrop= [n])` sat before a
`case`, and one arm dropped `n` early (`drop [n, t]`) before calling on.
Sinking `v1` into that arm's `Right` branch moved `dup n` past the
`drop [n, ...]` -- a use after free. Checking only `var` (the previous
section) cannot see this: `var` is the new binding, and the operand it
reads is a different local.

### Not sinking a struct read past C code

`getField` reads memory that C code can write at any time, and it can write
it under a name the program does not show: a pointer kept in a C variable,
for one.

```idris
let v : Int = getField c "x"
n <- primIO prim__bump          -- C adds 100 to the struct behind `c`
if k > 0 then printLn (v, n) else putStrLn "-"
```

`prim__bump` does not mention `c`, so the rule for an unrelated `let` let the
read pass, and `v` came out 100 too high. A release can do the same: dropping
the last reference to a `GCPtr` runs its finalizer, which may write the struct
or free it.

So a value that is an `RStructGet` (`readsStruct`) sinks only if nothing
between it and the branch can run C code (`noCBeforeBranch`). Only `RDup` and
a `let` of a single node that computes or builds something may be there. An
`RDrop` or an `RReuseOffer`, which releases the fields of the cell it offers,
may run a finalizer, and any other node counts as one that may.
`tests/Test236StructReadOrder` has a C call, an unknown action and a finalizer
in between. Its `sinkableStructGet` has no such obstacle. The True arm reads
the field and the False arm drops the cell without reading it.

### A `let` whose operands were `dup`'d first

Found by `rcexpr-lint` on idris2-lsp (`{rc2_mutualLoop:18}`, a
`branch-imbalance` on a `Binder` field): `let r = (dup a; dup b; ...)`
sunk into one arm of a `case`, and `consumedOperands` gave every other
arm `drop [a, b]` as if the value had spent the *original* references.
The leading `dup`s are sunk together with the value, so it spends only
the references they added; the other arm owes nothing. When `a` and `b`
were read again after the branch this was a real double drop (heap
corruption under `malloc`, reproduced by `tests/Test22BranchSinking`'s
`sinkCallTwiceH`). The `RCon`/`ROp` cases already excluded `dup`'d
operands. Fix: `consumedOperands` cancels one `dup`'d reference per
operand occurrence.

The `ROp`, `RStructGet` and `RCon` cases first used a set filter instead,
which cancelled *every* occurrence of a `dup`'d local: `dup x; op *Integer
[x, x] postDrop= [x, x]` with `x` dead afterwards (one `dup`, two
operands) left the arms the value does not sink into without the drop of
the reference `x` arrived with, a leak. Every case now shares `spend`
(`tests/Test137SinkDupTwice`).

## Closures (`RUnderApp`, `RDelay`)

A `partial` (under-applied call) or a `delay` (lazy cell) allocates, and
has no other effect, so it is eligible like a `RCon`. The motivating case
is a lazy closure built in front of a `case` that only one arm forces:
the other arms no longer pay for the allocation and its release.
`consumedOperands` counts the captured variables as consumed, so an arm that
does not receive the closure gets an explicit `drop` of them, as for an
`RCon`'s fields.

Sinking moves the closure next to its `apply`, which makes it a candidate
for `applyFoldApplied` (`doc/const-closure-fold.md`). That pass runs again
right after Sink (`--directive noapplyfold` turns it off).

## Before ownership: `sinkBuilt`

After `LazyFold` and before ownership annotation, `sinkBuilt` can move a
boxed constructor with fields, a partial application with captures or
a delay. At this point no operand has a recorded last use and `Reuse`
has yet to assign cells. `Test217LateCells.found` builds a pair that the
later `applySink` would leave in place once the list cell is claimed.

Only the last allocation moves. In `worked` the two calls to `trace`
stay in order even on the path that returns `Nothing`. The walk can
cross a `let` whose value does not read the cell. It stops at a use
in the deciding operand, or if all arms or no arms read the cell.
Otherwise each arm that reads the cell gets its own binding. At most
one arm runs. Both stages respect `--directive nosink`.

`LazyFold` counts forces before this split. Splitting first can leave
a single force in one arm and several in another. Folding only the
first copy can then expose a second definition of the same memoized
value when inlining. The `delayed` case exercises this order under
`rcexpr-lint`.

## Pipeline position

The later `applySink` runs after `Compiler.RC2.Opts.Loop` (self-tail-call conversion), before
`Compiler.RC2.Opts.DualABI` (see `RC2.idr`'s own `toRCDefs`) -- late enough
that `RLoop`/`RLoopContinue` nodes are already in their final shape (so
this one pass reaches both inside a loop's own body and any ordinary,
non-looping function uniformly), but before `DualABI` ever needs to
reason about the tree's own shape. `genuinelyUsedR`/`removeVarDrop`
both have `RLoop`/`RLoopContinue` cases for exactly this reason --
every other tree-walk in this codebase predates `Compiler.RC2.Opts.Loop` in
the pipeline and so never needed one. `--directive nosink` disables
this stage alone, same convention as every other optional stage (see
`RC2.idr`'s own doc comment on `toRCDefs`).

## Files

- `rc2/src/Compiler/RC2/Opts/Sink.idr` -- the whole pass:
  `genuinelyUsedR`/`removeVarDrop`/`stripIfUnused` (arm classification
  and rewriting), `consumedOperands`/`addOperandDrops` (the second bug
  fix above), `quiet`/`sinkEligible`/`isDecidingOperand` (eligibility guards),
  `trySinkInto`/`trySinkIntoArms`/`applySinkExp`/`applySink` (the
  rewrite and whole-tree walk), `buildsOnly`/`sinkBuilt`/`sinkBuiltDef`
  (the same move before ownership).
- `rc2/tests/Test226SinkCalls` -- which calls sink and which stay in front
  of the branch ("Calls" above); `check.sh` looks at the IR.
- `rc2/tests/Test220SinkEffects` -- a call that traces, divides or crashes stays.
- `rc2/tests/Test159SinkClosure` -- a closure sunk into the one arm that returns it (`check.sh` looks at the IR).
- `rc2/tests/Test217LateCells` -- the cells that only some arms read: a pair
  claimed for reuse, a closure, a delayed value, a pair every arm reads, a
  pair built from two `trace` calls, and a pair two branches further in
  (`check.sh` compares the IR with and without `--directive nosink`).
- `rc2/src/Compiler/RC2/RC2.idr` -- `toRCDefs`'s own pipeline wiring.
- `rc2/src/Compiler/RC2/Opts/ConAltNative.idr` -- `peelWrappers`, the
  "leading-wrapper-then-branch" idiom this pass's own wrapper-peeling
  cases mirror.
- `tests/Test110Loop/LoopInvariantParam.idr`'s own absorbed former
  `Test21BoxedInvariantNotHoisted.idr` case -- the motivating case,
  inside a self-tail loop (shared with `Compiler.RC2.Opts.Loop`'s own
  loop-invariant expression hoisting as its negative case).
- `tests/Test22BranchSinking.idr` -- the general, loop-independent
  case: one sinkable example, one that must *not* sink (`var` read on
  both arms), `deepSinkable` for sinking through two nested single-use
  branches in one pass (see "Sinking arbitrarily deep, not just one
  level" above), `sinkCallH` for a call whose operands were `dup`'d
  (see "A `let` whose operands were `dup`'d first" above), and
  `skipUnrelatedLet` for sinking past an unrelated `let` (see "Sinking
  past an unrelated `let`" above). Also absorbs the former, separate
  `Test23SinkPastSelfDrop.idr`'s dedicated regression for the most
  serious bug this pass produced, a real miscompile rather than a
  leak (see "Not peeling through `var`'s own death" above):
  reproduces `refc-suite/buffer`'s own `TestBuffer.idr` shape (a chain
  of `IO ()` calls whose result is immediately discarded, followed by
  a branch reading an unrelated value) directly, independent of
  `Data.Buffer`.
- `tests/Test111Basics/Recursion.idr`/`tests/Test110Loop/SelfTailLoop.idr`/
  `refc-suite/buffer/TestBuffer.idr` -- existing tests (the first two
  via Prelude functions they transitively pull in) that caught three
  of the real bugs documented above; no dedicated new regression
  test needed for the first two since the existing full-suite run
  already exercises both shapes (the third, `TestBuffer.idr`'s own
  shape, got `Test22BranchSinking.idr`'s own absorbed former
  `Test23SinkPastSelfDrop.idr` case as a dedicated regression
  instead, since relying on `refc-suite` alone to keep catching it
  felt too indirect for the single most serious bug found here).
