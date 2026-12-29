# Speculative, profitability-gated closure-argument specialization: investigated, designed, implemented

This document records a design considered as "Level 1" of the closure-
specialization idea `rc2/doc/loop-in-case-sinking.md`'s own "A related,
larger idea" section first raised (resolving a higher-order function's
own closure-argument `apply` to a direct named `call`, without
necessarily inlining the target's body). It also records a full
investigation of whether upstream Idris2's own `%spec` mechanism could
provide this for free, and why it can't for the concrete case that
motivated it. **Status: implemented, as `Compiler.RC2.Opts.SpecClosure`**
(disable with `--directive nospecclosure`) -- see "Implementation
notes" below for exactly what shipped, where it deviates from the
paper design this document otherwise still describes accurately, and
what verification found.

## Motivation

`idris2-missing-containers`' `Main.idr` has its own small `foldl`-
shaped traversal:

```idris
go : List String -> (String -> IO ()) -> IO ()
go [] _ = pure ()
go (x::xs) f = f x >> go xs f
```

`--directive dumprcexpr` confirms `Compiler.RC2.Opts.Loop` correctly turns
this into a real `RLoop`, and confirms `go` is the actual driver behind
both the `write` and `read` phases of `benchmarkHashMap` -- the two
phases this project's own profiling (`rc2/BENCHMARKS.md`) already found
dominating this benchmark's wall time. Every iteration of `go`'s own
loop does `apply v1 v3` -- a boxed, indirect closure dispatch
(`idris2rc2_applyClosure`) -- to process one element, even though, at
each of `go`'s own two real call sites in this program, the closure
handed to it is *not* an arbitrary runtime value: it's always the exact
same one specific top-level callback (the `IOHashMap.write`-driving one
for the `write` phase, a different `IOHashMap.read`-driving one for the
`read` phase).

If `go` could be cloned once per distinct closure target actually
observed, with that one clone's own `apply v1 v3` resolved to a direct,
named `call` to the known target, the per-iteration dispatch overhead
this session's own earlier investigation attributed to boxed closure/
interface-dictionary dispatch (`TODO.md`'s "Performance: interface-
dictionary method dispatch stays boxed..." entry, and this session's own
`HasIO`-polymorphism findings) would apply here too, for an ordinary
higher-order function argument, not just an interface method.

## Why not just use upstream `%spec`: full investigation

Idris2's own partial evaluator (`TTImp.PartialEval`, the `%spec`
pragma) was investigated as a way to get this for free, at the
frontend level, with no rc2 changes at all. Two real preconditions were
found empirically (via minimal repros, each confirmed with `--log
specialise:5` and by inspecting generated C), one of which was missed
on the first pass of this investigation and corrected mid-session:

1. **The specialized parameter must be explicitly named in the type
   signature itself**, not just in the defining clause. `%spec f` on
   `apply1 : (Int -> Int) -> Int -> Int` (parameter left anonymous in
   the signature, named only as `f` in the clause `apply1 f x = f x`)
   silently produces *zero* log output and *zero* specialized clone --
   not a logged failure, just complete silence, because `specArgs
   gdef` (the set of positions `%spec` actually marks) never gets
   populated for an unnamed signature position at all. Renaming to
   `apply1 : (f : Int -> Int) -> Int -> Int` with the exact same
   `%spec f` line immediately works, confirmed by `--log specialise:5`
   showing `New RHS: (prim__add_Int x[0] 1)` -- the specialized clone's
   entire body, target function included, fully unfolded to a bare
   primitive op with zero remaining indirection. This is a real,
   confirmed capability of `%spec`: it *can* specialize through an
   ordinary function-typed (closure) argument, not just an interface
   dictionary or a plain data value -- the earlier conclusion in this
   investigation's own first pass ("function-typed arguments aren't
   supported") was wrong, and is corrected here.
2. **The value passed at the call site must still be a genuinely closed
   term** (`PartialEval.idr`'s own `concrete = shrink tm none`, i.e. no
   free variables at all) -- unaffected by the naming fix above, and
   the actual reason this doesn't rescue `go`'s own real call sites.
   Confirmed with a second repro: `apply1 (addBase base) 5` inside a
   function `test base = ...`, where `addBase base` is a partial
   application capturing the *local* parameter `base` -- even with the
   signature-naming fix applied, this produces the identical silent
   zero-log-output non-attempt. `go`'s own two real call sites in
   `idris2-missing-containers` are exactly this shape: `go words $
   ignore . pure . hash h` (`h` is `benchmarkHash`'s own parameter) and
   `go dict $ \x => do ... hm ...` / `go words $ ignore . read hm`
   (`hm` is a local `let`-bound value in `benchmarkHashMap`) -- neither
   is a closed term, even though the underlying *code* each one
   ultimately runs is fixed and known at each call site. `%spec`'s own
   closedness requirement has no way to express "this closure's
   underlying code pointer is invariant even though its captured
   environment differs" -- a strictly weaker, but still exploitable,
   property that plain closedness doesn't capture.

**Separately, and orthogonal to both preconditions above**: upstream's
own `mkSpecDef` has no profitability gate at all. Its only fallback path
is for a genuine *elaboration error* during specialization (`handleUnify`'s
own error handler, `logC "specialise.fail"`, discarding the attempt and
reusing the original call) -- there is no check anywhere for "the
specialization succeeded (produced a real clone) but didn't actually
collapse to anything smaller or less indirect than the generic version."
Every call site whose specialized argument happens to be closed gets a
full clone unconditionally. This matches a real, previously-hit problem:
unrestricted specialization has caused real code-size blowup before, with
no built-in mechanism to hold it back. This is the second half of this
document's own motivation, independent of whether `%spec` could even
reach `go`'s own call sites at all.

## The proposed rc2-native design

Given `%spec` can't reach the motivating case (closedness) and has no
profitability gate even where it can fire, this section designs an
rc2-side mechanism operating on `RCExp` after the point `Compiler.RC2.Opts.ConstFold`
already runs, reusing the same "is this closure argument a compile-time
constant" detection `RCConstPartial` (`rc2/doc/const-closure-fold.md`)
already provides -- which captures exactly the "code pointer invariant,
environment may differ" property `%spec`'s own closedness check cannot,
since `ConstFold`/`InlineCExp`'s own reasoning already operates after
lambda-lifting, on the *lifted* closure value itself (`partial
Main.{benchmarkHashMap:19} missing=2 [v85, v80]`), not the pre-lift
surface term with its free-variable captures.

### 1. Candidate detection

For each call site of a function `g` (`go` in the motivating case) where
one of `g`'s own parameters is used only via `apply` inside `g`'s own
body, check whether the *argument* supplied at this call site is --
after `ConstFold` -- provably always the same named top-level function,
independent of which free variables it happens to close over. This is
weaker than full closedness: `partial Main.{benchmarkHashMap:19}
missing=2 [v85, v80]` and `partial Main.{benchmarkHashMap:19} missing=2
[v200, v201]` (two different call sites capturing *different* locals
but naming the *same* underlying function) both count as "the same
target" for this purpose, even though neither is a closed term in
`%spec`'s own sense. Collect the *set* of distinct targets `g` is ever
called with, program-wide.

### 2. Speculative clone + re-fold, one attempt per distinct target

For each distinct target found in step 1 (memoized -- a given `(g,
target)` pair is only ever attempted once, however many call sites
share it, bounding the total number of clones to the number of
*distinct* targets actually observed, not the number of call sites):

- Clone `g`'s own body, rewriting every `apply` of the specialized
  parameter into a direct `call target [...]` (with `target`'s own
  captured/free arguments threaded through as extra parameters on the
  clone, the same shape `Compiler.RC2.Opts.InlineCExp`'s own existing splicing
  machinery already handles for an ordinary call-free callee).
- Re-run `ConstFold`/`InlineCExp` on *just this clone* (not the whole
  program again) to let any further folding this direct call newly
  exposes actually happen -- e.g. if `target` is itself small and
  call-free, `InlineCExp`'s existing Criterion A can now reach it, since
  the call is no longer hidden behind `apply`.

### 3. Profitability check -- the actual gate

Walk the *folded* clone's own body and check: does it still contain any
`apply` node targeting the specialized parameter (or, transitively, the
same class of boxed dispatch the specialization was trying to remove)?

- **No remaining `apply` of that kind** -- the specialization actually
  achieved what it set out to (the `apply1`/`inc` repro's own
  `New RHS: (prim__add_Int x[0] 1)` is the ideal instance of this:
  every trace of indirection gone). **Keep the clone**; redirect every
  call site sharing this `(g, target)` pair to it.
- **Still present** -- the closure escaped somewhere the fold couldn't
  reach (stored in a data structure, returned, applied inside a branch
  the fold didn't resolve, etc.) -- the clone bought nothing over the
  generic version, just a second copy of the same indirection.
  **Discard the clone**; every call site keeps calling the original,
  generic `g`.

This is deliberately a **structural**, not a size-threshold, check --
it answers "did this remove the exact indirection it was built to
remove," not the fuzzier "did this come out smaller," which would risk
rejecting a genuinely good but textually larger result or accepting a
small but useless one. It's also cheap to compute: a single linear walk
of the already-folded clone, no separate cost model needed.

## Why this is architecturally new for rc2

Every existing rc2 pass (`InlineCExp`'s Criterion A, `ConAltNative`,
`ConstFold` itself, the sinking transform in `loop-in-case-sinking.md`)
decides eligibility *before* transforming, from the untransformed
input's own shape -- a pure, one-directional "check, then rewrite"
pipeline stage. This design instead transforms *speculatively* first
and decides based on the *result* -- a "try, then keep or discard"
shape with no existing precedent in `Compiler.RC2`. Not a soundness
concern (a discarded clone is simply never referenced by anything, so
it costs nothing at runtime and can be dropped by `Compiler.RC2.Opts.DeadCode`
same as any other unreferenced definition) -- but worth naming
explicitly as a new kind of pass architecture before building it, not
a small extension of an existing one.

## Relationship to `loop-in-case-sinking.md`

That document's own "related, larger idea" section considered inlining
a small loop-only function into an already-looping caller, and found it
needs genuine nested-loop support (`Compiler.RC2.Opts.DualABI`'s
`loopContinueNativeReads` becoming a stack) whenever the specialized-
and-inlined target itself turns out to be (or contain) a loop. This
document's own design is deliberately narrower and avoids that
dependency entirely: step 2 above resolves `apply` to a direct `call`
and opportunistically re-folds via `InlineCExp`'s own existing (unchanged)
Criterion A -- it never forces inlining of a target that Criterion A
itself would reject (e.g. because the target contains its own further
calls, or is itself a loop). A target that happens to be a loop simply
stays a direct `call` after step 2 (no `apply`, already a real win) and
is never spliced into the caller's own loop body -- so the profitability
check in step 3 above passes on its own terms (no more `apply`) without
ever needing to inline the target's body or produce nested `RLoop`
nodes. **This design needs no nested-loop support at all**, unlike the
"related, larger idea" it grew out of.

## Implementation notes: what shipped, and where it deviates

`Compiler.RC2.Opts.SpecClosure` (own module doc comment has the fuller
version of this) implements Steps 1-3 above essentially as designed,
running once between `Compiler.RC2.RC2`'s own `foldConstProgram` and
`insertMemoize`. Two real gaps surfaced during implementation, both
required for `go` itself -- this document's own motivating case -- to
specialize at all, so neither is optional polish:

- **`missing > 1` needed its own chain-walking detection/rewrite**,
  not just a single `RApp` node. `RApp`'s own two operands are bare
  `RCLocal`s, never a nested `RApp`, so a curried `f a1 a2` (two more
  args needed) ANF-normalizes to `RLet tmp (RApp f a1) (RApp tmp a2)`,
  not one node. This matters more than it might look: an ordinary
  `String -> IO ()` callback -- exactly `go`'s own shape -- lowers to
  `missing = 2` here (the real argument, then the hidden `%World`
  token IO's own calling convention threads through), never
  `missing = 1`. A first cut of this module that only handled
  `missing == 1` compiled fine and ran correctly on everything, but
  silently never fired on `go` itself. `chainArgs`/`chainCount` in
  `SpecClosure.idr` do this walk; only the exact shape (each apply's
  result immediately feeding the next, nothing else interposed) is
  recognized -- a chain interrupted by anything else is left alone,
  conservatively.
- **A parameter passed straight through to a self-recursive call
  needed explicit handling.** `go`'s own trailing `go xs f` is exactly
  this: the closure parameter isn't only applied, it's also threaded
  unchanged into the next iteration -- the ordinary shape for any
  structurally-recursive traversal, not a corner case. Without
  redirecting that recursive call to the clone too
  (`rewriteSelfCall`/`selfPassthroughOccurrences`), only the very first
  element of any list would ever get specialized, since every
  subsequent iteration would still recurse into the generic,
  un-cloned `g`.

**Not implemented**: re-running `InlineCExp` on a clone, the other half of
Step 2. `Compiler.RC2.Opts.InlineCExp` is a whole-program `NamedCExp`-to-`NamedCExp`
pass that already ran once, before this pipeline stage, at the
pre-RCExp level -- re-invoking it on a single already-built RCExp
clone isn't something its current architecture supports (this is the
"Open questions" section's own "Where in the pipeline this runs"
question below, resolved that way). Only
`Compiler.RC2.Opts.ConstFold`'s `foldConstDef` is re-run on a clone here. A
`target` that's itself small and call-free is therefore not
opportunistically inlined into the clone -- it stays a real direct
call, which is still the win Step 3 checks for, just not the
additional one the paper design's own Step 2 also described.

**Verification**: a hand-written `go`-shaped repro (two call sites,
two distinct captured-closure targets, missing = 2 throughout)
specializes correctly under both `--directive noloop` and the default
pipeline -- `apply` fully resolved to a direct call, the self-
recursive call redirected to the clone, the generic `go` itself fully
dead-code-eliminated, correct program output. `rc2/tests/verify.sh`'s
full suite (85 tests + valgrind) passes; `refc-suite`'s own
`callingConvention` test needed its golden C output regenerated, not
because of any behavior change in the code it exercises, but because
this pass also universally specializes `PrimIO.unsafePerformIO`'s own
boilerplate `apply` (a real, if incidental, additional case that
matches the same shape), which shifts unrelated `tmp_N` numbering
elsewhere in the generated file. Against a real workload
(`idris2-missing-containers`' own `benchmarkHashMap`, this document's
own motivating benchmark), no measurable wall-time improvement (12.04s
vs. 12.09s, within noise) -- consistent with `rc2/BENCHMARKS.md`'s own
prior finding (a separate investigation, made before this pass
existed) that this specific workload's dominant costs are
interface-dispatched hashing and `IOHashMap`'s own `IORef`/list-
traversal write phase, neither of which is the "closure passed as an
ordinary function argument" shape this pass targets. The design's own
reasoning and the win it targets are still real -- `go` itself
specializes exactly as designed -- this particular external workload
just doesn't happen to spend its time there.

## Internal structure (`SpecClosure.idr`)

The module's own doc comments are deliberately short pointers back to
this section now -- this is the one place the reasoning lives.

**Records.** `KnownClosure` (`target`/`missing`/`capturedArgs`) mirrors
one `RUnderApp`'s own three fields -- `target`/`missing` are the part
that must agree for two call sites to count as "the same target";
`capturedArgs` is the per-call-site values, which vary freely (the
`[v85,v80]` vs. `[v200,v201]` example above). `Opportunity` records one
call site's own `(callee, argPos, KnownClosure)`. `Bound` maps a live
`RCLocal`'s `Int` id to the `KnownClosure` it's known to hold, built
forward through a definition's own body and never popped: `normalizeDef`
assigns every id once, monotonically, per definition, so no id is ever
rebound within one definition's own body -- an entry inserted anywhere
stays correct for the rest of that body, nested case alternatives
included.

**Finding a known closure at a use site (`lookupKnown`).** Either
`RCLoc i` traced through `Bound` to an enclosing `RUnderApp` (the
general, non-zero-capture case), or a bare `RCConstPartial n missing`
sitting directly in the argument position, no `Bound` lookup needed --
this is what a *zero*-capture `RUnderApp` already becomes by the time
this pass runs: `ConstFold`'s own narrower constant-closure folding
(`rc2/doc/const-closure-fold.md`) already substitutes it at every use
site, leaving no `Bound` entry to trace back to. Confirmed the hard
way: this module's own motivating repro (`mkTarget prefix`, `prefix` a
string literal) takes exactly this path -- the literal folds away
first, and an earlier version of `lookupKnown` that only ever checked
`Bound` missed it entirely.

**Chain detection (`chainArgs`/`chainCount`).** `RApp`'s own two
operands are bare `RCLocal`s, never a nested `RApp`, so a curried
`v a1 a2` (two more args needed) ANF-normalizes to `RLet t (RApp v a1)
(RApp t a2)`, not one node. `chainArgs` chases that shape level by
level -- `v` at the first apply, each fresh intermediate at the next --
allowing the *last* apply to be a bare tail expression instead of one
more `RLet` (nothing inside the chain needs to name the final result).
Only the exact shape matches; anything interposed (an unrelated `RLet`,
a case split, ...) leaves the whole chain unspecialized, deliberately,
rather than give partial credit. `chainCount` tries `chainArgs` at
every node on the way down, since a chain's own root can be any
sub-expression -- `go`'s own real body roots one inside the *value* of
an outer, unrelated `RLet`.

**Self-recursive passthrough (`selfPassthroughOccurrences`,
`rewriteSelfCall`).** See "Implementation notes" above for why this
exists at all. `paramUses` credits each passthrough
occurrence against `countUsesR`'s own total instead of requiring the
parameter to occur exactly once outright. `rewriteSelfCall` then
redirects any such recursive call, in the built clone, to the clone
itself, splicing `capturedParams` into the position the original
closure argument used to occupy.

**Safe fresh ids (`maxVarInBody`, `freshIdsFrom`).** A clone's new
captured-value parameters must never collide with an id `g`'s own body
already uses. Allocating them from this module's own `FreshId` ref
doesn't work -- it has no relationship to any one definition's own
numbering (which itself restarts at 0 per definition, `normalizeDef`'s
own `nextVarId`), and collided in practice, confirmed as an actual
"redeclared with a different kind of symbol" C compile error the first
time this was tried. `maxVarInBody` instead finds the largest `Int`
already bound anywhere in `g`'s own body plus its own arguments, and
`freshIdsFrom` counts up from there. Two gotchas, both confirmed by
real compile failures rather than caught in review:
- `maxVarInBody` must count `RConAlt`/`RConstAlt`'s own pattern-binder
  ids too, not just `RLet`'s. It deliberately does *not* go through
  this module's shared `foldSubExprs` combinator (below) for its
  `RConCase`/`RConstCase` cases -- that generic per-child recursion has
  no hook for a constructor alt's own binder list, and silently
  dropping those ids reproduced the exact same class of id collision
  the paragraph above describes.
- `freshIdsFrom n` is deliberately not `[1 .. n]` range syntax:
  Idris2's own `Enum Nat` gives `[1 .. 0] = [1, 0]`, two elements, not
  `[]` -- which silently manufactured two spurious captured parameters
  every time the real capture count was 0, until an actual C compile
  failure (a clone declared with more parameters than any of its call
  sites ever passed) caught it.

**Shared structural recursion (`mapSubExprs`, `foldSubExprs`).** Every
walk in this module that isn't `maxVarInBody` recurses into exactly
`RLet`/`RCmpCase`/`RConCase`/`RConstCase` (the only constructors that
can hold a nested `RCExp` in this pass's strictly-pre-Phase-2 input --
no `RDup`/`RDrop`/`RFree`/`RReleaseReuse`/`RReuseOffer`, `RLoop`/
`RLoopContinue`, `RAppNameRep`/`RAppFFIInline`, or `RMemoize` can occur
here) the same way, once a node's own special case doesn't match.
`mapSubExprs f` rebuilds a node via `f` on each child (`RCExp ->
RCExp` rewrites); `foldSubExprs op z f` combines each child's `f`
result with `op`, `z` for a childless leaf (`RCExp -> a` walks). Six
near-identical hand-written copies of this collapsed into these two
combinators; `maxVarInBody` is the one function that can't use
`foldSubExprs`, per the gotcha above.

**Profitability + redirection (`stillAppliesParam`,
`redirectCallSites`, `buildClone`).** `stillAppliesParam` is Step 3's
own gate: a plain `countUsesR` check on the folded clone (unlike
`paramUses`'s own chain-aware count) is enough, since any
survival of the parameter after `rewriteApply` already tried to remove
its one occurrence means the specialization didn't fully take.
`redirectCallSites` retraces `Bound` the same way `collectOpportunities`
did, so it can tell which call sites share the *specific* target a kept
clone was built for -- a call site naming a different target for the
same `(callee, argPos)` is left calling the generic `g`, per the
per-target memoization design. `buildClone`'s own `capturedCount`
parameter is taken from one witnessing call site and assumed consistent
across every call site sharing its `(callee, argPos, target, missing)`
key, true by construction (the same `target` name/arity everywhere it's
referenced).

## Open questions / risks

- **Multiple specialized parameters on one function**: measured and not
  worth implementing (see "Multiple specialized parameters and stored
  uses: measured, not pursued" at the end of this file); not
  implemented. `go` only has one closure parameter; a function with
  several would need the candidate set in step 1 to be a set of
  *tuples* (one target per parameter), multiplying the number of
  distinct `(g, targets...)` clones attempted -- still bounded (by the
  product of each parameter's own distinct-target count, typically
  small), but not designed in detail here, and `SpecClosure.idr`'s
  actual implementation only ever specializes one parameter position
  at a time.
- **Where in the pipeline this runs**: resolved -- a new step, right
  after `foldConstProgram` and strictly before `insertMemoize`, *not* a
  refinement of `InlineCExp` itself (`InlineCExp` stayed completely untouched;
  see "Implementation notes" above for why re-running it on a clone
  isn't done).
- **Re-annotating a clone's own ownership**: resolved, and simpler than
  expected -- a kept clone is inserted into the same `List (Name,
  RCDef)` `toRCDefs` already threads through `annotate`/`Reuse`/
  `ConAltNative`/`Loop`/etc. afterward, so it gets exactly the same
  treatment as any other definition with no special-casing needed at
  all. `SpecClosure` itself never calls `annotate`.
- **Interaction with `DupMerge`/`Loop`**: resolved by the full
  `rc2/tests/verify.sh` suite passing (85 tests + valgrind, 0 leaks) --
  no conflict observed against the real pipeline order.
- **No profiled evidence yet that keeping this bounded (memoized per
  distinct target) actually avoids real-world blowup**: partially
  addressed -- `idris2-missing-containers`' own `benchmarkHashMap`
  compiles and runs correctly with this pass enabled, with no observed
  code-size or correctness issue, but its own workload doesn't happen
  to exercise a function called from *many* distinct closure targets,
  so the memoization bound's own behavior under real stress is still
  unmeasured. The synthetic stress case (a function called from many
  distinct closure targets) this entry originally called for hasn't
  been built.

## Iteration

Both specialization halves run in rounds: `applySpecRounds` (SpecClosure.idr)
runs the closure half then the constant-constructor half, and repeats
until a round keeps no new clone, because a kept clone's own body can
expose a key for either half (a clone's folded body passing a now-known
closure on, or a constant-constructor clone whose bound field is a
constant closure handed to another function). Each round works on the
previous round's rewritten program; the kept keys and the redirect
tables are carried over, so a key kept earlier is never cloned again and
a call site a new clone exposes is still redirected to an earlier clone.
`FreshId` is bracketed once around the whole loop, so clone names are
unique across rounds.

Each definition keeps two lists of potential call sites for the duration
of `applySpecRounds`. Each half collects its list the first time it sees
the body. A cached empty list saves the walk on subsequent rounds too.
A new clone or a redirect in either half starts with both lists unknown.
For example, redirecting a captured dictionary in a partial application
can change the closure target the next round sees.

Each half retries keys that have yet to produce a kept clone. It checks
all the sites against the complete set of kept keys, including earlier
rounds, before walking a body to redirect calls. The closure sites include
eligible `RDelay` captures. The constant-constructor sites include
`RUnderApp` captures. A new clone goes through redirection immediately,
before it has any cached sites.

`Test106TransitiveSpec/SpecIterate.idr` needs the second round (`applyAll incr` only exists inside
the constant-constructor clone of `run`; `applyAll` applies its closure exactly once; it would qualify with more chains too, see "Multiple apply chains").

Measured on `idris2-lsp` (`--directive timing` prints a `SpecRound` line
per round), clones kept per round (closure / constant-constructor):

| Round | closure | const-con |
|---|---|---|
| 1 | 6292 | 1429 |
| 2 | 747 | 163 |
| 3 | 122 | 13 |
| 4 | 0 | 1 |
| 5 | 0 | 0 |

Convergence is in 4 productive rounds plus one confirming round, and the
later rounds are tiny. The cap `specMaxRounds` is 8: the observed
convergence plus a margin of three rounds. It is a safety bound; the
loop normally ends by the no-new-clone test. Result against the single
round: the RCExp dump grows from 666,813 to 668,089 lines (+0.2%),
`apply` nodes drop from 2,923 to 2,887, compile time is unchanged (52.1 s).

## Transitive specialisation (2026-09-26, implemented 2026-09-27)

Status: implemented, with the deviations noted under "Results".
Motivation is in `TODO.md`,
"`sort` against Chez": the unspecialised comparator costs about 0.6s
of a 1M-element `sort`'s 4.18s, the second-largest cause.

### The gap

`Data.List.sortBy cmp xs` never applies `cmp` itself. It passes it on:
- to `mergeBy cmp`, which applies it;
- to `sortBy` again, as a self-recursive passthrough.

`paramLooksSpecializable` (now `paramUses`) required exactly one apply chain, so
`sortBy`'s `cmp` does not qualify. `mergeBy` is only ever called with
`sortBy`'s parameter, never with a known closure, so it has no
opportunity either. Even `sortBy compare xs` written directly in `main`
therefore stays generic. Every comparison then costs an
`idris2rc2_applyClosureN` dispatch, refcount traffic on the closure and
its arguments, and a boxed `Ordering`.

### Forwarding as a third kind of use

A closure parameter `v` of `g` may be used in three ways:

1. **Applied:** an apply chain of length `missing`, as today. More than
   one chain is allowed only under the bound in "Multiple apply chains".
2. **Self passthrough:** the same argument position of a self call, as
   today.
3. **Forwarded (new):** passed at position `q` of a call to another
   function `h`.

Eligibility becomes a whole-program property of a
`(function, argPos, missing)` triple. Call a triple *closed* when every
use of its parameter is one of the three, and every forwarding target
`(h, q, missing)` is itself closed.

This is a greatest fixpoint: start with every triple whose uses are
only of those three kinds, then repeatedly remove triples that forward
to a removed one. Mutual forwarding (`g` to `h` to `g`) stays in.

### Building the clones

Keys stay `(callee, argPos, target, missing)`. The work list starts
with today's opportunities.

Building a clone for key `(g, p, target, missing)` does what
`buildClone` does now:
- the parameter becomes the captured parameters;
- apply chains become direct calls to `target`;
- self calls go to the clone.

In addition, every forwarding site `h [.. v@q ..]` in the clone
becomes an opportunity for key `(h, q, target, missing)`. Its known
closure is the clone's own captured parameters, so the key is added
to the work list if it is not there already.

For the redirect to recognise the forwarded value, the clone rebinds
`v` at entry, and only if it has forwarding sites:
- with no captures (a constant closure such as `compare`), `v` is
  simply the constant, `RCConstPartial target missing`;
- with captures, `v` is `let v = partial target missing [captured..]`.

`redirectCallSitesTable` then treats a forwarding site like any other
call site with a known closure. Once every forwarding site has been
redirected, nothing reads `v`. The constant case leaves nothing
behind; the partial case leaves a dead `let`, which must be deleted
before RC (a later round of ConstFold on the clone, or a
dead-pure-let sweep).

### Acceptance

A clone is accepted when its parameter is no longer referenced once
its forwarding sites are redirected to *accepted* clones. That is again
a greatest fixpoint over the clones built in this round:
- start with all clones whose apply chains folded away;
- drop any clone with a forwarding site whose target clone was dropped;
- repeat until nothing changes.

The redirect table then holds the accepted set. It is applied once over
the original definitions plus the accepted clones, as today.

### Pipeline position: unchanged

`sort`'s comparator is already a constant when SpecClosure runs.
`Compiler.RC2.Opts.InlineCExp` splices `sort` into its caller on the named
case trees, and ConstFold folds `compare` out of the constant `Ord Int`
dictionary. A dump with `--directive noearlyinline --directive
nolateinline` shows `call Data.List.sortBy [#{{csegen:25}:2}/2~closure,
..]` in `main`.

So the transitive extension alone covers both `sort` and a direct
`sortBy compare`. The rounds under "Iteration" cover a dictionary that
SpecConstCon alone makes constant.

### Bounds

- **New keys** come only from forwarding a known closure along a call
  chain. Each key is built at most once (memoised by key), so the round
  terminates.
- **Code size:** a clone per `(function, target)` along the chain.
  idris2-lsp's clone count and build time are the numbers to watch
  (`--timing 3`, and the pass's own `--directive timing` step times).

### Results (2026-09-27)

**Implementation.** In `SpecClosure.idr`:
- `paramUses` replaces `paramLooksSpecializable` and returns the
  forwarding sites.
- `buildClone` rewrites the forwarding sites to pass a known closure.
- A work list (`buildAll`) adds each clone's forwarding keys.
- `acceptClosed` keeps the greatest subset whose forwarding sites all
  find an accepted clone.
- `dropDeadEntryClosure` removes the entry-bound closure once the
  redirect has used it.

Eligibility is not computed up front as a whole-program fixpoint.
A key whose callee uses the parameter any other way simply builds no
clone, and acceptance then drops everything that forwards to it.

**Apply chains (historical experiment).** The design allowed any number. On
idris2-lsp that accepted 8,860 clones instead of about 6,300. Of those,
987 applied the closure more than once and 1,605 forwarded it, and the
final RCExp grew by 18%. `sort` needs no second chain (`mergeBy`
applies `cmp` once), so the rule was limited to one chain (later relaxed,
see "Multiple apply chains"):

| idris2-lsp, final RCExp | before | any number of chains | at most one |
|---|---|---|---|
| definitions | 19,528 | 19,807 | 19,149 |
| `rc2_specClosure_*` definitions | 740 | 1,606 | 906 |
| lines | 668,914 | 792,159 (+18%) | 694,148 (+3.8%) |

With at most one chain, 7,299 clones are accepted, 1,086 of them
forwarding. The pass takes about 1.1s on idris2-lsp. `rcexpr-lint`
finds no anomalies.

**Speed.** `sort` of 1M `Int`s takes 1.11s instead of 1.49s (Chez:
1.23s). The comparator in the `mergeBy` clone is now a direct worker
call.

**Executable size** (text, bytes):

| | before | after |
|---|---|---|
| `sort` | 87,588 | 91,316 (+4.3%) |
| map/filter | 70,835 | 70,595 |
| closures | 66,035 | 65,787 |
| `missing-containers` | 114,573 | 114,573 |
| the 69 other smoke tests, summed | 4,007,625 | 4,004,761 |

Only `sort` grew: it now holds a specialised `sortBy` and `mergeBy`.
Where a clone replaces generic code outright, the generic version is
dropped as dead, so some programs shrink.

**Tests.** `Test106TransitiveSpec`, compared against Chez:
- `sortBy compare`, `sort`, and a descending `sortBy`.
- A closure capturing `k`, forwarded through `twice` to `applyAll`.
  With `--directive nolateinline`, the dump shows both clones, the
  captured value passed straight through, and no leftover partial.
- `evens`/`odds`, forwarding to each other.
- `stash`, which also stores its closure and so stays generic.

Its helpers are larger than InlineCExp's threshold, and `twice` has two
callers, so none of them is inlined before this pass.

## Files

- `rc2/src/Compiler/RC2/Opts/SpecClosure.idr` -- the actual implementation.
  Its own module doc comment covers everything in "Implementation
  notes" above in more detail, close to the code it describes.
- `rc2/doc/directives.md` -- `--directive nospecclosure`, this pass's
  own disable flag.
- `rc2/doc/loop-in-case-sinking.md` -- the design this one's own "Level
  1" grew out of, and the "related, larger idea" section whose nested-
  loop dependency this design was specifically shaped to avoid.
- `rc2/doc/const-closure-fold.md` -- `RCConstPartial`, the existing
  "is this closure a compile-time constant" detection step 1 reuses
  for the zero-capture case (`SpecClosure.idr`'s own `lookupKnown`
  handles the non-zero-capture case itself, via `Bound`/`RUnderApp`
  tracing -- `RCConstPartial` alone doesn't cover it, see that
  function's own doc comment).
- `rc2/src/Compiler/RC2/Opts/InlineCExp.idr` -- Criterion A / existing splicing
  machinery; investigated as a candidate for step 2's own "re-fold"
  half, ultimately not reused (it works on named case trees, pre-RCExp, and
  already ran once by the time this pass runs -- see "Implementation
  notes" above) -- still directly relevant to the "why no nested-loop
  dependency" argument below.
- `idris2-src/src/TTImp/PartialEval.idr` -- upstream's own `%spec`
  mechanism, fully investigated here: `specArgs`/`getSpecArgs`'s own
  naming and closedness requirements, and `mkSpecDef`'s own error-only
  (not profitability-gated) fallback.
- `idris2-missing-containers`'s `test/src/Main.idr` -- `go`, this
  document's own motivating real-world case, and `rc2/BENCHMARKS.md`
  for the prior investigation explaining why this pass doesn't move
  the needle on that package's own `benchmarkHashMap` despite
  specializing `go` itself correctly.

### Multiple apply chains

The closure half accepts a callee that applies its closure parameter
more than once only when both hold (`paramUses`, `multiApplyMaxSize`
in `SpecClosure.idr`):

- the closure has no captured values (a constant closure), and
- the callee's body has at most 16 `RCExp` nodes.

A callee with at most one chain is accepted as before. `rewriteApply`
already rewrites every chain, so the bound is a code-size policy, not a
correctness condition.

Why a bound: the unbounded experiment above grew the final RCExp by 18%.
A later measurement on idris2-lsp found 339 keys rejected only for
having more than one chain (279 constant closures, 60 capturing), and a
naive estimate from callee sizes (sum of body sizes) said +1.5% to +2.1%.
The real growth is larger because accepted clones expose forwarding
clones. Final idris2-lsp RCExp, same machine, after the fixpoint:

| variant | lines | definitions | `apply` | compile |
|---|---|---|---|---|
| at most one chain (previous rule) | 668,089 | 17,552 | 2,887 | 53.9s |
| any closure, body <= 64 | 710,312 (+6.3%) | 18,203 | 2,863 | 54.4s |
| any closure, body <= 32 | 708,416 (+6.0%) | 18,188 | 2,869 | 54.5s |
| constant closure, body <= 64 or <= 32 | 705,357 (+5.6%) | 18,126 | 2,875 | 54.4s |
| constant closure, body <= 24 | 668,152 (+0.01%) | 17,550 | 2,875 | 53.7s |
| constant closure, body <= 16 (chosen) | 668,152 (+0.01%) | 17,550 | 2,875 | 53.7s |

The growth jumps between 24 and 32 nodes, and 16 and 24 measure the
same, so 16 is chosen for the larger margin below the jump. With the bound
at 16, 181 multi-apply clones are kept (507 forwarding clones in all,
against 426), and the `apply` count drops by 12. Test130MultiApplySpec
covers a callee applying its closure two and three times (also through
a forwarding `map f`), a callee over the bound and a capturing closure,
which stay generic.

**Speed.** A micro-benchmark of a 1M-element `sort` plus a non-tail
recursive function applying its constant closure twice runs in 1.13s
instead of 1.33s.

### Multiple specialized parameters and stored uses: measured, not pursued (2026-10-06)

Item "multiple specialized parameters" was measured on `idris2-lsp`
after the fixpoint iteration and the multi-apply relaxation, before
deciding whether to build joint clones.

**Leftover call sites.** After the last round 657 closure-half call
sites (31 distinct `(callee, position set)` tuples) and 153
constant-constructor call sites (27 tuples) still pass known values in
two or more argument positions. The rounds already cover the sequential
case: specialising one position makes the next position's key appear in
the next round. What remains is not a missing multi-position clone but
the way the parameter is used.

**Why one-position clones did not cover them** (closure half, per
position; the const-con half is smaller): stored 1,123, escape 133,
apply with a different argument count 41, captured with several apply
chains 7. A joint clone over the final bodies succeeded for 3 tuples
(about 9 nodes) in the closure half and none in the const-con half, out
of 362,304 nodes, so joint clones would add under 0.003%. Multiple
specialized parameters are therefore not worth implementing.

**What "stored" is.** The measurement (its counter has since been
removed, see the git log of `SpecClosure.idr`) counted a constructor field and a
captured argument of a partial application. For the closure half it is
almost entirely the second: 1,121 of 1,123 are an `RUnderApp` capture
(a closure held by another closure), 2 are a constructor field. 998 of
them are a callee that is itself a bare wrapper made by
`ArityRaiseCExp` (`f = \w => rc2_raised_f args w`), which captures its
own arguments, so arity raising cannot remove them; most are
`schExtCommon`, the Chez backend's code generator inside `idris2-lsp`,
so this is skewed towards that one input. Of the capturing lambdas that
have the shape arity raising targets (missing one argument, in tail
position), only 72 key-position pairs remain and 62 of them are outside
the raise plan because the tail is an `apply` (54) or a plain value (8);
the second arity raise, which runs after specialization, does not
include them either.

**Running arity raising before specialization.** Adding one pre-RC
`applyArityRaise` before `applySpecRounds` cut stored from 1,123 to 117
but moved the leftovers to "alone-OK but a second known position"
(21 to 1,027). The result on `idris2-lsp` was 39 fewer applies
(2,875 to 2,836), 0.05% fewer lines and a slightly longer build (one
run each, noise not measured); the seven related tests passed either
way. Left as is.

Not tried: expanding a bare wrapper at its call sites so the raised
body is specialised directly; joint clones for the 1,027 "second known
position" keys, which the final-body trial above suggests are not
joint-profitable.

## Forcing a closure parameter (2026-10-14)

`Prelude.Types.maybe` and `either` take their function arguments as
`Lazy (a -> b)`, so their bodies reach the argument through `let t =
force p in apply t [x]` and the apply chain is rooted at `t`, not at the
parameter `p`. `paramUses` counted the `force` as a use that is none of
chain, passthrough or forwarding, so no clone was ever built: in
idris2-lsp's final IR 234 calls to `maybe` and 5 to `either` stayed
generic, 155 of the `maybe` ones with a known closure (103 constants,
52 partial applications).

`unforceParam` (in `tryOneKey`, before `paramUses` and `buildClone`)
rewrites `let t = force p in rest` to `rest` with `t` renamed to `p`.
That is only valid in the clone, which is entered with a known closure
in `p`; a closure is not a lazy cell, so `idris2rc2_force` returns it
unchanged. The generic function keeps its `force`. Any other use of the
forced value (stored, passed on) makes `paramUses` reject the key as
before. The pass runs before the reference counts are inserted, so
there is no `postDrop` to carry over.

The delay cell of a `Lazy` argument that is a real `delay` (about 12%
of the calls) is not touched: it is not a known closure. Test:
`Test106TransitiveSpec/LazyFuncSpec` (`check.sh`: no call to
`maybe`/`either` left; `--directive nospecclosure` fails it).

- Measured on idris2-lsp (32.4k definitions, 12.2k opportunities): flattening per-definition opportunity lists with `concatMap` (left-nested `++`) cost ~0.9s of the pass's own time; grouping into the map as collected avoids it. A per-key CAF-table rebuild and call-site redirect (O(distinct keys x program size)) was impractically slow and is done once per round instead.

## A delayed cell (2026-12-04)

A stream `walk step n = n :: walk step (step n)` captures both `step` and the next `n` in the
`delay` of its tail, and Prelude's `countFrom` (the ranges `[n ..]` and `[n, m ..]`) is the same
shape. Until then a known closure was recognised only as an argument of a named call
(`RAppName`), so the `delay` kept the function in every cell and the thunk applied it through a
closure call.

`collectOpportunities` takes the arguments of an `RDelay` with at least two of them as well, and a
closure qualifies there only when it is a constant closure that captures nothing and misses one
argument (`delayedMethod`: `RCConstPartial n 1 []`). A delayed cell owns its captures until it is
forced or discarded; erasing an immortal closure with no capture from it takes nothing from that
ownership, and the other fields keep their order. The clone is built as for a call. The same
reading of a delay as a use applies to the accounting of the parameter (`paramUses`: a
self-passthrough and a forwarding site count in a delay when `captured == 0 && missing == 1`), to
the redirect of the call sites (`redirectCallSitesTable`) and to `rewriteSelfCall`. A redirect
matches the callee, the target and the number of arguments the closure misses
(`RedirectEntry` carries `missing`), so a closure of another arity is not taken for it. A
capturing closure (`\x => x + k`, the step of `[k, k + 2 ..]`) and a delay with one argument are
left as they were.

Measured, master (`9927bb60`) against the change:

| program | master | with the change |
|---|---|---|
| `walk inc 0`, 20 M elements summed (time) | 1.60 to 1.62 s | 1.32 to 1.39 s |
| the same, 2 M elements (instructions) | 1.527 G | 1.293 G (-15%) |
| `sum (take 5 M [0 ..])` and `[0, 3 ..]` (time) | 1.37 to 1.40 s | 1.22 to 1.23 s |

In the final IR of `rc2-norepl` 15 of 1,268 `delay`s take a constant closure with no capture; nine
of them, all Prelude's `countFrom`, are redirected to clones (9 definitions more, the text 1 KB
larger, `dup`/`drop` calls 7 more); the other six, in `parserCommandsForHelp`, have no second
function to specialise on. Results are the same and valgrind finds nothing lost on the examples.
Test: `Test106TransitiveSpec/DelaySpec` (`check.sh`: a `walk` clone is delayed with `n` alone, no
`delay` of a constant closure is left, the capturing step keeps the generic thunk;
`--directive nospecclosure` fails it).

## Closures that stay unspecialised: measured (2026-11-04)

The counts below come from a script over the final IR of `rc2-norepl` (master
`9d83d96`); the reasons given for each row were read from `SpecClosure.idr`, not
tested by changing it. The input differs from the idris2-lsp numbers above.

A clone is made per (callee, argument position, closure function, missing), and the
captured values are passed to it as parameters (see "Internal structure"). So
the cases that a clone would serve are the ones that recur: 540 call sites pass
a closure built right there (`RUnderApp`, or `RDelay` for a lazy value) as an
argument; 221 of them are the only site of their (callee, closure function) pair
and are left out. The other 319 sites form 72 pairs seen at two or more sites with
different captured values, of which 318 sites could be assigned to a row:

| how the callee body uses the parameter | sites | pairs |
|---|---|---|
| no `apply` of it: passed on or stored (`fromMaybe`, the message of `log`); whether the receiver applies it was not followed | 167 | 37 |
| `apply` with exactly the missing number of arguments | 107 | 23 |
| `apply` with fewer arguments than missing (a `Core` action built per call: `foldl` over `foldlC`) | 25 | 6 |
| no `apply`; captured by another closure (`alterAnnotations`) | 14 | 4 |
| `apply` with more arguments than missing | 5 | 2 |

- Row 2 is not cloned for the reason of "Multiple apply chains": a parameter applied at
  several places is accepted only for a closure without captured values and a callee
  of at most `multiApplyMaxSize` (16) nodes. About 40 of the 107 sites are calls of
  `mapChildren` (13 `apply` sites in its final IR), the others are small
  higher-order functions at two or three sites each. The reason for the other
  sites was not checked one by one.
- Rows 3 and 5: `chainArgs` follows only an `apply` that supplies exactly the missing
  arguments.
- Row 4 is the "stored" use of "Multiple specialized parameters and stored uses",
  not an `apply`.

None of these was tried: lifting the size limit, or recognising an under-applied
`apply`. No saving was estimated either; the first adds a body per closure
function.

### Closures carried by a loop

Of 4,904 loops, 125 build a closure in their body (305 sites), and 10 pass a
closure they built to the next iteration through `continue loop`:
`treeToList'` of `SortedMap`/`StringMap`/`UserNameMap`, `applyLams` of the three
Scheme backends, `bindAll`, `treeMap` and others. A closure cell is not reused as a
constructor cell is (`reuse-analysis.md`), so each iteration allocates it; how often
these loops run was not measured.

## Where the applies come from (2026-11-13)

A throwaway pass over the final IR of `rc2-norepl` classified the operand of every `apply` by where
the closure was bound: a parameter of the function, a field read from a constructor, the result of a
call, a `partial` built there, a constant closure, a loop parameter, the result of another `apply`.
For a call result, it also asked whether the callee returns a known closure (a `partial` or a
constant closure) on every path, as the greatest fixed point over the functions that pass a result on
(211 functions do). The run-time weight comes from the callers of `idris2rc2_applyClosure`,
`idris2rc2_applyClosureN` and `idris2rc2_tailcallApplyClosure` in a callgrind profile of `libs/prelude`
built by the same compiler, shared over the apply sites of each caller (exact for a function with one
site; an approximation otherwise). The pass was not kept.

Applies in the final IR, by origin of the closure (3,646 sites: 483 in a tail position, 3,163 not):

| origin of the closure | tail | not tail |
|---|---|---|
| a parameter of the function | 222 | 686 |
| a field read from a constructor | 67 | 455 |
| result of a call to a function that returns a known closure on every path | 64 | 1,035 |
| result of a call to any other function | 33 | 470 |
| a `partial` built there | 27 | 28 |
| a constant closure | 10 | 24 |
| a loop parameter | 4 | 24 |
| result of another `apply` | 7 | 30 |
| other | 49 | 411 |

Applies executed (`libs/prelude` build): 2.3 M in a tail position and about 22 M not, so a tail `apply` is
a tenth of them, not the bulk.

| origin of the closure | tail (2.26 M attributed) | not tail (17.4 M attributed) |
|---|---|---|
| a parameter | 73.6% | 55.7% |
| a field read from a constructor | 8.1% | 25.7% |
| result of a call to a known-closure returner | 16.0% | 9.5% |
| result of a call to any other function | 0.5% | 0.4% |
| result of another `apply` | 0.4% | 3.8% |
| other | 1.4% | 4.9% |
| a `partial` built there, a constant closure, a loop parameter | 0.2% | 0.2% |

What this says:
- **A closure that arrives as a parameter** is the largest source (about 11.4 M of the 20 M attributed
  applies, 47%). Those are what `SpecClosure` is for; what is left are the parameters whose callers pass
  a different closure each time, a closure built at run time, or one that fails the gates above.
- **A closure read from a constructor field** is the next (4.7 M, 19%): a method of an interface
  dictionary, or a function stored in a record. `constant-constructor-specialization.md` resolves a
  dictionary that is a known constant; these are the ones that are not.
- **A closure returned by a call** is 2.0 M applies (8%), and the whole of it is on callees that return a
  known closure on every path (1,099 sites, 211 functions). Specializing from the return path (replace
  `apply (call f a) x` by a direct call of the `partial`'s target, and the closure that `f` builds goes
  with it) is not done by any pass: `ArityRaise` does it for the world argument only. Its ceiling is about
  1% of the instructions (a closure allocation, an `apply` and a dispatch for each of the 2.0 M).
