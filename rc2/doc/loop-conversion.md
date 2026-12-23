# Tail-call loop conversion (`Compiler.RC2.Opts.Loop`, `Compiler.RC2.Opts.MutualLoop`)

Implementation notes for rc2's tail-recursion-to-`goto` machinery --
self-tail-calls, mutual tail recursion across two or more functions, and
the native-representation promotion layered on top of both. Written to
let a future session (or a future you) regain full context without
re-deriving the design or re-discovering the bugs already found and
fixed here. Companion to `doc/reuse-analysis.md` (the other
after-Phase-1+2 IR rewrite pass) and `doc/native-type-inference.md`
(the native/Boxed `Rep` machinery this document's own native-shadow
promotion builds directly on top of).

(This document absorbs what used to be three separate "(implemented)"
entries in `TODO.md` plus its own "Native-shadow eligibility stops at
bare top-level scalars" note -- moved here in full, since they describe
finished design/implementation, not an open gap. `TODO.md` keeps only a
short pointer.)

## The optimizations, and why each one exists

Idris2's own compiled IR represents *every* call uniformly: build a
closure, trampoline through it. For a recursive function, that means
every single iteration allocates a closure, fills in its argument
slots, and returns through a generic dispatch loop -- even though a
tail-recursive function's own "next iteration" is, semantically,
nothing more than "reassign my parameters and jump back to the top."

Two layered optimizations attack this, in the order they were built:

1. **Tail-call -> `goto`** (this document's main subject): a
   self-recursive tail call, or a tail call within a cycle of two or
   more mutually tail-recursive functions, compiles to reassigning C
   parameter variables and a plain `goto` back to the function's own
   top -- no closure allocation, no trampoline dispatch, per iteration.
2. **Native-representation loop-carried parameters** (built directly on
   top of (1), see its own section below): a loop parameter that's
   read as a native-context numeric operand *anywhere* in the loop body
   gets unboxed exactly once, at loop entry, instead of being
   re-boxed into a fresh heap value at every `goto` only to be
   immediately re-unboxed at the top of the next iteration.

Both are pure code-shape/representation changes -- neither one makes a
new ownership decision of its own; both reuse exactly what
`Compiler.RC2.RC`'s `annotate` (Phase 2) already decided about the
original, pre-conversion call. That reuse is what keeps each of these
passes small: getting ownership *right* was already solved once,
upstream; the job here is purely "don't disturb it while changing the
call's shape."

## Pipeline position

```
Lifted (Compiler.LambdaLift)
  -> Compiler.RC2.Opts.InlineCExp       (whole-program inlining, before lambda lifting)
  -> Compiler.RC2.RC.normalize     (Phase 1: ANF-style, native type inference)
  -> Compiler.RC2.RC.annotate      (Phase 2: ownership -- RDup/RDrop/RFree)
  -> Compiler.RC2.Opts.Reuse            (constructor-reuse-in-place)
  -> Compiler.RC2.Opts.ConAltNative     (native-shadow field caching)
  -> Compiler.RC2.Opts.MutualLoop       (mutual tail recursion -> one merged function -- this document)
  -> Compiler.RC2.Opts.Loop             (self-tail-call, incl. MutualLoop's own
                                     merged functions -> RLoop/RLoopContinue,
                                     plus native-shadow promotion -- this document)
  -> Compiler.RC2.Opts.Sink             (branch-local sinking, see doc/branch-sinking.md)
  -> Compiler.RC2.Opts.DualABI          (worker/wrapper synthesis, call-site rewrite)
  -> Compiler.RC2.Emit             (purely mechanical RCExp -> C)
```

`MutualLoop` runs *before* `Loop`, not after, and this ordering is the
crux of `MutualLoop`'s entire design (see its own section below): by
the time `Loop` ever sees a `MutualLoop`-merged function, every one of
its internal transitions (self- or cross-member alike) is already an
ordinary tail call to *itself* -- indistinguishable, from `Loop`'s point
of view, from a hand-written self-recursive function. `Loop` needed
zero special-casing to also convert `MutualLoop`'s own output; that's
not an accident, it's the specific property `MutualLoop` was designed
to produce.

## IR shape: `RLoop` / `RLoopContinue`

```idris
RLoop         : FC -> (loopParams : List (LocalId, Rep)) -> (initial : List RCLocal) -> (prologueDrop : List LocalId) -> RCExp -> RCExp
RLoopContinue : FC -> List RCLocal -> (postDrop : List LocalId) -> RCExp
```

`RLoop` wraps a whole tail-recursive loop: `loopParams` are this loop's
own carried locals, each with its **own** `Rep`, independent of
whatever representation the *enclosing function's* own top-level
parameters use (always Boxed, per the external calling convention);
`initial` supplies each one's starting value (same order, same length),
evaluated once, in the *enclosing* scope, before the loop itself ever
runs. `body` is then evaluated repeatedly -- an `RLoopContinue` reachable
from it in tail position supplies new values for the next iteration and
jumps back to the top; any other tail-position value exits the loop and
becomes the whole `RLoop` node's own result. Only ever produced by
`Compiler.RC2.Opts.Loop`; `RC.idr`'s own Phase 1/2 never construct either
node.

`RLoop`'s own `prologueDrop`: every enclosing-function top-level
argument that got a native shadow in this loop (see "Native-shadow
promotion" below) and is therefore, once the shadow declarations run,
guaranteed dead in its own original Boxed form. `applyLoop` computes
this once and carries it as data, mirroring `Compiler.RC2.Opts.Reuse`'s own
`dupOnShared` (a decision made once at IR-construction time rather
than re-derived at emission time). Not necessarily every shadowed
param's own original: one whose worker signature `Compiler.RC2.Opts.DualABI`
later promotes to native as well never had a genuine Boxed value there
in that worker's own rendering -- which is exactly why this list,
unlike `initial`/`loopParams`, is one of "`stripOwnership`" (below)'s
own targets: `synthesizeWorker` must filter any promoted id out of it
the same way it would an ordinary `RDrop`'s var list, or the worker
would double-drop/drop-a-native a value its own signature no longer
boxes.

`RLoopContinue`'s own `postDrop` -- every Boxed argument that needs
reading natively to feed a shadow-promoted loop param position -- is
documented in "Bugs found and fixed" #5 below, where the leak its
absence caused is the reason the field exists.

### Why this shape, and not something simpler

An earlier design iteration used a flat `isLoop : Bool` field on
`MkRCFun` plus a scattered `RSelfTailCall` node standing in for each
converted call -- i.e. no explicit "this is the loop" boundary at all,
just a flag on the function and markers at each jump-back site. That
design could only ever express "the whole function body is Boxed, and
some tail calls become `goto`s" -- it had no way to say "*this specific
loop parameter* has its own representation, distinct from the
function's own calling convention," because there was no IR-level
concept of "the loop" as a thing with its own identity separate from
the enclosing function.

Native-shadow promotion (next section) needs exactly that: a
loop-carried parameter's *native* representation only holds while
control stays inside the loop -- the function's own entry point (a call
from outside) and exit point (the loop's own final value) both still
need the ordinary Boxed value. Two designs were considered for
expressing this before `RLoop`/`RLoopContinue` was settled on:

1. **Unbox once at function entry, keep native throughout, rename the
   shadowed variable's id everywhere it's used.** Rejected: blindly
   substituting `RCLoc p -> RCLoc shadowId` across the whole function
   body, without also touching anything else, corrupts the *existing*
   ownership annotations `annotate` already computed for `p` (its own
   `postDrop` entries, standalone `RDrop`/`RDup` nodes -- all sized and
   placed for a value that gets read from multiple *Boxed*-context
   sites, an assumption the substitution alone doesn't fix) --
   and does so silently, producing code that type-checks and even often
   runs, but leaks or double-frees under the right input. (This turned
   out to be a real risk, not a hypothetical one -- see "Bugs found"
   below: even the *narrower*, properly-scoped version of this rewrite
   this document describes needed a dedicated ownership-stripping step
   to get right.)
2. **Make box/unbox explicit IR nodes, treated as ordinary
   operand-consuming/producing nodes like `ROp`, and let Phase 2's
   existing `annotate` machinery decide their ownership the same way it
   already decides everything else's.** This is architecturally
   appealing (zero new ownership logic anywhere) but requires this
   decision to be made *during* Phase 1, before `annotate` ever runs --
   and Phase 1 has no concept of "this is a loop" at all (loop
   detection is a structural property of tail positions, discovered by
   a *later*, dedicated pass, deliberately kept separate from ANF
   normalization). Doing this properly would mean folding loop
   detection into Phase 1 itself, a much larger restructuring than the
   rest of this work, and was set aside as out of scope for this
   iteration (see `TODO.md`'s "Dual calling convention" -- the general,
   any-call-boundary version of "let native representations cross a
   boundary" remains unimplemented for exactly this class of reason).

`RLoop`/`RLoopContinue`'s split resolves this without either cost:
"runs once" (`initial`, evaluated in the *enclosing* scope, still
talking about the original Boxed parameter) and "repeats" (`body`,
talking about the loop's own params, each with its own `Rep`) become
two structurally distinct positions in the IR itself. A late pass (this
one) can then make the promotion decision *after* `annotate` has
already run, and correctness reduces to two well-scoped, mechanical
steps -- a whole-tree rename plus a targeted ownership strip -- rather
than needing Phase 1 to know about loops at all. See "Native-shadow
promotion" below for exactly how those two steps work and why they're
sufficient.

## `Compiler.RC2.Opts.Loop`: self-tail-call conversion

### `mapTailAppNames` -- the shared tail-position walk

```idris
mapTailAppNames : (FC -> Name -> List RCLocal -> Maybe RCExp) -> RCExp -> (Bool, RCExp)
```

Rewrites every tail-position, non-lazy `RAppName fc Nothing n args` leaf
for which `f fc n args` returns `Just e'`, substituting `e'` in its
place. "Tail position" here is the *exact* structural set
`Compiler.RC2.Emit`'s own `TailPositionStatus` (`Compiler.RC2.Emit.Util`)
threading already visits when lowering to C: `RLet`'s body; `RDup`/`RDrop`/`RFree`/
`RReleaseReuse`/`RReuseOffer`'s continuation; `RCmpCase`'s two
branches; `RConCase`/`RConstCase`'s alts and default. Operand positions
(`RCon`'s args, `ROp`'s operands, `RApp`'s own callee/arg, an
`RAppName`'s *own* arguments, ...) are never visited -- a call sitting
there isn't in tail position and must keep going through the ordinary
calling convention regardless of what `f` says.

Defined once, in `Loop.idr`, and shared by `Compiler.RC2.Opts.Loop` itself
(`f` matches only the enclosing function's own name) and
`Compiler.RC2.Opts.MutualLoop` (`f` matches any member of a whole
mutually-recursive group). This sharing isn't just deduplication --
it's a correctness requirement: if the two passes' own notions of "tail
position" ever disagreed, one pass could convert (or skip) a call the
other pass's `TailPositionStatus`-driven emission logic wouldn't agree
is a tail position, silently miscompiling.

### `applyLoop` -- the wrapping decision

```idris
applyLoop : Name -> RCDef -> RCDef
```

Given a definition's own name (threaded in explicitly by `RC2.idr`'s
`toRCDefs`, since `RC.idr` never carries a definition's own name
through Phase 1/2): runs `mapTailAppNames`, matching only calls that
target `self`, replacing each with `RLoopContinue fc args'`. If none
were found, the body passes through unchanged. If any were found, the
whole (rewritten) body gets wrapped in one `RLoop` -- and this is also
where native-shadow promotion happens, described next.

Scope, matching `mapTailAppNames`'s own restrictions: self-only (mutual
recursion is `MutualLoop`'s job, see below) and calls under a
`LazyReason` are excluded (conservative, not investigated further).
Ownership for the *wrapping* itself is completely unaffected -- `annotate`
already decided the right dup/move behaviour for the `RAppName`'s own
arguments before this pass ever runs, exactly as for a call to any
other function; converting the call's *shape* doesn't change what
should happen to its operands. Any `RDup`/`RDrop`/`RFree`/
`RReleaseReuse` wrapping the `RAppName` is left in place untouched;
only the terminal `RAppName` node itself is ever replaced.

### Native-shadow promotion

The second half of `applyLoop`: for each of the function's own
top-level parameters, decide whether it's worth promoting from `RBoxed`
to a fresh native shadow, and if so, rewrite the loop body accordingly.

**Eligibility (`nativeArgType`/`nativeArgTypes`)**: a parameter `p` is
eligible if the (already tail-call-rewritten) body reads it as a
native-context operand *consistently at one `PrimType`* -- specifically,
either as an operand of a fused `RCmpCase` (always native, regardless
of context), or as an operand of an `RLet`-bound `ROp` whose *own*
`Rep` is `RNative`/`RInlineNative` (a Boxed-*result* `ROp`'s own
operands are read Boxed too, via `emitRC`'s own `ROp` case -- they
don't count). These are the *only* two places `Compiler.RC2.Emit` ever
reads an operand via `Compiler.RC2.Emit.Util`'s `rcVarToNativeC` rather
than `rcVarToBoxedC`; the
eligibility scan is deliberately defined in exactly those terms so it
can never diverge from what Emit actually does. `nativeArgTypes` walks
the *whole* tree (not just tail positions -- an operand can appear
anywhere), collecting every such type into a `SortedSet`;
`nativeArgType` accepts only a *singleton* result (never read natively,
or read at conflicting types, both conservatively leave the parameter
`RBoxed`).

`opNativeUsesThrough` exists because an `RLet`'s own `value` isn't
always a bare `ROp` -- `annotate` (Phase 2) routinely wraps a
multiply-used operand's value in a leading `RDup` (or, less commonly,
`RDrop`/`RFree`/`RReleaseReuse`), the exact same shapes
`Emit.idr`'s own `emitNativeValue` already has to peel through before
it reaches the actual operation. **This was a real bug during
development, not a hypothetical**: an earlier version of the
eligibility scan pattern-matched `value` directly against `ROp`,
missing every parameter that happened to be `dup`'d before its own
arithmetic use (i.e. any parameter used more than once) -- see "Bugs
found" below for how this was diagnosed.

**Rewrite, once a set of eligible `(p, ty)` pairs is known**:

1. `assignShadowIds` mints one fresh id per eligible parameter,
   starting one past the highest id already used anywhere in the
   definition (`args` plus every `RLet`/`RConAlt`-bound id in the
   rewritten body, via `collectBoundIds`) -- a plain arithmetic
   maximum, not a `Core`-threaded counter, since this whole pass stays
   a pure function of one definition at a time (contrast with
   `MutualLoop`'s own `FreshId`, which genuinely needs to be threaded
   across the whole program).
2. `renameRCExp` (see below) substitutes every occurrence of each
   promoted parameter's original id with its fresh shadow id,
   uniformly across the whole body -- **every** occurrence, not just
   the ones inside native-context reads: a Boxed-context use (a
   constructor field, a call argument, the loop's own eventual return
   value) gets redirected too, and correctly so -- `rcVarToBoxedC` on
   a native-Rep'd local boxes it fresh on the spot, so a redirected
   Boxed-context read still produces the right *value*, just via a
   fresh allocation rather than sharing the original object's identity
   (a real but acceptable trade-off, not a correctness issue). This
   blanket rename now applies only to loop-*carried* parameters; a
   loop-*invariant* one only has its native-context reads redirected
   (see "Reusing the original Boxed value" below).
3. `stripOwnership` (see below) removes the now-stale ownership
   bookkeeping `annotate` had computed for the *original* parameter,
   keyed off the *shadow* ids (post-rename).
4. `loopParams` is built by mapping over the function's own `args`:
   an eligible parameter contributes `(shadowId, RNative ty)`; every
   other parameter contributes `(p, RBoxed)` unchanged (reusing its
   own id -- this is what lets `Compiler.RC2.Emit`'s `declareLoopParam`
   skip declaring it at all, see below). `initial` is *always*
   `map RCLoc args` regardless -- every loop param's starting value
   genuinely comes from reading the original, always-Boxed parameter;
   `Compiler.RC2.Emit`'s `declareLoopParam` does the (skipped, for an
   unchanged `RBoxed` param) unboxing conversion.

### Loop-invariant parameter elision

Found while reading `--directive dumprcexpr` output for an external
package's own hot loop (see `rc2/BENCHMARKS.md`'s 2026-08-18 entry): a
loop-carried parameter that never actually changes across any
iteration was still showing up in `loopParams`/`initial`/every
`continue`'s own `args`, indistinguishable in the dump from one that
genuinely varies. The motivation here is IR *accuracy*, not raw speed
(Compiler.RC2.Emit's own `zip`-based lowering happens to also shrink as
a direct consequence, but that's a side effect, not the point) -- a
reader of the `.rcexpr` dump should be able to trust that `loopParams`
lists exactly the values a loop actually reassigns.

**Detection**: as first built, this ran after `applyLoop`'s native-shadow
promotion (steps 1-4 above); it now runs *before* any renaming, on the
tail-call-converted body -- see "Reusing the original Boxed value for a
surviving Boxed-context read" below, which also explains why that gives
the same answer. Either way, `collectContinueArgs` walks the
body collecting every `RLoopContinue`'s own `args` list (same tree
shape `fillLoopContinuePostDrop` itself already walks -- one function,
one `RLoop`, by construction, so there's never a nested one to worry
about). `invariantLoopParamIds` then folds over all of them: starting
from "every position is invariant" and, for each collected `args` list,
ANDing in "does this continue supply *this exact same local* (`RCLoc`
of the loop param's own id) at this position" -- a position
survives only if literally every continue agrees. Boxed and native-
shadowed positions are checked identically; nothing here distinguishes
them.

**Rewrite**: a survivor gets removed from `loopParams`/`initial` (via
`elideInvariantContinueArgs`, same tree-walk shape again, dropping the
corresponding slot from every `RLoopContinue`'s own `args`) and handled
one of two ways depending on whether it had been native-shadowed:

- **Stayed Boxed**: nothing further to do. Its own id is already, and
  remains, the enclosing function's own top-level argument -- readable
  directly from anywhere in the loop body without any declaration at
  all (the exact same "no redeclaration needed" case
  `Compiler.RC2.Emit`'s `declareLoopParam` already special-cases for an
  ordinary unchanged `RBoxed` loop param, see the "Emission" section
  below -- an elided Boxed param just means that special case now also
  applies to something that's no longer even nominally a loop param).
- **Native-shadowed**: hoisted into a one-time `RLet` pair wrapping the
  *whole* `RLoop` -- `RLet emptyFC sid (RNative ty) (RV emptyFC (RCLoc
  p)) ...`. This is not a new IR shape invented for this pass: it's
  `Compiler.RC2.Opts.ConAltNative`'s own `shadowAltFields` idiom (see that
  module's own doc, and its worked example in `doc/reading-the-ir.md`)
  for caching a native read of a Boxed value exactly once, reused
  verbatim -- only the thing being wrapped (a whole loop, rather than
  one `case` alt's own body) differs. `prologueDrop` excludes these ids
  (their own drop is now handled by this wrapping, not the
  batch-discharged `prologueDrop` list `Compiler.RC2.Emit`'s
  `emitLoopInto` still handles for every remaining, genuinely-varying
  shadowed param). What follows `p`'s own read here -- an unconditional
  `RDrop` right away, or something more involved -- depends on whether
  `p` is *also* read in a Boxed context anywhere in the loop; see
  "Reusing the original Boxed value for a surviving Boxed-context read"
  below.

No MutualLoop-arity-padding NULL hazard here (contrast
`Compiler.RC2.Emit`'s own `declareLoopParam`, which needs an explicit
NULL guard for exactly this reason -- see its own doc comment):
`invariantLoopParamIds` only accepts a position where *every* continue
supplies the same real local, so a position ever fed `RCNull`/`[__]` on
even one transition (`Compiler.RC2.Opts.MutualLoop`'s own trailing-slot
padding, see that module's own section below) fails the check outright
and is never a candidate for elision.

**DualABI interaction**: `Compiler.RC2.Opts.DualABI`'s own `paramEligibility`
used to pattern-match `RLoop` directly at the top of a body and `zip`
`argIds` against its `loopParams` positionally, relying on the two
always being the same length. Elision breaks that invariant, so
`paramEligibility` now peels through a leading `RLet` chain
(`findLoopThroughLets`) before checking for a nested `RLoop`, and looks
each parameter up by id (`SortedMap`) rather than by position -- an id
missing from both the peeled `RLet`s and `loopParams` correctly reads
as "not native" (an elided Boxed parameter was never native to begin
with). `DualABI`'s other two `RLoop`-aware functions
(`tailValueReps`/`applyCallSiteRewriteBody`) needed no change at all --
both already recurse generically through an arbitrary `RLet`/`RDrop`
prefix on their way to whatever's inside, so the new wrapping shape is
already exactly what they expect.

#### `renameRCExp` -- whole-tree substitution

```idris
public export
Renaming : Type
Renaming = SortedMap LocalId LocalId

export
renameRCExp : Renaming -> RCExp -> RCExp
```

A pure, meaning-preserving substitution over *every* `RCLocal`
occurrence and every bound id in a tree (unlike `mapTailAppNames`, not
restricted to tail positions -- a bound id or a read can appear
anywhere). Doesn't add or remove any `RDup`/`RDrop`/`RFree`/
`RReleaseReuse`/reuse-related node, just relabels what they (and every
read) refer to -- existing ownership nodes move to the new id along
with their target, unchanged in shape. `Renaming` is `public export`
specifically so a caller in a different module can write `SortedMap
Int Int` values directly against its exact underlying type without an
opaque-type unification failure (this bit -- `export` alone wasn't
enough -- see "Bugs found" below for the exact compile error it
produced).

Originally private to `Compiler.RC2.Opts.MutualLoop` (which needs it for its
own per-member id renaming, see below); moved here specifically so both
`MutualLoop` and this module's own native-shadow rewrite share one
definition instead of two hand-synchronized copies. `MutualLoop.idr`
already imports `Compiler.RC2.Opts.Loop`, so this
didn't introduce any new module dependency -- it just relocated
existing code along an edge that already existed.

`collectBoundIds : RCExp -> List Int` lives right beside it for the
same reason (`MutualLoop`'s own `buildGroup` needs "every locally-bound
id in a body" to know which internal ids need fresh names alongside a
member's own top-level parameters; this module's own `applyLoop` needs
it to pick a starting point for fresh shadow ids that can't collide
with anything already in scope).

#### `stripOwnership` -- removing a promoted parameter's stale bookkeeping

```idris
stripOwnership : SortedSet LocalId -> RCExp -> RCExp
```

(`stripOwnershipWith False`, `Rewrite.idr`; the same walk with `True` also filters a `reuseOffer`'s
`dupOnShared`/`dropOnUnique`, which `DualABI`'s struct case wants.)
Removes every `RDup`/`RDrop`/`RFree` target, and every
`postDrop`/`prologueDrop` entry of every node that has one (`mapPostDrops`), naming one of `ids` (the *shadow* ids,
post-rename -- not the original parameter ids, since by the time this
runs every value-reading occurrence has already been redirected to the
shadow). A native value never needs reference-count bookkeeping at all
-- there's no refcount header on a raw C scalar to pass to
`idris2rc2_dup`/`idris2rc2_drop`/`idris2rc2_free` -- so whatever
`annotate` originally decided about the *original*, still-Boxed
parameter's own dup/drop lifetime (back when it was read from multiple
Boxed-context sites across the loop body) no longer applies and must be
removed outright, not merely left in place.

**Why this is safe**: precisely because every *other* occurrence of the
promoted parameter was already redirected to its shadow by the
accompanying `renameRCExp` call, run *before* this. There is no
surviving Boxed read anywhere in the tree that still needs the drop
being removed -- if there were, this step would be unsound; the ordering
(rename first, strip second, both keyed to the same shadow-id set) is
what makes the two steps compose into a correct whole.

**Why `RCon`'s own field arguments, an `RConCase`/`RConstCase`
scrutinee, and `RReuseOffer`'s own `sc`/`dupOnShared` are deliberately
*not* touched** (`renameRCExp` still substitutes the id in them, same
as everywhere else -- only their *ownership* bookkeeping is a distinct
concern from this function's job): a parameter eligible for native
shadowing (an `ROp`/`RCmpCase` operand -- i.e. a numeric type) and a
parameter pattern-matched or reuse-checked as a constructor are
mutually exclusive *at the Idris type level* -- a single Idris-level
value can't simultaneously be a native-eligible scalar and an ADT
subject to constructor dispatch -- so a shadowed id is never one of
those to begin with. And a shadowed id stored into a constructor field
just gets boxed fresh on the spot by `rcVarToBoxedC`, correctly, with
no bookkeeping node of its own to strip.

`RConstCase`'s scrutinee deserves a second look, though, because it
*can* legitimately be a native-eligible numeric type (unlike
`RConCase`, which only ever matches a constructor/ADT shape) --
pattern-matching a loop counter against a literal (`case n of 0 =>
...`) is exactly this shape, and exactly the case `BenchLoop.idr`'s own
`sumTo` hits. `stripOwnership` correctly leaves this alone (there's no
ownership node attached to a scrutinee position itself to strip), but
this is also precisely the gap that produced a real emission-side bug
-- see "Bugs found" below.

#### Reusing the original Boxed value for a surviving Boxed-context read

Promoting an invariant parameter used to mean `renameRCExp` redirected
*every* occurrence -- native-context reads and Boxed-context ones
alike -- to the fresh shadow, so a Boxed-context read that survived
promotion had no reference to the original left to `dup`, and
`Emit.idr`'s `rcVarToBoxedC` always paid for a fresh `nativeMk`
reallocation instead (see `TODO.md`'s own "reboxing a native-shadowed
value always allocates fresh" entry). Fixed the same way
`Compiler.RC2.Opts.ConAltNative` fixes the identical problem for a
destructured field (see `rc2/doc/con-alt-native.md`'s own "Reusing the
original Boxed field" section) -- but with one deliberate difference
in the ownership rule, forced by a real shape ConAltNative never has to
deal with.

**Detection is moved earlier, ahead of any renaming at all.**
`invariantLoopParamIds`/`collectContinueArgs` (above) turn out to ask a
purely *structural* question -- does every continue supply this exact
same id, unchanged, at this position -- that doesn't actually depend on
whether that id has since been renamed to a shadow. Run instead on
`body'` directly, right after tail-call conversion and before any
`renameRCExp` touches it, the answer is identical either way. This
matters because it lets eligible parameters be split into two disjoint
groups *before* any rewriting happens: genuinely loop-*carried* ones
(unchanged, still get the original blanket `renameRCExp`+`stripOwnership`
treatment -- see `TODO.md`'s own note on why a loop-carried shadow's
own Boxed-context reuse isn't attempted), and *invariant* ones, which
instead only have their native-context occurrences redirected
(`markInvariantNative`, mirroring `NativeUse.idr`'s own `nativeArgTypes`/
`opNativeUsesThrough` walk exactly but rewriting instead of
collecting) -- any surviving Boxed-context occurrence is left on the
original parameter id, dealt with next.

**Why never *move*, only ever `dup`.** `ConAltNative`'s own
`reannotateFieldOwnership` uses the same "first occurrence moves, later
ones dup" rule `RC.idr`'s own `annotate` does, safe there because a
destructured field's own alt body runs at most once, total, per
enclosing call. A loop-invariant parameter's own surviving Boxed-context
read can instead sit on the loop's own *continue* path -- the exact
same textual occurrence re-executed once per iteration. Moving on the
first (textually) iteration's own use would hand the parameter's only
live reference away; a later iteration's own attempt to read the same,
now-effectively-freed local would be a use-after-free the moment the
callee that received the move has actually dropped it. So every
surviving Boxed-context occurrence is instead `dup`'d unconditionally
(`dupInvariantBoxed`, `RC.idr`'s own `splitBorrows`-shaped args-list
walk but with no `owned` state to consult -- there's no single "first"
occurrence whose own move would ever be safe), and the parameter's own
single release is deferred until the whole rest of the loop has
finished evaluating: `withHoistedExprs`'s own result is bound to a
fresh `resultVar` first (the same bind-then-drop-then-return shape
`RC.idr`'s own `dropDeadLet` uses for an ordinary dead Boxed local), so
`p`'s own drop runs exactly once regardless of how many iterations
actually took the arm reading it. A parameter with no surviving
Boxed-context occurrence at all keeps the original, simpler shape (an
unconditional `RDrop` immediately after the shadow read) -- no
`resultVar` needed.

**One correctness bug found landing this, caught the same way every
`RCExp`-walking function in this codebase eventually finds one --
`RCExp.idr`'s own `countUsesR`, used to check whether a parameter has
any surviving occurrence at all, had no `RLoop`/`RLoopContinue` case.**
It was designed for Phase 2 (`RC.idr`'s own `annotate`), which never
sees an `RLoop` -- `Compiler.RC2.Opts.Loop` produces the first one strictly
afterward -- so its own catch-all silently returns zero for a tree that
already contains one, exactly what `wrapInvariantShadows` hands it
(`acc` there is almost always the `RLoop` itself, or an `RLet` chain
wrapping one). Every parameter with a real, live Boxed-context read
*inside* the loop's own body was invisible to this check, and got
dropped immediately instead -- a real, `valgrind`-confirmed crash
(`malloc(): unaligned tcache chunk detected`) caught via
`tests/Test110Loop/LoopInvariantParam.idr`'s own `sumWithBoxedContinuePath`/
`sumWithBoxedExitOnly` during development. Fixed with a
dedicated `usesInvariant` (`Loop.idr`'s own local copy of
`countUsesR`'s logic, `RLoop`/`RLoopContinue` cases added) rather than
extending `countUsesR` itself, the same "re-declare locally instead of
widening a shared function's own contract" choice `assignShadowIds`
already makes.

*Since #424:* the walks of locals are written on `RCExp.nodeRefs`, so `countUsesR` sees `RLoop`/`RLoopContinue`
itself, and `usesInvariant` is `namedAnywhere` (a local named in any kind of position, a `postDrop` included).
The separate name stays because the question is a different one: any mention at all, binders ignored.

A second, distinct bug found alongside the first: `dupInvariantBoxed`
itself also had no `RLoop`/`RLoopContinue` case (its own comment
claimed, wrongly, that this pass "runs strictly before
Compiler.RC2.Opts.MutualLoop/Compiler.RC2.Opts.DualABI ever produce one" --
true, but irrelevant, since `applyLoop` itself already produced one by
the time `dupInvariantBoxed` runs on `acc`). Without it, a
Boxed-context occurrence sitting inside the loop's own body was simply
never reached at all, leaving it un-`dup`'d while the parameter's own
release still ran unconditionally after the loop -- a use-after-free
on whichever iteration actually took that arm. Fixed by adding both
cases, recursing into the loop's own `body` (and, defensively,
`initial`/`prologueDrop`/a continue's own `args`, though `p` is never
expected to actually appear there in practice -- `markInvariantNative`
already redirects those to the shadow id wherever `p` itself is
invariant).

### Loop-invariant expression hoisting

A natural follow-on question once parameter elision existed: what about
an *expression* inside the loop body, not just a top-level parameter,
whose value never actually changes across iterations? Idris2 is a
strict language, and `ROp`(arithmetic)/`RCon`(constructor construction)
are the only two `RCExp` shapes that can *never* carry an observable
side effect (a genuine effect always routes through `RExtPrim`, with
its own `%World`-token threading) -- so, in principle, either shape
should be hoistable out of the loop entirely whenever every one of its
own operands is itself loop-invariant. (An integer division can still
trap, which the sections below take care of.)

**Scope: every arm of the loop body.** The scan walks the
straight-line `RLet` chain from the loop's own top and recurses into
every arm of each branch (`RConCase`/`RConstCase`/`RCmpCase`) it meets.
An expression inside one arm may not run on a given iteration, or at
all, so hoisting it changes how often it runs, and may make it run
where it never did. That is harmless only for an operation that cannot
trap and has no ownership effects, which is what the exclusions below
enforce (see "Detection" below): a native result (so no stale `drop`
in another arm), no `postDrop`, no `Div`/`Mod` with a divisor that
might be zero, and no `Crash`.

**Detection (`isInvariantExpr`)**: given `variant` -- the *final*,
post-elision `loopParams`' own set of ids -- an `RLet`'s own `value`
(peeled through the same leading `RDup`/`RDrop`/`RFree`/
`RReleaseReuse` shapes `opNativeUsesThrough` already peels) qualifies
if it's a bare `ROp`/`RCon` whose every `RCLocal` operand is *not* a
member of `variant`. Nothing else needs computing: post-elision,
anything not in `loopParams` is, by construction, already a
loop-external value -- a plain top-level argument, or something this
same pass (or the elision pass before it) has already hoisted -- so a
single membership check against the *final* `loopParams` is a complete
invariance test, no separate fixed-point dataflow pass needed. Two
further exclusions, both conservative: `ROp`'s own `lazy` field must be
`Nothing` (a deferred/`Lazy` operation's evaluation *timing* is itself
observable, outside the "strict evaluation, position doesn't matter"
reasoning above), and `RCon`'s own `reuseFrom` must be `Nothing` (a
reuse candidate is tied to a specific `RReuseOffer`'s own per-iteration
runtime uniqueness check, not something this pass has any business
relocating). Two more: an `ROp` with a non-empty `postDrop` stays put
(the drop would run ahead of the arms that still read the operand), and
a `Div`/`Mod` is hoisted only with a literal divisor other than 0 and
-1 (`opCannotFail` in `Util`), because the guard that protects a variable divisor
(`if y == 0 ...`) stays behind in the loop and the hoisted division
would trap before it, with `SIGFPE`. `Crash` is kept out for the same
reason; Double division never traps and stays eligible. Prelude's `div` is unaffected: its
zero check sits inside the `RLet` value, which the scan does not enter.
`prim__div_Int` and `prim__mod_Int` are the cases that reach this
(`sumDivGuarded`/`sumModGuarded` in `LoopInvariantParam.idr`).

**The native-result exclusion, found the hard way, essential for
soundness**: hoisting is *only* safe when the binding's own declared
`Rep` is `RNative`/`RInlineNative` -- never `RBoxed`. The reasoning
above (operands are safe to keep reading past their own original
position) says nothing about the hoisted binding's own *result*. A
`Boxed` result has its own, separate liveness story *inside the loop
body*, invisible to a scan that stops at the first branch: if that
result is only actually used on one arm of the branch immediately
following the prefix (e.g. only on the loop's own exit value, never on
the arm that keeps looping), `Compiler.RC2.RC`'s own `annotate` already
placed a `drop` at the top of the *other* arm -- the one that doesn't
use it, "at most one `RDrop` per branch entry" being the whole
ownership system's own standing convention. That drop sits past this
pass's own scan boundary. Hoist the construction out from under it and
that drop goes stale: what used to release a fresh, freshly-allocated,
per-iteration value now double-frees the *one*, shared, hoisted value
on every iteration that takes the non-using arm. This was reproduced
directly while implementing this pass -- a `Boxed`-`Rep` invariant
`RCon` used only on the loop's exit arm crashed with `malloc():
unaligned tcache chunk detected`, `valgrind`-confirmed as a genuine
double-free, before the `isNativeRep` guard existed (see
`tests/Test110Loop/LoopInvariantParam.idr`'s own absorbed former
`Test21BoxedInvariantNotHoisted.idr` case, a permanent regression test
for exactly this shape). A native result sidesteps the entire issue
structurally: native values are never dup'd/dropped anywhere in this
runtime, so no branch can ever hold a stale drop for one. In today's
type system this means `RCon` hoisting, while implemented and correct,
essentially never fires in practice (a general ADT construction is
always `Boxed`) -- reaching the cases that would actually benefit needs
the same "look into, and adjust, the branch that doesn't use it"
machinery as the still-open single-branch-case-hoisting gap above, not
attempted here.

**Rewrite (`hoistInvariantPrefix`)**: walks the prefix once, threading
`variant` forward -- a non-hoisted `RLet`'s own `var` gets added to it
(conservatively: anything depending on a non-hoisted binding must
itself stay put, since that binding's own computation still only
happens inside the loop); a hoisted one's `var` is deliberately *not*
added, so a later prefix binding that depends only on it remains
eligible too, in the same single pass (no fixed-point iteration
needed, mirroring parameter elision's own reasoning one level up).
Returns the hoisted `(id, Rep, value)` triples in their own original
relative order alongside the rewritten remainder. `applyLoop` wraps the
final `RLoop` in one `RLet` per hoisted triple -- reusing the plain
`RLet` node directly, no new IR shape -- nested *inside* the existing
invariant-shadow-parameter `RLet`s (see the section above), since a
hoisted expression may itself read one of those (e.g. a native-shadowed
invariant parameter's own shadow id, exactly `bound = limit * 2` in
`tests/Test110Loop/LoopInvariantParam.idr`'s own worked example -- its
loop-invariant-expression-hoisting coverage, merged in at the end of
that file).

## `Compiler.RC2.Opts.MutualLoop`: mutual tail recursion

### The problem `RLoop`/`RLoopContinue` alone don't solve

`Compiler.RC2.Opts.Loop` only ever recognizes a tail call targeting the
*enclosing function itself*. Two (or more) functions that tail-call
each other in a cycle -- the textbook example being `isEven`/`isOdd` --
have no such self-call anywhere; each one's own tail call targets a
*different* function. Extending `RLoop`/`RLoopContinue` to somehow span
multiple named functions was considered too large a change to the core
IR shape for what's fundamentally a code-generation-time
transformation, not a new runtime concept.

### The design: merge the cycle into one function

Rather than inventing new IR, this pass synthesises, for each group of
`>= 2` functions that mutually tail-call each other, a single new
merged function whose body is a plain `RConstCase` switching on a small
integer tag -- one alt per original group member -- and rewrites
*every* tail call within the group (self- or cross-member alike) into
an ordinary tail call to that merged function itself, carrying the
target's tag and (padded) arguments. From that merged function's own
point of view, every one of those is now just a plain self-tail-call --
exactly the shape `Compiler.RC2.Opts.Loop` (which runs immediately
afterward) already knows how to turn into a `goto`. This is the whole
reason `MutualLoop` runs *before* `Loop`, not after, or as some
integrated part of it: `Loop` needs **zero** new logic to also handle
merged mutual recursion, because by the time it sees the merged
function, the problem it's solving is identical to the one it already
solves.

Each original member's own top-level name keeps working as a normal,
independently-callable function (for external callers, and for any
*non*-tail use -- e.g. being passed around as a closure, which
`Test110Loop/SelfTailLoop.idr` specifically exercises) -- it becomes a thin
wrapper that just calls the merged function once with its own tag and
arguments and returns whatever comes back.

Because all of rc2's own calling convention is uniformly `Value*`, the
merged function's parameters are just `tag` and a set of slots -- every
ordinary `RCLocal`, nothing backend-specific. Each member parameter is
classed by the native type `Compiler.RC2.Opts.Loop` would promote it to on
its own member (`callArgOrOpNativeType`, against a callee table built
before merging), or `Nothing`, and parameters share slots by position
only within one class: the slots are, per class, as many as the most
any one member has of that class. A member only ever reads its own
slots, and every caller (wrapper or in-group transition) fills every
other slot with `RCNull`. A native class's values all have its type, so
promoting its slot is sound; a `Nothing` slot may hold values of
different types, so `applyMutualLoop` hands it to Loop as never to be
promoted. (See "Bugs found" 8 for the sharing this replaced.)

### Cycle detection: Tarjan's SCC, not just direct pairs

`tailCallTargets` (a read-only sibling of `Loop.idr`'s own
`mapTailAppNames`, over the *same* structural notion of tail position
-- same correctness requirement as discussed above, the two must never
disagree) collects, for a single definition, the set of names any tail
call targets. `buildGraph` turns this into a `Graph = SortedMap Name
(SortedSet Name)` restricted to edges between definitions the pass
itself is considering (i.e. `MkRCFun`s only). `tarjanSCCs` is a
straightforward iterative-with-explicit-state (`TState`, to stay within
Idris2's own totality/stack constraints rather than a naive recursive
Tarjan) implementation of Tarjan's strongly-connected-components
algorithm over that graph. Using SCCs rather than only looking for
direct pairs is what lets `applyMutualLoop` find *indirect* cycles too
(`A -> B -> C -> A`, not just `A -> B -> A`) -- `Test110Loop/SelfTailLoop.idr`'s
own `cycleA`/`cycleB`/`cycleC` group specifically exercises this. Only
components of size `>= 2` are merged; a size-1 component is just an
ordinary (possibly self-recursive) function, already `Compiler.RC2.Opts.Loop`'s
job, and this pass leaves it alone entirely.

### `buildGroup` -- synthesising one merged function

For one SCC (`groupNames`):

1. Order members deterministically (`SortedSet.toList`, sorted by
   `Ord Name`) so tag assignment doesn't depend on SCC-traversal order
   -- a stability property that matters for reproducible output, not
   correctness.
2. Classify every member parameter by the native type `Compiler.RC2.Opts.Loop`
   would promote it to on its own member (`callArgOrOpNativeType`), or
   `Nothing`; `slotCount` = the sum, over classes, of the most
   parameters of that class any one member has ("Bugs found" 8).
   `tagOf : SortedMap Name (Int, List Nat)` assigns each member a small
   integer tag, `0..length members - 1`, and the slot position of each
   of its parameters (its class's offset plus the number of earlier
   same-class parameters).
3. Mint a fresh merged function name (`freshName`, avoiding collision
   with every name already in the whole program) and fresh ids for the
   tag parameter (`tagId`) and each shared argument slot (`slotIds`,
   `slotCount` of them).
4. For each member, build its own `RConstAlt`:
   - `collectBoundIds` finds every id the member's own body binds
     internally (besides its own top-level parameters, handled
     separately below); `freshId` mints one fresh replacement per such
     id.
   - A `Renaming` maps the member's own top-level parameters onto the
     *shared* `slotIds` at those positions (not arbitrary fresh ones -- those genuinely
     *are* the merged function's real parameters now) and every
     internal id onto its own fresh replacement.
   - `renameRCExp` applies that renaming to the member's own body.
   - `rewriteGroupTailCalls` then walks the *renamed* body's own tail
     positions (via the shared `mapTailAppNames`) and replaces every
     tail call targeting *any* group member (looked up in `tagOf`,
     regardless of whether the target is this same member or a
     different one) with an ordinary tail call to the merged function
     itself, prepending the target's own tag, placing the arguments at the
     target's own slot positions and filling every other slot with
     `RCNull`.
5. The merged body is `RConstCase EmptyFC (RCLoc tagId) alts (Just
   crash)` -- the crash default is unreachable in practice (`tagId`
   only ever holds a value one of the `alts` produced), kept as a
   defensive `RCrash` rather than an unchecked partial match.
6. Each original member becomes a thin wrapper: `MkRCFun args_i
   (RAppName ... mergedName (tag :: padded args))`.

### Ownership: pure renaming, not a fresh decision

`Compiler.RC2.RC`'s `annotate` (Phase 2) already decided every member's
own dup/drop/move behaviour for its original arguments and locals,
*before* this pass ever runs -- merging doesn't change any of that, it
only changes *where a tail call lands*. `renameRCExp`'s own guarantee
(a pure substitution, existing `RDup`/`RDrop`/`RFree` nodes just move
to their new id along with their target) is what makes step 4 above
sound without this pass ever needing to reason about ownership itself.

The one thing this pass *does* need to get right on its own, since it's
building genuinely new tree shape that never went through `annotate`,
is the padding invariant: whenever a transition enters member
`j`, `j`'s own slots always hold real, freshly-supplied values for
`j`, and every other slot is always `RCNull`. This holds
*inductively* as long as *every* transition (wrapper call or in-group
tail call) fills every other slot with `RCNull` -- which
`rewriteGroupTailCalls`/the wrapper construction always does. Under
that invariant, a member's own body only ever needs to reason about its
own slots exactly as it always did (that's exactly what
`annotate` already determined for its original, pre-merge argument
list); nothing beyond that is ever read, so nothing beyond that ever
needs an extra drop this pass would have to invent. `idris2rc2_drop`/
`idris2rc2_dup`/`idris2rc2_free` on a literal `NULL` are all
runtime no-ops (confirmed against `support/rc2/memory.c` during this
work), so even a defensive drop targeting a padding slot would have
been harmless -- but the invariant means one is never even generated.

**This invariant has one real, documented interaction with the *other*
pass in this document**: native-shadow promotion, running immediately
afterward in `Compiler.RC2.Opts.Loop`, has no visibility into which slots
are "always `RCNull` for some callers" -- from its own point of view
it's just looking at the merged function's own top-level parameters
like any other function's. If some *other* group member reads its own
same-position slot natively, the whole slot gets promoted group-wide,
`RCNull` included. This produced a real crash -- see "Bugs found" below.

## Emission (`Compiler.RC2.Emit`)

Both passes above only ever decide; lowering `RLoop`/`RLoopContinue` to
C is entirely mechanical, living in `Emit.idr`.

- **`declareLoopParam`**: declares (and initialises) one loop param.
  For an unchanged `RBoxed` param whose `initVal` is literally its own
  id (the common case -- every non-promoted parameter, and every
  `MutualLoop`-merged function's own shared slots on the common path),
  this is a complete no-op beyond recording its `Rep` -- `var_N` already
  exists, already holds exactly this value, as a C function parameter;
  redeclaring it would be a C redeclaration error, not just wasted
  work. For a genuinely fresh param (any native shadow, or a
  differently-id'd Boxed one -- the latter not currently produced by
  either pass, but kept total), it reads `initVal` directly via
  `rcVarToNativeC`/`rcVarToBoxedC` rather than going through
  `declareLet`/`declareNative`: those expect an ANF-shaped computation
  recipe (`ROp`/`RPrimVal`/...) to evaluate, and `emitNativeValue` has
  no case at all for a bare existing-local read (`RV`) -- an early
  attempt at this that routed through `declareLet` hit exactly that gap
  as an `InternalError`, which is why this function bypasses that
  machinery entirely rather than trying to make `RV` a new case
  `emitNativeValue` understands generically (see "Bugs found" for why
  a generic fix there would have been the wrong shape -- the "does this
  read need a drop" question that `emitNativeValue`'s existing cases
  answer via `postDrop`/ownership context isn't something a bare `RV`
  carries any information about).

  The native-shadow declaration is also this loop param's *last* use of
  the original, still-Boxed parameter anywhere in the whole function
  (`Compiler.RC2.Opts.Loop`'s own rewrite already redirected every other
  reference to the fresh shadow) -- so if `initVal` is still Boxed at
  this point, it's dropped right here, exactly once. This drop, and the
  unboxing read immediately before it, are both guarded by a runtime
  `NULL` check (`(initValName == NULL) ? 0 : (...)`) -- see "Bugs
  found" for why this guard exists and why it's cheap enough to apply
  unconditionally rather than trying to prove it's only needed for
  `MutualLoop`-merged functions specifically.

- **`emitLoopInto`**: lowers `RLoop` itself -- declares every loop param
  (`declareLoopParam`, a no-op for the common case above), emits a
  freshly-numbered `loop_N:;` label, pushes `(label, params)` onto `Ref
  LoopParams (List (String, List (Int, Rep)))` (a stack, empty until a
  loop is actually entered), recurses into `body` via the same
  `Sink`/`TailPositionStatus`-aware `emitInto` every other construct in
  this module goes through, then pops the stack back before returning.

- **`tryEmitLoopContinue`**: lowers `RLoopContinue` -- for each new
  value, snapshots it into a temporary first (a plain
  simultaneous-assignment safeguard against aliasing, e.g. `f x y = f y
  x`; nothing here is an ownership decision, `annotate` already decided
  every argument's dup/move before `Compiler.RC2.Opts.Loop` ever ran),
  rendering via `rcVarToBoxedC` or `rcVarToNativeC ty` per *that specific
  loop param's own* `Rep` (read back from `LoopParams`'s own top entry)
  -- already fully generic over `RBoxed`/`RNative`/`RInlineNative`, since
  it was written this way from the start rather than retrofitted for
  native shadowing specifically. Then reassigns each loop param variable
  from its own temporary and emits `goto loop_N;` for that same label.

### Multiple loops per function

Nothing in the pipeline produces more than one `RLoop` in a function
yet (`applyLoop` still only ever wraps one whole definition's own
self-recursion), but `Emit.idr` doesn't assume that either, ahead of a
future pass (e.g. inlining an already-loop-converted callee) that
could. `LoopParams` is a stack, not a single slot: `emitLoopInto` pushes
and pops around its own recursion into `body`, so a sibling loop
emitted after this one finishes sees the stack exactly as it was
before, and a genuinely nested one only shadows this entry for its own
duration. No id needs to be stored on `RLoop`/`RLoopContinue` in the IR
itself for this to be correct: `RLoopContinue` is only ever produced,
by construction, inside the very body its own matching `RLoop` wraps
(never a call site "borrowed" from some other loop), so "goto the
nearest-enclosing entry on the stack" is exactly what it always means,
regardless of how many other loops exist elsewhere in the same
function. Each label's own number comes from the same `ArgCounter` that
also numbers `tmp_N`/`closure_N` -- harmless, since C keeps labels and
ordinary identifiers in separate namespaces.

`emitInto` was already fully generic over `RLoop` before this: its own
dispatch table routes `RLoop` to `emitLoopInto` for *any* `sink`/
`TailPositionStatus`, not just a tail return, and `declareLet` already
sends any `RLet`'s `value` through that same generic `emitInto` --
which is exactly the shape a future inliner would need to splice a
loop-containing callee into a caller as an ordinary let-bound value.
That path already worked with zero changes here; only the label/stack
above needed to stop assuming a single loop.

## Bugs found and fixed (chronological)

1. **`Renaming`'s visibility (`export` vs. `public export`).** Moving
   `Renaming`/`renameRCExp`/`collectBoundIds` from `MutualLoop.idr` (a
   single-module-private definition) into `Loop.idr` as a *shared*,
   cross-module utility initially used plain `export`. `MutualLoop.idr`'s
   own `buildGroup` (`let ren : Renaming = SortedMap.fromList (...)`)
   failed to typecheck with `Can't solve constraint between: SortedMap
   Int Int and Renaming` -- `export` exposes a name's *type signature*
   across a module boundary but not its *definition*, so `Renaming` was
   opaque to unification outside `Loop.idr` even though it's a plain
   type alias. Fixed by making the alias `public export`.
2. **The `RDup`-wrapped-`ROp` eligibility miss.** As described above
   under "Native-shadow promotion": the first version of the
   eligibility scan pattern-matched an `RLet`'s own `value` directly
   against `ROp`, missing every parameter used more than once (since
   `annotate` wraps a shared operand's value in a leading `RDup`).
   Diagnosed by adding a temporary `Debug.Trace.trace` dump of the
   candidate loop body (rendered via a temporarily-exported
   `Compiler.RC2.Pretty.prettyExp`, see `doc/reading-the-ir.md`) right
   before the eligibility check in `applyLoop`, comparing what the scan
   *should* have found against what it actually found for
   `BenchLoop.idr`'s own `sumTo` -- the discrepancy pointed straight at
   the unhandled `RDup` wrapper. Fixed by `opNativeUsesThrough`, peeling
   `RDup`/`RDrop`/`RFree`/`RReleaseReuse` before checking for `ROp`,
   mirroring `Emit.idr`'s own `emitNativeValue`'s peeling exactly.
3. **`RConstCase`'s scrutinee assumed always-Boxed.** `emitConstCaseInto`
   (both its integer-switch fast path, using `idris2rc2_extractInt`-style
   extraction, and its string/double-equality-chain path, dereferencing
   a boxed `IDRIS2RC2_Double`/`IDRIS2RC2_String` struct field for `Db`/
   `Str` alts) read its own scrutinee `sc` via a bare `varName sc`,
   assuming it was always a genuine `IDRIS2RC2_Value*` -- true for every
   case `RC.idr`'s own Phase 1/2 ever produce, since a case scrutinee
   was never previously anything but an ordinary function argument or
   Boxed intermediate. Once a loop parameter pattern-matched against a
   literal constant (a countdown's own `0` check -- exactly
   `BenchLoop.idr`'s own `sumTo`) could become a native shadow, this
   assumption broke: the generated C tried to pass a raw `int64_t`
   where `idris2rc2_extractInt` expects an `IDRIS2RC2_Value *`, a
   `-Wint-conversion` compile error caught immediately on the very
   first end-to-end test after native-shadow promotion landed. Fixed by
   making both paths `Rep`-aware: `scRep <- repOfLocal sc`, then read
   `sc` via `rcVarToNativeC`/`rcVarToBoxedC` as appropriate rather than
   a bare `varName`.
4. **`MutualLoop`'s `RCNull` arity padding reaching a native-shadowed
   slot -- two separate crash sites, two separate fixes.** As
   described in `MutualLoop`'s own section above: a merged function's
   shared slot can be promoted to `RNative` because *some* group member
   reads it natively, even though *other* members only ever receive
   `RCNull` there (their own arity is smaller). Found via
   `Test110Loop/SelfTailLoop.idr`'s own differing-arity `stepA`/`stepB` group
   (`stepA : Nat -> Int -> Int -> Int`, `stepB : Nat -> Int -> Int`),
   which segfaulted after native-shadow promotion landed even though
   every other test still passed.
   - **Site 1 -- mid-loop, via `RLoopContinue`**: `tryEmitLoopContinue`
     unconditionally calls `rcVarToNativeC ty v` for a native-Rep'd
     loop param's new value, and `rcVarToNativeC`'s own `RBoxed` branch
     (`nativeUnbox ty (varName l)`) doesn't special-case `RCNull` --
     for a literal `NULL`, this generated `idris2rc2_to_i64(NULL)`, a
     null-pointer dereference inside the runtime accessor. Fixed with a
     dedicated `rcVarToNativeC _ RCNull = pure "0"` clause, ahead of
     the general case: `RCNull` here is never a value actually read --
     `MutualLoop`'s own invariant (a smaller-arity member never
     references its own unused trailing slots) guarantees this
     specific value is dead on the path that receives it, so *any*
     value is safe there, and `"0"` is a valid literal for every native
     C type this can be (`int64_t`, `double`, unsigned widths, all
     accept a bare `0`).
   - **Site 2 -- loop entry, via `declareLoopParam`**: a *first* fix
     (site 1 alone) didn't fully resolve the crash -- `Test110Loop/SelfTailLoop.idr`
     still segfaulted. The actual crash was one level earlier:
     `declareLoopParam`'s own unboxing of `initial`'s value (reading
     the merged function's own top-level parameter, at genuine function
     entry, *before* the loop's tag dispatch even runs) is unconditional
     -- when `Main.stepB`'s own thin wrapper calls the merged function
     with its own unused trailing slot padded to literal `NULL`, that
     `NULL` reaches `declareLoopParam`'s `RNative` branch regardless of
     which tag was actually passed, and `rcVarToNativeC`'s (already
     patched) `RCNull` clause doesn't apply here -- at the IR level this
     is an ordinary `RCLoc`, whose *runtime* value merely happens to be
     `NULL`, not a statically-known `RCNull` constant. `Compiler.RC2.Opts.Loop`
     has no visibility into `MutualLoop`'s own padding scheme at all
     (by design -- see the pipeline-position discussion above), so it
     can't exclude this case from eligibility in the first place. Fixed
     by a runtime guard at the one place that actually needs it:
     `declareLoopParam`'s own unboxing (and the drop right after it)
     wrapped in `(initValName == NULL) ? 0 : (...)`. Cost: one
     comparison, once per function *entry* (not once per iteration), so
     applying it unconditionally (rather than trying to prove it's only
     needed for `MutualLoop`-merged functions) is not a meaningful
     regression even for the overwhelming majority of calls where it's
     provably unnecessary.

   Both fixes were verified against the full matrix again: 19/19
   refc-suite, all smoke tests (`Test111Basics/Basics.idr`-`Test110Loop/SelfTailLoop.idr`),
   all benchmarks, byte-for-byte/crash-free against `idris2 --cg refc`.
5. **`RLoopContinue` never dropped a natively-read Boxed continuation
   argument, and a second, independent leak in `ROp`'s own Boxed-result
   emission.** Found while investigating a `valgrind`-caught leak that
   surfaced through an (ultimately reverted, see `TODO.md`) whole-program
   inlining pass -- but the actual cause turned out to be entirely
   pre-existing and unrelated to that pass. Two distinct bugs, both on
   the same general shape (a `case`/`if`-valued `RLet` whose overall Rep
   `Types.repOf` never promotes to Native, feeding a native-shadowed loop
   parameter's next value):
   - **`RLoopContinue`**: unlike every other RCExp construct that reads a
     Boxed value natively (`ROp`, `RCmpCase`, `RAppNameRep`, each with
     their own `postDrop` field), `RLoopContinue` (`applyLoop`'s own
     self-tail-loop continuation node) had no `postDrop` field at all --
     `tryEmitLoopContinue` read a still-Boxed continuation argument via
     `rcVarToNativeC` to build the next iteration's native shadow, but
     never dropped the Boxed source. Fixed by adding `postDrop : List
     RCLocal` to `RLoopContinue` itself, filled in by a new
     `fillLoopContinuePostDrop` pass in `applyLoop` (run once `loopParams`
     is known, threading a `SortedMap Int Rep` the same way
     `Compiler.RC2.Opts.DualABI`'s own `applyCallSiteRewriteBody` does, but
     written fresh in `Loop.idr` since it can't import `DualABI.idr`).
   - **`ROp`'s own Boxed-result emission (`Compiler.RC2.Emit`)**: a
     completely separate bug, found only because it happened to live on
     the same test shape. When `Types.repOf` decides an `ROp`'s own
     result stays Boxed but one of its *operands* is individually Native
     (e.g. a chained `(acc * 3) + 1` inside a case branch whose overall
     let-binding is Boxed), `Emit.idr`'s `rcVarToBoxedC` fabricates a
     fresh, anonymous box (`idris2rc2_mkInt64(...)`) inline to feed the
     Boxed C primitive -- with nowhere to name that ephemeral box, it was
     never freed. Unlike the `RLoopContinue` case, this has nothing to do
     with loops specifically: it's a general `ROp` emission gap that
     could fire anywhere a Boxed-result op reads a Native operand. Fixed
     by `boxOpArg`, which names any freshly-fabricated box and drops it
     right after the op is done reading it.

   Both bugs together explain why `rc2/tests/Test110Loop/LoopContinuePostDrop.idr`
   (a dedicated repro built specifically to exercise them without any
   dependency on the inlining pass that first surfaced them) only had its
   leak *halved* by the `RLoopContinue` fix alone -- the `ROp` fix was
   needed too before it went fully clean. See that test's own doc comment
   for the exact shape. Verified against the full matrix again: 19/19
   refc-suite, all smoke tests, valgrind-clean on every leak-sensitive
   test except the then pre-existing `Test111Basics/Basics.idr` leak (since fixed).
6. **`markInvariantNative` missed a loop-invariant parameter's own
   occurrence inside `RLoopContinue`'s own `args`, causing a spurious
   drop on every continue.** `fillLoopContinuePostDrop` (added by bug 5
   above) looks up every continue-arg's own `Rep` by id via
   `fullLoopParams`'s shadow-id-keyed map; an unrenamed original
   parameter id `p` at that position missed the map entirely, read as
   `RBoxed` by that lookup's own default, and got a spurious drop added
   to *every* continue, once per iteration -- a real, `valgrind`-
   confirmed double-free/crash caught via
   `tests/Test110Loop/LoopInvariantParam.idr` during development. Fixed by
   redirecting `p`'s own occurrence in a continue's `args` to its
   shadow id `sid` here too, alongside every other occurrence
   `markInvariantNative` already rewrites, so
   `fillLoopContinuePostDrop`'s lookup finds the shadow's already-native
   `Rep` correctly without needing to know anything about invariance
   itself.

7. **Two real algorithmic-complexity bugs, found by profiling a large
   real program (`idris2-lsp`) that reported `rc2: Mutual loop` at
   ~16.7s and `rc2: Loop conversion` at ~41.4s -- both dominated by
   O(n) work repeated per node instead of computed once.**

   - **`Compiler.RC2.Opts.MutualLoop`'s own Tarjan SCC (`tarjanSCCs`).**
     `strongConnect` derived each newly-discovered node's own index as
     `length (SortedMap.toList (index st0))` -- re-walking and
     re-counting the *entire* `index` map from scratch on every single
     node visited, turning Tarjan's own linear-time guarantee into
     O(n^2) over the whole tail-call graph. Fixed by carrying a plain
     `nextIndex : Nat` counter in `TState`, incremented once per node
     (the standard O(1)-per-assignment approach) -- confirmed on the
     same real program: 16.740s -> 0.574s, with the SCCs found
     unchanged (87/87 regression suite still green).
   - **`Compiler.RC2.Opts.CalleeTable`'s `buildCalleeTable`/`calleeNativeParams`.**
     `calleeNativeParams` called `nativeArgType` once per top-level
     parameter, each call re-walking that *one* definition's own body
     in full via `nativeArgTypes` -- O(parameter count x body size)
     per definition, summed across every definition in the whole
     program to build the table. Fixed by `nativeArgTypeBatch`
     (`Compiler.RC2.Opts.Loop`'s own "Batched, multi-id native-type
     analysis" section), which answers the same question for a whole
     set of ids in one shared walk. Isolated via a dedicated
     `--timing 3` sub-phase (`rc2: Loop conversion (build callee
     table)`): confirmed independently fast (0.109s) after the fix
     went in, on the same real program.

   **A related fix to `applyLoop` itself (batching its own `eligible`/
   `eligibleWithCallArgs` computation the same way) was tried and
   *reverted* after direct A/B measurement showed it made things
   *worse*, not better** -- `rc2: Loop conversion (apply)` went from
   ~41.4s to ~74.5s with the batched (`SortedMap Int (SortedSet
   PrimType)`-based) version, and back down to ~41.7s reverting just
   that one change. The original hypothesis (that `applyLoop` calling
   `nativeArgType`/`callArgOrOpNativeType` once per top-level parameter
   was *itself* the dominant O(parameter count x body size) cost, the
   same shape as the `calleeNativeParams` bug above) turned out to be
   wrong for this specific call site: `applyLoop` only runs this
   computation for definitions that are themselves self-tail-recursive
   (a much smaller set than "every definition in the program", unlike
   `calleeNativeParams`), and the batched version's own per-node
   `SortedMap`-merge overhead apparently outweighs whatever saving
   there was from fewer body walks at this scale.

   **Found the real remaining cost by adding a per-definition
   `logTimeOver` around `applyLoop` itself** (`toRCDefs`'s own
   `slowApplyLoopThresholdNs`, 500ms, unconditional -- not gated behind
   `--timing` -- since this stage's own cost turned out to concentrate
   in a handful of individual bodies rather than being spread evenly,
   so naming *which* definition is slow is more useful than one more
   aggregate number): on the real program used throughout this entry,
   every name that crossed the threshold was either an upstream Idris2
   compiler internal (`Core.Unify.unifyApp`, `TTImp.Elab.App.
   checkAppWith'`, `TTImp.PartialEval.mkRHSargs` at 8.6s alone,
   `TTImp.ProcessRecord.elabGetters`, `Core.Case.CaseBuilder.addGroup`,
   ...) or a `{rc2_mutualLoop:N}` dispatcher `Compiler.RC2.Opts.MutualLoop`
   had merged several such internals into. This real program
   (`idris2-lsp`) depends on the `idris2` package itself as a library
   (an LSP server needs the compiler's own elaborator internals), so
   rc2 was compiling code at roughly "the Idris2 compiler compiling
   itself" scale -- genuinely enormous, hand-written multi-clause
   functions (unification, elaboration, case-tree construction), not
   an even spread across many ordinary-sized functions. This also
   explains why the `eligible`/`eligibleWithCallArgs` batching attempt
   above made things worse rather than better: these specific bodies
   have very large B (body size) but *not* especially large P (top-
   level parameter count) -- the axis that fix optimized was the wrong
   one for this shape.

   Since parameter count isn't the multiplier here, the real lever
   would be reducing how many *separate* full-body walks `applyLoop`
   performs per definition in the first place (currently over ten:
   `mapTailAppNames`, `collectBoundIds`, `invariantLoopParamIds`/
   `collectContinueArgs`, `renameRCExp`, `stripOwnership` (once for all
   variant parameters together, but *again* per invariant parameter),
   `markInvariantNative` (per invariant parameter),
   `fillLoopContinuePostDrop`, `hoistInvariantPrefix`, and
   `wrapInvariantShadows`'s own `usesInvariant`/`dupInvariantBoxed`
   (each per invariant parameter)) -- consolidating several of these
   into fewer combined passes over the same body. Not attempted here:
   a materially bigger, riskier restructuring than either fix above
   (each existing pass carries its own carefully-reasoned invariants,
   documented at length in this file), left as a followup. The
   `logTimeOver` diagnostic itself was kept (not reverted) as ongoing,
   low-cost infrastructure for spotting this class of problem again.

   (The P/B figures quoted below came from a diagnostic that has since
   been removed: the slow-definition message now prints only the name.)

   **Follow-up: the "large B" story above was incomplete.** Extending
   the same `logTimeOver` diagnostic to also print each flagged
   definition's own parameter count (P) and a rough body-node count (B)
   turned up several definitions with a *large* P but a *tiny* B --
   e.g. `TTImp.ProcessRecord.elabGetters` at P=26, B=110, still taking
   ~2.0s; `Idris.Elab.Implementation.methName` at P=21, B=39, ~0.66s;
   `Core.Case.CaseBuilder.addGroup` at P=18, B=57, ~0.85s -- alongside
   the genuinely-large-B ones already known (`TTImp.PartialEval.
   mkRHSargs`, P=14 but B=6433, ~8.5-9.0s). A body of only a few dozen
   nodes taking the better part of a second, for pure in-memory
   `Int`/`SortedSet`/`SortedMap` manipulation at P in the tens, doesn't
   fit any of this module's own O(P), O(B), O(P x B), or even O(P^2)
   shapes at face value.

   One genuine O(P^2) *was* found and fixed while chasing this:
   `fullLoopParams` called `Data.List.find` (a linear scan) once per
   parameter `p` in `argIds` against `shadowedVariant ++
   shadowedInvariant` (itself up to length P) -- an O(P) lookup done
   O(P) times. Replaced with `shadowedById`, a `SortedMap Int (Int,
   PrimType)` built once (O(P log P)) and looked up in per parameter
   (O(P log P) total) -- correct and strictly better complexity, kept
   regardless, but **re-measuring showed no change at all** in the
   flagged definitions' own times (`elabGetters` still ~2.0s, `addGroup`
   still ~0.85s) -- P=18-26 is nowhere near large enough for an O(P^2)
   difference to matter at real-world constant factors, so this
   specific fix, while legitimate, was not the explanation either.

   **Left unexplained as of this entry.** Two hypotheses tested by
   direct code-level fixes (batching the native-arg-type analysis;
   fixing the `fullLoopParams` quadratic) each failed to move these
   specific numbers, which rules out the complexity classes this
   module's own source-reading can identify by inspection. Whatever
   remains is likely either a fixed, roughly-per-call overhead in one
   of the many small helper functions `applyLoop` invokes once per
   (small) invariant-parameter set -- plausible if most of a deeply-
   nested elaborator closure's own many captured parameters are
   loop-invariant, so P here is really "P_invariant" in the earlier
   entry's own terms -- or something at the runtime level (GC pressure
   from the surrounding pipeline, allocation patterns specific to
   these `mutual`-block-heavy compiler-internal definitions) outside
   what reading `Compiler.RC2.Opts.Loop`'s own source can settle. Finding it
   would need an actual profiler on the `idris2-rc2` binary itself
   (e.g. a Chez Scheme sampling profiler) rather than further
   hypothesis-and-remeasure cycles -- left as a followup requiring
   different tooling than used so far in this entry.

   **A third fix, also with no measurable effect, further narrows this
   down.** The `rewritten` computation originally called
   `stripOwnership (SortedSet.singleton p)` once per invariant
   parameter inside a `foldr` -- since `stripOwnership`'s own filtering
   is a pure per-node set-membership check with no interaction between
   different ids (confirmed by reading its full case-by-case
   definition), stripping the *whole* invariant-parameter id set in one
   call is exactly equivalent to stripping each one in sequence, just
   without repeating the body-sized walk once per parameter. Changed
   accordingly (`invariantIdsAll`, one `stripOwnership` call instead of
   up to P_invariant). Correct, and a real reduction in body walks for
   any definition with more than one invariant parameter -- but
   re-measured on the same real program and **again found zero change**
   in the flagged definitions' own times (`elabGetters` still ~2.06s,
   `methName` still ~0.68s).

   Three independent, individually-verified-safe fixes -- batching the
   native-arg-type analysis, the `fullLoopParams` quadratic, and this
   `stripOwnership` consolidation -- have now each targeted a different
   plausible source of per-invariant-parameter or per-argument
   repeated work, and *none* moved these specific numbers at all. This
   is itself informative: it means the remaining cost isn't simply
   "too many redundant O(something) walks" in any of the forms
   `Compiler.RC2.Opts.Loop`'s own source exposes to inspection -- three
   different reductions in walk count/complexity, applied one at a
   time and each independently confirmed not to regress the full
   regression suite, produced no observable change whatsoever. Further
   "simplify `applyLoop`" attempts guided by the same kind of
   source-reading are unlikely to fare any better without first getting
   an actual profile of where the time really goes; recommended
   stopping point for this line of investigation absent that tooling.

   **Found anyway -- the real cause was never in any of those
   complexity classes at all.** `applyLoop`'s own `let`-bindings were
   written in Idris2's two-line `name : Ty` / `name = value` form
   throughout. That form is not a plain shared `let`-binding: per
   `Idris.Parser.idr`'s own `letBlock` (`letBinder <||> letDecl`), a
   binding whose declaration and definition sit on two separate lines
   can only parse via the `letDecl` alternative -- a genuine *local
   function* declaration (the same machinery a `where` clause's own
   definitions go through), not `letBinder`'s single-clause `name [:
   Ty] (= | := ) value` form (confirmed by reading the grammar directly
   -- `=` and `:=` parse identically there). A 0-argument local
   function referenced more than once has no guarantee of being
   evaluated exactly once and shared; each reference can re-invoke it.
   `applyLoop` has roughly two dozen such bindings, several referenced
   from multiple places downstream (`shadowedVariant`,
   `shadowedInvariant`, `fullLoopParams`, `invariantIds`, ...) -- if
   Idris2 (or the Chez backend this compiler is itself bootstrapped
   through) doesn't memoize these, every reference recomputes not just
   that one binding but transitively everything it depends on,
   compounding across the whole chain regardless of `P` or `B` --
   exactly the shape that made three independent, correctly-reasoned
   complexity fixes (batching, the `fullLoopParams` O(P^2), the
   `stripOwnership` consolidation) all measure as *no change whatsoever*:
   each fixed a real inefficiency in the *value being computed*, none
   touched *how many times it got computed*.

   **Fix**: rewrite the two-line form as a single `name : Ty := value`
   clause (`letBinder`'s own form), which cannot be mistaken for a
   local function declaration. Converted `applyLoop`'s most heavily-
   referenced bindings this way: `nextId0`, `eligibleVariant`,
   `eligibleInvariant`, `hoistResult`. (`letBinder` doesn't accept a
   trailing `where` clause -- `wrapInvariantShadows`'s own
   `wrapOneInvariant` helper, a genuine multi-argument pattern-matching
   function, stayed in ordinary local-function form, correctly, since
   it's not a plain value binding to begin with.)

   Verified on the same real program: `rc2: Loop conversion` dropped
   from ~44s to ~0.65s, with the per-definition `logTimeOver`
   diagnostic (added earlier in this same investigation) no longer
   flagging *any* definition at all -- not `elabGetters`, not
   `mkRHSargs`, not any of the `{rc2_mutualLoop:N}` dispatchers. One
   evaluation-model fix resolved every single one of the mystery cases
   the previous three complexity-focused attempts had failed to touch.

   **Caution found alongside this, from direct experience converting
   many bindings at once**: Idris2's own elaborator (the "frontend"
   compiling `Compiler.RC2.Opts.Loop` itself, not anything `Compiler.RC2.Opts.Loop`
   emits) appears to have a real performance cliff of its own tied to
   the number and/or shape of `:=` bindings in one `let` block --
   converting roughly two dozen bindings in a single pass caused the
   `idris2 --build` elaboration step itself to blow up to 14+ GB RSS
   and had to be killed. The fix above only converts the handful of
   bindings actually referenced more than once (which is also all that
   was ever needed for the sharing problem itself); the remaining
   single-reference bindings were deliberately left in their original
   two-line form rather than converted wholesale. Anyone extending this
   further should convert a few bindings at a time and rebuild after
   each batch, not all at once.

8. **A shared slot carried different types for different members
   (2026-09-26).** Members used to share `slot_0 .. slot_k` by
   position, so one slot held one member's closure and another
   member's `Int`. Native-shadow promotion promotes a whole slot once
   *some* member reads it natively (the same group-wide effect as bug
   4), and then unboxed the closure as an `Int`: after world arity
   raising (`world-arity-raising.md`) made `run` and a closure-applying
   continuation of `BenchArityRaise.idr` mutually tail-recursive, the
   continuation's `apply` got a boxed `Int` as its closure (`malloc():
   corrupted top size`, valgrind: an invalid write in
   `idris2rc2_tailcallApplyClosure`). Nothing in the IR says what type
   a parameter has, only how it is read; each
   member first got its own block of slots, one slot only ever holding
   one member's one parameter -- which made the merged functions of
   idris2-lsp take 1,567 parameters in all (330 for one of 28 members)
   and Loop conversion 4.4 s instead of 0.5 s, and made every transition
   write `RCNull` into every other member's block. Members now share
   slots by position again, but only within one class of parameter
   (above), and a `Nothing`-class slot is never promoted: 383 parameters
   in all, at most 20, Loop conversion 0.5 s; `BenchArityRaise`, whose
   main loop is such a merged group, runs 1.02 s → 0.75 s.

## Known limitation: native-shadow eligibility stops at bare top-level scalars

Measured against a real third-party package
(`idris2-missing-containers`'s hash algorithms -- see `rc2/BENCHMARKS.md`'s
2026-08-14 entry for the full numbers): a loop param only gets promoted
if it's *itself* a native-eligible-typed local read directly as an
`ROp`/`RCmpCase` operand.

**Originally misdiagnosed here as a `newtype`-destructuring gap** -- the
write-up used to claim a numeric state wrapped in a single-field,
`newtype`-style constructor (e.g. `data FNV1a = MkFNV1a Bits64`, the
pattern every `HashAlgorithm` instance in that package uses) was
invisible because the loop's own top-level parameter was "the
constructor," with the native value only appearing after an explicit
destructure `nativeArgType` never saw past. **That was wrong.** Checked
directly against `--directive dumprcexpr` output for a minimal
reproduction: a genuine `newtype`-eligible constructor is erased
*entirely* by Idris2's own frontend, both construction and matching,
before rc2 ever sees the `Lifted` IR at all (see upstream's own
`Compiler/LambdaLift.idr` doc comment on `MkLCon`'s `nt` field: "backend
implementations needs not make use of this argument, as newtype
unboxing is managed by the Idris 2 compiler") -- there was never a
constructor left for any rc2-side analysis to destructure, and rc2's
own `RCDef`'s `newtype=` metadata (`Compiler.RC2.Pretty`'s own dump
field) is carried through purely for display, never consulted by
`Compiler.RC2.Opts.Loop`/`DualABI` at all.

The real cause, confirmed by reproducing the *identical* symptom with a
plain `Bits64` parameter and zero constructors anywhere in sight: a
multi-operation ANF chain (e.g. a hash-step-shaped `(v \`xor\` cast b) *
k`) puts a top-level parameter's own native-context read in an *inner*
`RLet`'s `body` (that inner let's own final operation) rather than
directly in an outer native-typed `RLet`'s `value` -- `nativeArgTypes`'s
own `opNativeUsesThrough` helper only ever looked at the latter shape.

Fixed: `opNativeUsesThrough` now also recurses through a nested
`RLet`'s own `body`, propagating the *same* outer, already-decided
native `Rep` down to whatever bare `ROp` sits at the end of the chain --
still exactly as conservative as before (a nested `RLet`'s own separate
`value` gets no special treatment here; `nativeArgTypes`'s existing
unconditional recursion into it already covers that independently,
gated by *that* let's own `Rep`). An earlier, broader attempt at this
fix instead treated *any* bare `ROp` -- including one with no enclosing
native `RLet` anywhere above it at all -- as native, reasoning from the
op's own `opResultRep` alone (the same source of truth
`Compiler.RC2.Opts.DualABI`'s own `tailValueReps` already uses for *return*-
value eligibility). That version caused a real, `valgrind`-caught leak
in `Test110Loop/SelfTailLoop.idr`: unlike `tailValueReps`'s own paired, in-lockstep
use (return eligibility for the very same op, computed together, so the
two can never disagree), `nativeArgTypes`'s result also feeds
`Compiler.RC2.Opts.Loop`'s own loop-param promotion, which runs *before* any
function's return-eligibility has been decided at all -- a bare tail
can, and there did, still render Boxed at that point, and stripping a
still-Boxed read's ownership bookkeeping on the strength of a guessed
nativeness left a freshly-re-boxed value with nothing to ever drop it.
See `rc2/tests/Test13NativeArgChain.idr` (`chain`, the fixed shape;
`flat`, a single *unguarded* `ROp` with no enclosing `let` at all,
deliberately left `RBoxed` -- kept in the same test file as a control).

This closes the gap for a *non-loop* function's own parameters and,
identically, `Compiler.RC2.Opts.DualABI`'s worker-parameter eligibility for
one (e.g. a per-element helper `step` called from inside a
loop, with the loop's accumulator as its argument) -- confirmed via `--directive dumprcexpr`: such a helper's own
worker now correctly declares that parameter `Native`, not `Boxed`.

**Now closed** for the common case: a loop-carried parameter threaded
only through a call to a helper like `step` above now gets the same
native-shadow promotion a direct `ROp`/`RCmpCase` operand read already
got. `Compiler.RC2.Opts.Loop`'s `primCallee`/`buildCalleeTable`
build a whole-program table, once, from the post-`MutualLoop`/pre-`Loop`
def list -- each entry purely that one definition's own (unchanged)
`nativeArgType` verdict per parameter, never consulting another entry,
so no fixed point or cycle handling is needed (`MutualLoop`-merged
dispatchers excluded via `isMutualLoopMerged`, now shared from
`Compiler.RC2.WorkerName` rather than living only in `Compiler.RC2.Opts.DualABI`).
`callArgNativeReadsFor`/`callArgOrOpNativeType` then ask, for a top-level
parameter `p`, whether it's fed as a direct, saturated argument to a
callee the table says is independently native-eligible at that exact
position; `applyLoop` unions this into `eligibleVariant` (a new
`calleeTable` argument threaded through from `RC2.idr`'s `toRCDefs`).
The table also holds raw-pointer positions (`ptrCalleeTable`, `TPtr`), which
`ptrParams` reads the same way (`doc/native-pointer.md`).

Two scope limits remain deliberate, not oversights:

- **One call hop only.** A multi-hop delegation chain (`loop`'s `acc`
  passed to `mid`, which only forwards it on to `step`) isn't covered --
  `mid`'s own parameter would need to *itself* already be
  `nativeArgType`-eligible (a direct op/cmp operand read within `mid`),
  which a pure pass-through parameter never is.
- **Variant loop parameters only.** A loop-*invariant* parameter
  (unchanged by every `RLoopContinue`) is deliberately excluded:
  `markInvariantNative`, the only place an invariant parameter's own
  native occurrences get redirected to its shadow, has no `RAppName`
  case, so promoting one solely via a call-argument occurrence would
  mint a shadow nothing ever actually reads from -- dead weight, though
  still safe (`dupInvariantBoxed`'s own generic `RAppName` case handles
  the un-redirected occurrence correctly regardless, via ordinary
  dup/deferred-drop). Left as a followup rather than also teaching
  `markInvariantNative` an `RAppName` case.

This closed the *argument*-feeding side of the box/unbox round trip
(the loop-carried accumulator boxed to be passed to `step`, whose worker
unboxes it again; confirmed via `--directive dumprcexpr`/generated-C diff on
`rc2/tests/Test110Loop/LoopCallArgNativeShadow.idr`: the call into `step`'s
own worker now reads the loop-carried accumulator directly as a native
`int64_t`, no `idris2rc2_to_i64` conversion at the call site any more).

**Now also closed** for the *result* flowing back from such a call
into the next iteration's own carried value: previously, when that
call's own worker already returned native, the result still boxed
(`idris2rc2_mkInt64`) only to be immediately unboxed again
(`idris2rc2_to_i64`) for the next iteration's shadow, because
`Compiler.RC2.Opts.DualABI`'s own call-site rewriting (`nativePromotionFor`)
had no case recognizing an `RLoopContinue` argument position as a
native-context consumer of a preceding `RLet`. Fixed by
`Compiler.RC2.Opts.DualABI`'s new `loopContinueNativeReads`, unioned into
`nativePromotionFor`'s own eligibility question alongside
`nativeArgTypes`/`bareTailNativeReads`/`callArgNativeReads`: it walks
the same tail-preserving spine `fillLoopContinuePostDrop` does, and
asks whether the `RLet`-bound value is fed straight into the enclosing
`RLoop`'s own `RLoopContinue` at a position `loopParams` already marks
native. Confirmed via `rc2/tests/Test110Loop/LoopCallArgNativeShadow.idr`'s
own absorbed former `Test58LoopContinueNativePromotion.idr` case
(reuses the same file's own `step`/`loop` shape verbatim): the `RLet` binding `step`'s call
result now shows `Native Int`, and the generated C declares that local
straight off the worker call (`int64_t var_4 = idris2rc2_worker_...`)
with no boxing/unboxing call in between it and the `goto loop;`
reassignment.

Two other, unrelated reasons the motivating benchmark's dominant costs
stay unaffected regardless, worth keeping in mind before assuming a fix
to the above alone would move the needle much on that specific
benchmark:

- Interface-dispatched comparisons (`Ord`'s `<=`, etc.) never fuse into
  `RCmpCase` -- that fusion only recognizes a direct `PrimFn` comparison,
  not a call through a typeclass method (see
  `doc/native-type-inference.md`'s "Comparisons are a separate, narrower
  mechanism" section). A native-shadowed loop counter still gets
  re-boxed just to be passed into such a comparison.
- `IOHashMap`'s own write/read path is dominated by `IORef`/array
  access and constructor-list bucket traversal, not a numeric
  accumulator loop at all -- native-shadowing, however extended, was
  never going to reach either of those.

## Files

- `rc2/src/Compiler/RC2/Opts/Rewrite.idr` -- the whole-tree rewrites shared by
  several passes: `mapTailAppNames`, `collectBoundIds`/`Renaming`/
  `renameRCExp`, `stripOwnership`.
- `rc2/src/Compiler/RC2/Opts/NativeUse.idr` --
  `nativeArgType`/`nativeArgTypes`/`opNativeUsesThrough` (the native-use
  analysis).
- `rc2/src/Compiler/RC2/Opts/CalleeTable.idr` -- `CalleeTable`,
  `buildCalleeTable`, `callArgOrOpNativeTy`.
- `rc2/src/Compiler/RC2/Opts/Loop.idr` --
  `assignShadowIds`, `applyLoop`,
  `collectContinueArgs`/`invariantLoopParamIds`/
  `elideInvariantContinueArgs` (loop-invariant parameter elision),
  `invariantOpArgsThrough`/`markInvariantNative`/`usesInvariant`/
  `countInvariantDups`/`wrapInvariantDups`/`dupInvariantBoxed`
  (reusing the original Boxed value for a surviving Boxed-context
  read),
  `noneVariant`/`isInvariantExpr`/`isNativeRep`/`hoistInvariantPrefix`
  (loop-invariant expression hoisting).
- `rc2/src/Compiler/RC2/Opts/MutualLoop.idr` -- `tailCallTargets`,
  `tarjanSCCs`/`strongConnect` (Tarjan's algorithm), `buildGroup`,
  `rewriteGroupTailCalls`, `applyMutualLoop`.
- `rc2/src/Compiler/RC2/RCExp.idr` -- `RLoop`, `RLoopContinue`.
- `rc2/src/Compiler/RC2/RC2.idr` -- `toRCDefs`'s own pipeline wiring
  (`applyMutualLoop` then `applyLoop`, in that order).
- `rc2/src/Compiler/RC2/Emit.idr` -- `declareLoopParam`, `emitLoopInto`,
  `tryEmitLoopContinue`, `LoopParams`, the `rcVarToNativeC _ RCNull`
  clause, `emitConstCaseInto`'s `Rep`-aware scrutinee handling
  (unchanged by loop-invariant parameter elision -- see that section
  above for why).
- `rc2/src/Compiler/RC2/Opts/DualABI.idr` -- `paramEligibility`,
  `findLoopThroughLets` (both updated for loop-invariant parameter
  elision, see that section above).
- `rc2/src/Compiler/RC2/Opts/ConAltNative.idr` -- `shadowAltFields`, the
  `RLet`+`RDrop` idiom loop-invariant parameter elision reuses verbatim
  for a native-shadowed elided parameter.

## Verification methodology

1. Build + regression baseline: see `CLAUDE.md`'s "Build & test" section
   (`idris2 --build rc2.ipkg`, then `tests/refc-suite/run.sh`, expect 19/19).
2. `tests/Test110Loop/SelfTailLoop.idr` -- self-tail-call conversion's own
   dedicated coverage: parameter swapping (aliasing hazard for the
   simultaneous-assignment temp-snapshot), multiple distinct recursive
   branches in one function, an argument passed straight through
   unchanged (a "move," not a recompute), and confirms plain mutual
   recursion is *not* touched by this pass alone. Also, post
   native-shadow promotion, the canonical example of a mixed
   native-eligible/non-eligible-typed loop (`countDown`'s `Int` counter
   alongside its `String` passthrough) and of a loop parameter promoted
   via its `RConstCase` use rather than an `ROp`/`RCmpCase` one (see
   "Bugs found" #3).
3. `tests/Test110Loop/SelfTailLoop.idr` (same file as item 2 above, absorbing
   the former `Test10MutualLoop.idr`) -- mutual-loop conversion's own
   dedicated coverage: differing-arity group members (slot padding --
   the specific shape that caught "Bugs found" #4), a 3-way cycle (SCC
   beyond the trivial pairwise case), a same-member transition inside a
   merged group (not just cross-member), a group member called both
   non-tail and as a first-class closure value from outside the group,
   and 300,000-500,000-deep mutual recursion with no C stack growth
   (direct evidence the `goto` conversion is actually firing, not just
   type-checking).
4. `tests/bench/BenchLoop.idr`/`tests/bench/BenchMutual.idr` -- generated C
   inspection (`grep -n "^IDRIS2RC2_Value \*Main_sumTo$" -A20
   build/exec/*.c` or similar) to directly confirm a loop body contains
   zero `idris2rc2_mk*`/`idris2rc2_dup`/`idris2rc2_drop` calls once
   native-shadow promotion applies to every loop-carried parameter; see
   `rc2/BENCHMARKS.md`'s 2026-08-14 entry for the resulting wall-clock
   comparison against `idris2 --cg refc` (roughly 60x/11x respectively).
5. `--directive dumprcexpr` (see `doc/reading-the-ir.md`) on any
   candidate function is the fastest way to confirm, *before* looking
   at generated C at all, whether a given definition's body starts with
   `loop [...]` (converted) and which of its own params show `Native
   <ty>` in that line (promoted) -- `doc/reading-the-ir.md`'s own
   section 7/8 walks through exactly this.
6. `tests/Test110Loop/LoopInvariantParam.idr` -- loop-invariant parameter
   elision's own dedicated coverage: one Boxed (`tag`) and one
   native-shadow-eligible (`limit`) parameter, both threaded unchanged
   through every recursive call alongside a genuinely varying
   accumulator/counter pair, confirming both categories of elision (and
   their very different ownership handling -- an explicit `RDrop` for
   the hoisted native one, nothing at all for the Boxed one) under
   `valgrind` -- see `doc/reading-the-ir.md`'s own section 8.5 for its
   full `.rcexpr` dump. Its own `sumWithBoxedContinuePath`/
   `sumWithBoxedExitOnly` cover "Reusing the original Boxed value for a
   surviving Boxed-context read" above specifically: an invariant,
   native-shadow-eligible parameter also read in a Boxed context on the
   loop's own continue path (re-`dup`'d every iteration) and on its
   exit arm only (`dup`'d once), both `valgrind`-clean --
   `tests/bench/BenchLoopInvariantBoxed.idr` exercises the continue-path shape
   at 3,000,000 iterations specifically to make a per-iteration leak
   unmistakable, and to measure the resulting wall-clock difference
   (~25% faster than the pre-fix reboxing-every-time behaviour on this
   shape, `rc2/tests/bench.sh`).
7. `tests/Test110Loop/LoopInvariantParam.idr` (further down in the same
   file) -- loop-invariant expression hoisting's own positive case:
   `bound = limit * 2`, a `Native Int` `ROp` in the loop body's own
   unconditional prefix depending only on an already-hoisted
   native-shadow parameter, confirmed via `--directive dumprcexpr` to
   land outside `loop [...]` entirely, nested inside that parameter's
   own `RLet`.
8. `tests/Test110Loop/LoopInvariantParam.idr`'s own `sumOrCtx` (further down
   in the same file, absorbing the former `Test21BoxedInvariantNotHoisted.idr`)
   -- the negative case, and
   the single most important regression test this section's own work
   produced: a `Boxed`-`Rep` invariant `RCon` used only on the loop's
   exit arm, confirming it stays *inside* `loop [...]` and passes
   `valgrind` clean. Without `isNativeRep`'s own guard in
   `hoistInvariantPrefix`, this exact shape double-frees -- reproduced
   directly during development (`malloc(): unaligned tcache chunk
   detected`, confirmed with `valgrind` as a genuine double-free) --
   see the "Loop-invariant expression hoisting" section above for the
   full explanation.
