# CAF memoization: a new `RMemoize` IR node

In `Test86CafMemoization`, three calls of `bump` share one counter and
print 0, 1 and 2. Two calls of `seven` must allocate separate cells.
Writing 5 to the first leaves 7 in the second. The two calls of
`offset` must read the counter on either side of a write.

## The bug this fixes

Without memoization, a top-level 0-argument definition

```idris2
counter : IORef Int
counter = unsafePerformIO (newIORef 0)
```

compiles to an ordinary C function re-run on every reference -- three
independent `IORef`s instead of one shared one, confirmed identically
on `--cg rc2` and upstream `--cg refc` (Chez shares it correctly).
`Lazy`/`Inf` memoization (`rc2/doc/lazy-memoization.md`) builds on this
node for 0-ary top-level `Delay` definitions.

**Scope of this design**: fixes the plain-CAF case above (a bare
0-argument definition with a real, possibly-effectful body) --
`RMemoize` wraps a CAF's own body and guarantees it's evaluated at
most once. A 0-ary top-level `Delay` definition is handled separately,
before this node is ever inserted: `Compiler.RC2.Opts.LazyCaf` rewrites it
away to a plain `x = e` first, so this `RMemoize` node ends up
memoizing the real value `e` directly (`rc2/doc/lazy-memoization.md`'s
"`Delay`"). Left as a `Delay`, `RMemoize` would still be correct --
wrapping the CAF's own top-level slot shares one `RDelay`-built cell
across every reference, and that cell already caches its own value on
a second `force` -- but it would be two memoization layers doing one
job. `LazyCaf`'s own module comment calls this out directly: "a cell
would memoize the same value twice."

## The IR node

```idris2
RMemoize : FC -> Name -> Rep -> RCExp -> RCExp
```

`insertMemoize` wraps the body of an eligible 0-argument `MkRCFun` and
copies its `retRep`. Record the original zero-argument definitions before
`DeadArgs`, in both whole-program and per-module compilation. They keep
their sharing even when evaluation has effects. A delay thunk still uses
its own lazy cell.

A function can lose its last parameter when it only forwards a token
or when specialization replaces a closure argument with zero captures.
The resulting zero-argument function still represents a call. Share its
result only if `Trmc.effectFree` can establish that evaluation has no
effects, including in its callees. Check the bodies just before TRMC,
so filling holes in a pure list does not count as an effect. If a body
is unavailable, keep evaluating the function on each call.

Late inlining can move an inserted `RMemoize` into another definition.

The CAF's `Name` determines the spelling of the C variable. Each
`RMemoize` declares a block-local `static`, so two copies of the same
node would have separate storage even with identical names.

### Interaction with `Compiler.RC2.Opts.InlineCExp`

`Inline`'s own Criterion A (`buildEligible`) requires a callee's body
to be `isCallFree` (no function invocation of any kind) before it's
ever spliced into a caller. A CAF that could possibly need
`RMemoize`'s guard -- one with a real effect, or an expensive
computation worth sharing -- necessarily contains at least one call
(to `unsafePerformIO`, to whatever primitive underlies it, or to
whatever makes it expensive to begin with), so it can never satisfy
`isCallFree` in the first place. **No change to `Inline` is needed**:
the set of CAFs `Inline` would ever duplicate and the set of CAFs
`RMemoize` needs to guard are disjoint by construction, today. Worth
re-checking this document's own reasoning if `Inline`'s eligibility
criteria ever change.

## Where memoization runs

In `Compiler.RC2.RC2.toRCDefs`, `insertMemoize` uses the definitions
after arity raising (`reraised`) for the effect check and wraps bodies
after TRMC and closure context conversion (`ctxed`). Shared subtree
detection and Phase 2 ownership annotation see the inserted nodes.

- **Not before `ConstFold`.** `Compiler.RC2.Opts.ConstFold`'s own whole-
  program `CafTable` fixpoint (`doc/const-caf-fold.md`) already
  resolves a genuinely-constant CAF to a literal, across definition
  boundaries. Wrapping every 0-arg definition in `RMemoize` *before*
  this runs would force `ConstFold` to see through the wrapper (or
  skip folding anything memoized), for no benefit -- a CAF ConstFold
  can already prove constant needs no runtime guard at all.
- **After `ConstFold`.** Skip values already resolved by `cafValueOf`.
  Only the remaining candidates need the sharing check.
- **Before Phase 2 (`toRCDefPostFold`/`annotateDef`), not after.**
  `annotateDef`'s own `branchBody` call already treats a definition's
  whole body as one top-level ownership context. Inserted here,
  `RMemoize` just needs one pass-through case in `RC.idr`'s `annotate`:
  ```idris2
  annotate natives owned (RMemoize fc n rep body) =
      RMemoize fc n rep <$> annotate natives owned body
  ```
  Since `RMemoize` only ever wraps the *entire* CAF body, "how `body`'s
  own final value should be owned" is identical to "how a plain
  function's own return value is owned" -- already exactly what
  `branchBody`/`annotate` compute for the un-wrapped case. No new sink-
  specific ownership bookkeeping needed; the value `RMemoize` hands to
  its own runtime call is, by construction, the same uniquely-owned
  result the function would otherwise have returned directly.

### Insertion criterion

Only `MkRCFun []` definitions can receive a memo. Skip delay thunks
and bodies that `cafValueOf` already recognizes as constants. Share
the remaining definitions if they were zero-argument before `DeadArgs`
or if their evaluation passes the effect check. A definition that
upstream's CSE made and that may act needs the effect check as well (next
section).

### What CSE shares

Upstream's CSE (`Compiler.Opts.CSE`) gives a closed term that stands in two
places a name, a definition `csegen` without arguments. A back end that
evaluates such a definition once must be able to take the term for a
constant, and not every closed term is one:

```idris2
hello : String -> PrimIO ()
hello name w = case say name w of
  MkIORes _ w1 => case say "b" w1 of
    MkIORes _ w2 => say "c" w2
```

The world in an `MkIORes` is erased before CSE runs, so the tree from
`say "b"` on has no variable left. If another function ends the same way,
both call one `csegen`, and a memo would print `b` and `c` once for the
program. Two top-level cells with equal definitions
(`unsafePerformIO (newIORef 0)`) would become one cell for the same reason.
A build by modules needs no second function: the terms that
`Compiler.RC2.Opts.IncCse` shares include those of a single one.

`Opts.Acting.actingShares` finds the definitions of CSE that may act, and
`originalCafs` leaves them out. A closed term needs two things to act, and
both must be in the code that it reaches, called or passed on:

- something that acts: an `%extern` primitive or a foreign function that
  gives an `IORes`. Code that reaches neither is shared as before, such as
  the parsers and documents that a program builds from combinators. The
  effect check cannot clear those, as it gives up at the application of an
  unknown closure;
- a world: one erased in the term, one erased in another definition of CSE
  that it refers to, or `%MkWorld` in a function. Being erased is a hint and
  no more, as `()` and a type argument look the same.

A build by modules cannot look into an import, so an import may act, and of
the functions that make a world only `unsafePerformIO` is known, by name.
One behind another imported function goes unseen.

A definition left out is evaluated at every reference, which is what the
source says: each place had the term written out. That includes a pure part
that stands nowhere else. One that also stands elsewhere is a definition of
CSE of its own, and still shared. `rc2-norepl` has 1,032 definitions of CSE,
and its C does not change with or without this rule.

### Effects reached through ordinary calls

A call of `unsafePerformIO` can disappear into a specialized body.
A function can also use `%MkWorld` directly to allocate while passing its
caller's token on unchanged. Testing for one function name would miss
both cases.

## Threading through the rest of the pipeline

`RCExp.idr`'s own generic structural-recursion helpers each need one
pass-through case for `RMemoize` (this file's own stated design goal:
"a new `RCExp` constructor forces a single update rather than three"):

- `freeLocalsR (RMemoize _ _ _ body) = freeLocalsR body`
- `countUsesR l (RMemoize _ _ _ body) = countUsesR l body`
- `usedConstructorsR (RMemoize _ _ _ body) = usedConstructorsR body`
- `foldRCNamesR`'s own `go` -- pass through into `body` the same way.

*Since #424* the first two are no longer clauses of their own: `freeLocalsR`, `countUsesR` and the other
walks of locals are written on `nodeRefs` (where `RMemoize` names no local) and `children` (where it has the
pass-through case). `usedConstructorsR` and `foldRCNamesR` still have their own.

`Reuse`/`ConAltNative`/`MutualLoop`/`DeadCode` needed no
changes. Building after adding the constructor was taken as a complete
audit, since Idris2's coverage checker flags every non-total pattern
match -- but that only covers matches *without* a catch-all. `Sink`'s
`applySinkExp` and DualABI's `applyCallSiteRewriteBody`/
`inlineFFIWorkersExp` end in `_ = e`, so they built fine and silently
left every memoized body untouched: no native call-site rewrite, no
inline FFI splicing, no sinking inside a CAF. Found 2026-09-25, once
inlining started putting `main`'s whole IO body inside the
`__mainExpression` CAF (`constructor-escape-analysis.md`); all three
now pass through `RMemoize`, and `tests/Test89CafDualABI` checks it.

The next step (splicing single-caller callees before RC annotation)
put more code in CAF bodies, and found four more of the same:
`Compiler.RC2.Opts.Reuse`'s `resolveReuse`, which also inserts the field
`dup`s `annotate` leaves to it (a use-after-free in `refc-suite/clock`),
`Compiler.RC2.RC`'s `nativeLocalsR` and `alwaysUnboxedBoxedLocalsR`
(a native local treated as Boxed: a `drop` of an undeclared C
variable in `refc-suite/doubles`), and `ConAltNative`'s walk.

`DupMerge` treats the body of `RMemoize` as a fresh region. On a
cache hit the whole body is skipped, so its counts must stay inside
the memo. `collectDupCounts` stops at the boundary and `rewriteRegion`
starts `mergeDupsExp` inside it, including for loops inlined into
`__mainExpression`. `Test79DupMerge` checks three references to the
same string in a record built inside that memo.

Two files needed a one-line pass-through from the start:
`Compiler.RC2.Opts.Rewrite`'s own `renameRCExp` (its self-tail-call renaming
walk *is* exhaustive over `RCExp`, even though `RMemoize` can never
actually reach it in practice -- a 0-arg CAF has no loop-carried
parameters for `applyLoop` to ever run on) and
`Pretty.idr`'s `prettyExp` (`dumprcexpr`'s own renderer).

### Limitations

A memoized body's tail is not the function's tail: its value is
stored in the memo slot before it is returned, so a call there must
never be treated as a tail call (deferred through a closure or a
trampoline). Any pass that distinguishes tail position has to descend
into `RMemoize` with "not in tail" -- DualABI's
`applyCallSiteRewriteBody` does. And any post-annotation pass with a
catch-all clause needs an explicit `RMemoize` case, since the coverage
checker won't ask for one.

Helpers that only ever meet an `RMemoize` that `LateInline` has moved
into another body can safely skip it: the moved body is a CAF's, so it
is closed and never reads a local of the body it now sits in. Sink's
use and drop scans, DualABI's tail analyses, DupMerge's outer count
collection and ConAltNative's per-alt helpers rely on that. Any pass that
walks a whole definition, though, does meet one at the top of every
CAF and needs the case.

An `RMemoize` may move when its old definition goes away. A single
direct call is insufficient evidence for that. A root survives pruning
even after its last direct call disappears. The late run of `LateInline`
therefore leaves a call in place if its target is a root and its current
body contains an `RMemoize` anywhere. An earlier splice in the same round
may have moved a private CAF into that target.

The early run excludes CAFs altogether. It runs before `insertMemoize`,
so moving the unwrapped body would evaluate it on each call.

## Emit-side C codegen

New runtime file pair, `rc2/support/rc2/caf_memoize.h`/`.c` (included
from the generated-code umbrella header `idris2rc2_runtime.h`), fixing
two runtime-level bugs an earlier hand-written sketch this design
started from had:

1. **The "already computed" flag and the "next node in the global
   cleanup list" link are two separate fields**, not one shared `next`
   pointer serving both purposes. Sharing them would make the first-
   ever-memoized CAF's own flag field equal to `NULL` once it's linked
   onto an empty `head` list -- indistinguishable from "never
   computed", silently defeating the guarantee for exactly that one
   CAF.
2. **The "wait for another thread's first computation" spin reuses the
   same `atomic_flag`/`_Atomic bool` primitives `rc2/support/rc2/util.h`'s
   own `idris2rc2_spin_lock` already established as this codebase's
   spin idiom**, rather than a hand-rolled CAS loop. The global
   cleanup-list head (`idris2rc2_memo_boxed_cleanupHead`,
   `caf_memoize.c`) is genuinely `_Atomic`, pushed onto with a real
   Treiber-stack CAS retry loop.

Actual API (`caf_memoize.h`):

```c
typedef struct idris2rc2_memo_boxed {
  atomic_flag claimed;
  _Atomic bool done;
  IDRIS2RC2_Value *value;
  struct idris2rc2_memo_boxed *cleanup_next; // written once, before publish -- see caf_memoize.c
} idris2rc2_memo_boxed;

bool idris2rc2_memo_boxed_claim(idris2rc2_memo_boxed *memo);      // true: you must compute + store
void idris2rc2_memo_boxed_store(idris2rc2_memo_boxed *memo, IDRIS2RC2_Value *value);
IDRIS2RC2_Value *idris2rc2_memo_boxed_wait(idris2rc2_memo_boxed *memo, const char *name); // spins, then dups
void idris2rc2_memo_boxed_dropAll(void);                          // idris2rc2_rtFinish only
```

`Emit.idr`'s `emitMemoizeInto` lowers `RMemoize` into:

```c
static idris2rc2_memo_boxed idris2rc2_memo_<cName n> = IDRIS2RC2_MEMO_BOXED_INIT;
IDRIS2RC2_Value *result;
if (idris2rc2_memo_boxed_claim(&idris2rc2_memo_<cName n>)) {
    <body's own statements, forced into a fresh SinkVar bodyVar>
    idris2rc2_memo_boxed_store(&idris2rc2_memo_<cName n>, bodyVar);
    result = bodyVar;
} else {
    result = idris2rc2_memo_boxed_wait(&idris2rc2_memo_<cName n>, "<Idris name>");
}
<result finalized into whatever this RMemoize's own real sink/tailPosition wants>
```

`body` is always emitted into a forced `SinkVar` (never straight into
`RMemoize`'s own `sink`), since its value has to be read back here
(for the `idris2rc2_memo_boxed_store` call) before going anywhere at
all -- a `SinkReturn` sink would make that impossible.

**Native (unboxed) `RMemoize` is not implemented, confirmed
unreachable rather than half-built.** `rep` is always a direct copy of
the enclosing `MkRCFun`'s own `retRep`, and `Compiler.RC2.RC`'s
`normalizeDef` (Phase 1) hardcodes `retRep = RBoxed` for every ordinary
definition -- confirmed directly, not assumed. The only place a native
`retRep` is ever introduced is `Compiler.RC2.Opts.DualABI`'s worker
synthesis, which builds a *separate* definition alongside the original
wrapper, strictly after `insertMemoize` already ran
(`ConstFold -> insertMemoize -> Phase 2 -> ... -> DualABI`). A second,
independent reason not to attempt it anyway: `Sink`'s own `SinkVar`
(`Emit/Util.idr`) always declares `IDRIS2RC2_Value *` -- there's no
existing "force a native value into an intermediate variable" sink
shape at all, so a real native `RMemoize` would need that built first.
`emitMemoizeInto`'s `RNative`/`RInlineNative` cases throw an
`InternalError` rather than emit something unverifiable.

Static variable name: derived from `RMemoize`'s own `Name` field via
the existing `cName` mangling -- no separate counter/allocation scheme.

## Runtime lifecycle

`idris2rc2_rtFinish` (`runtime.c`, `doc/runtime-lifecycle.md`) calls
`idris2rc2_memo_boxed_dropAll` -- a new call there, not a new lifecycle
hook. It leaves them alone while another thread still runs Idris code: that
thread may be reading a CAF (`doc/runtime-lifecycle.md`, "When a thread is
still running").

## A CAF that depends on itself

The thread that claims a memo records itself in it (`owner`, the address
of a thread-local). A wait that finds its own thread there is a CAF whose
evaluation needs its own value -- `x = x + 1`, or a top-level `Delay`
that forces itself once `LazyCaf` has made it a CAF
(`lazy-memoization.md`) -- and would otherwise wait for itself forever.
It stops with "idris2rc2: the top-level value <name> depends on itself" on stderr, naming the value
and exit status 1 (`idris2rc2_memo_cycle`). A wait on a memo another
thread is evaluating still waits. `rc2/tests/Test126LazySelfForce`
covers it.

## Incremental compilation

A module root can have callers outside the module. For example, a
counter initialized with `unsafePerformIO (newIORef 0)` can have one
local caller that updates it and an external caller that reads it.
Both must reach the same cell. A whole-program library has the same
requirement for `%export` roots called by the host. `Test86CafMemoization`
checks the module dump and runs a C host against a static library.

## Known remaining edge case (low priority)

A CAF whose own computation reaches back into itself before finishing
on the same thread (direct or mutual recursion through other CAFs) is
caught by `idris2rc2_memo_cycle` (see "A CAF that depends on itself"). One
whose cycle runs through another thread would still deadlock (the
spin-wait never sees "done"), because the check only compares the
waiter with the thread that claimed the memo. Not a new failure mode
this introduces -- a genuinely circular, non-lazy top-level value
reference was already undefined/diverging before this design existed
-- not pursued further here.

## Verification

Run `bash verify.sh --only 86 --valgrind-all` in `rc2/tests`.
The saved output checks all three behaviors in one program.

| Expression | Expected output | What it checks |
| --- | --- | --- |
| Three calls of `bump` | 0 1 2 | The top-level counter stays shared. |
| Read both cells after writing to the first | 5 7 | Removing the forwarded token keeps separate allocations. |
| Two calls of `offset` separated by a write | 13 28 | The specialized read observes the new counter value. |

RefC prints 0 0 0 for the counter. The test uses a saved reference.

`Test239CseActions` covers the definitions of CSE: equal actions in several
functions, two cells with equal definitions, terms without an effect that
are still shared (`check.sh` counts the memos), and the same with
`--inc rc2`.
