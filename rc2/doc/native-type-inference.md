# Native type inference (`Compiler.RC2.Types`)

Implementation notes for rc2's native (unboxed) representation
machinery, written to let a future session regain full context without
re-deriving the design or re-discovering the bugs already found and
fixed here. Corresponds to the original Stage 2-3 implementation plus
several follow-on refactors and fixes (see `git log`, commits from
`2026-08-12` for "reduce unnecessary variable/statement generation",
"ROp's operand-drop", "elide dup/drop for always-tagged PrimTypes", and
`2026-08-13`'s comparison/branch fusion). See also
`doc/reuse-analysis.md` for the companion IR-level pass this document's
machinery interacts with (both consult the same `natives` set).

## The problem

Idris2's own compiled IR (`Lifted`) represents every value uniformly as
a boxed `IDRIS2RC2_Value*` -- an arithmetic chain like `x * x + 1`
would otherwise allocate a fresh heap cell and refcount-manage it for
every intermediate result, exactly like RefC does. rc2's native type
inference lets *function-local* numeric intermediates skip that
entirely: they live as raw C scalars (`int64_t`, `double`, ...) on the
stack, with no heap allocation and no refcount traffic, for as long as
they stay within one function body.

**Deliberate scope boundary** (see `TODO.md`'s "Scope" section): this
applies only to `RLet`-bound intermediates coming directly from a
numeric `PrimFn` or literal. Function *arguments* and *return values*
stay boxed unconditionally -- the calling convention itself is
unchanged (no dual native/boxed ABI; that's the single biggest
remaining lever, tracked separately in `TODO.md`'s "Performance"
section). `Integer` (GMP) and `String` are never native-eligible at
all, regardless of context.

## Where the decision is made and stored

Unlike the reuse pass (a separate tree-rewriting pass run after
Phase 1+2), native-vs-boxed is decided **inline**, during `RC.idr`
Phase 1 (`normalize`/`bindCompound`), by calling `Types.repOf` on the
value being bound and storing the result directly on the `RLet` node's
own `Rep` field (`RBoxed | RNative PrimType`, `RCExp.idr`). There is no
separate whole-tree analysis pass and no side table for this decision
itself -- `Emit.idr`'s `RepMap` is populated incrementally as each
`RLet` is *emitted*, purely so later *uses* (which only carry a bare
`RCLocal` id, not the deciding node) can look the already-made decision
back up; it is not where the decision is made.

### `Types.idr`'s decision functions

- `nativeEligible : PrimType -> Bool` -- the eligible set: `Int`,
  `Int8`/`16`/`32`/`64`, `Bits8`/`16`/`32`/`64`, `Double`, `Char`.
  Notably *not* `Integer`/`String`.
- `opResultRep : PrimFn arity -> Maybe PrimType` -- the Rep a `PrimFn`'s
  result would have if native-eligible. Every arithmetic/bitwise op and
  every `Double*` math function is covered. A comparison (`LT`/`GT`/
  `EQ`/`LTE`/`GTE`) is a `Bits8` 0 or 1 when its operand type is
  native-eligible or `Integer`/`String` (see "A comparison's result as
  a value" below); its operands keep their own type (`opArgTyFor`).
  `Cast i o` is the one case needing both types: the result is native
  only if *both* `i` and `o` are native-eligible (`nativeEligible i &&
  ifNative o`) -- casting *from* a non-native-eligible source (GMP
  `Integer`, `String`) must stay on the boxed `idris2rc2_cast_*` path
  even when the *destination* type would itself be native-eligible,
  because there is no native representation of the source value to
  read in the first place.
- `opArgTyFor : PrimType -> PrimFn arity -> PrimType` -- the operand
  type for a specific op, given its own (already-decided) result type
  `ty`. Every op shares `ty` between its result and all its operands
  *except* `Cast`, whose single argument's type is the op's own source
  type `i`, not the result type `o`. Shared by `RC.idr` (deciding which
  Boxed operands are `alwaysUnboxed`) and `Emit.idr` (rendering/
  unboxing each operand) so this correspondence has one definition, not
  two kept in sync by hand.
- `litRep : Constant -> Maybe PrimType` -- which numeric-literal
  `Constant` kinds are native-eligible. Shared by `RC.idr`'s `bindOne`
  (deciding whether an operand needs an `RCConst` at all -- see below)
  and `Emit.idr`'s `repOfLocal`.
- `repOf : RCExp -> Maybe PrimType` -- the actual entry point `RC.idr`
  calls at every `RLet`/`bindCompound` site. Only `ROp`/`RPrimVal` ever
  propose `Native`; a bare variable passthrough (or anything else)
  stays `Boxed`. Peels through a chain of *synthetic* `RLet`s (Phase
  1's own ANF-normalisation introduces one whenever an operand isn't
  already a plain variable, e.g. the literal `2` in `d * 2`) to find
  the real `ROp`/`RPrimVal` underneath -- **this peeling was itself the
  fix for a real bug** (see "Bugs found" below): without it, an
  operation wrapped in a synthetic let for one of its own operands
  would fail to be recognised as native-eligible at all.
- `alwaysUnboxed : PrimType -> Bool` -- a *different* concept from
  `nativeEligible`, easy to confuse with it. The rc2 runtime
  represents `Int8`/`16`/`32`, `Bits8`/`16`/`32`, and `Char` as tagged
  pointers *unconditionally* (payload packed into the pointer word
  itself, see `support/rc2/datatypes.h`), never a real heap
  allocation -- unlike `Int`/`Int64`/`Bits64` (which allocate outside a
  small-int cache) or `Double` (which always allocates). This is a
  runtime-representation fact about *Boxed* values (still
  `IDRIS2RC2_Value*` at the C level, e.g. an ordinary function
  argument), not about whether a *local* got the Native treatment
  above -- `idris2rc2_dup`/`drop`/`free` on such a value are
  unconditional no-ops regardless, so generating the calls at all is
  pure waste. Consulted by `RC.idr`'s `alwaysUnboxedBoxedLocalsR` (see
  "The `natives` set" below).
- `cmpOpTy : CmpOp -> PrimType` (`RCExp.idr`) -- added alongside
  comparison/branch fusion (see below); the shared operand type of
  `LT`/`GT`/`EQ`/`LTE`/`GTE`, whose `opResultRep` is their result's
  type (`Bits8`), not their operands'. `CmpOp` pairs the op with an erased `IsCmp` proof, so `RCmpCase`
  can only ever hold one of those five.

### `RCLocal.RCConst` -- literals skip `RLet` entirely

A native-eligible literal operand (`litRep` covers it) never gets an
`RLet`+`RPrimVal` pair at all: `RC.idr`'s `bindOne` produces an
`RCConst c` directly on the spot (`RCExp.idr`'s `RCLocal` type), with
no id allocated and no synthetic binding. `Emit.idr` renders it as an
inline literal expression wherever it's read (`repOfLocal`/
`inlineExprFor`), with no C declaration and no `RepMap`/`InlineMap`
bookkeeping needed. Anywhere ownership is reasoned about (`Owned` sets,
the `natives` set, `RDup`/`RDrop`/`RFree` targets) must treat `RCConst`
like a native local: excluded, never touched (`RC.idr`'s
`splitBorrows`'s very first clause).

## The `natives` set -- how ownership analysis (Phase 2) stays consistent

Phase 2 (`annotate`) needs to know, for *every* use of *every* local,
whether it participates in reference counting at all. Two entirely
different reasons put a local in the `natives : SortedSet RCLocal` set
`annotateDef` builds once per definition (`definitionNatives`):

1. **`nativeLocalsR`** -- genuinely `RNative`-Rep `RLet`-bound locals
   (Phase 1's own decision, walked back out of the tree). No refcount
   at all; not even boxed.
2. **`alwaysUnboxedBoxedLocalsR`** -- Boxed locals (typically function
   arguments) whose *type* is `Types.alwaysUnboxed` at a native op's
   own operand position. These *do* have a refcount at the C level,
   it's just that every operation on them was always going to be a
   no-op, so it's excluded for a different reason than (1).

Every consumer of `natives` (`splitBorrows`, `boxedOperands`, the `RV`
case, `RLet`'s `owned'`/`dropDeadLet`, `annotateConAlt`) treats both
identically: never dup/drop/free, regardless of how or how many times
the local is used. This dual sourcing (and the requirement that every
consumer treat both the same way) is what let the always-unboxed
elision land without any new decision logic; item 6 of "Bugs found and
fixed" below covers two wrapper-generation paths that later missed it.

## What's stored on the IR vs. re-derived at emission

A deliberate, repeated architectural pattern in this codebase: **Phase
2 decides, Emit.idr only lowers.** Two fields exist specifically to
carry a Phase-2 decision through to emission without Emit.idr
re-deriving it:

- `RLet.Rep` -- Phase 1's own native-vs-boxed decision (not Phase 2,
  see above) but the same "decide once, store on the node" principle.
- `ROp.postDrop : List LocalId` -- *every* Boxed operand an op needs
  dropped once it's done reading it, one entry per *occurrence* (so
  `x + x` lists `x` twice). Phase 1 always constructs this as `[]`;
  Phase 2's `annotate` fills it in via `boxedOperands natives (toList
  args)` -- a straight "not native, not RCConst" filter, independent of
  the `owned`/borrow bookkeeping (`splitBorrows`) that governs whether
  an operand needed a *dup* before this op read it: an op's read always
  needs exactly one drop per Boxed occurrence, whether that occurrence
  was moved-in (owned) or dup'd-for-borrow, since the dup (if any)
  exists precisely to give the read its own reference to consume.

This field used to *not* exist: `Emit.idr` independently re-derived
"which of my operands are Boxed" at emission time via a
`keepBoxedLocals` helper, called separately by `emitRC`'s and
`emitNativeValue`'s `ROp` cases -- the one place `RCExp.idr`'s own
"Emit is purely mechanical" claim was actually false, since two
independent call sites could in principle disagree. Moved to a single
Phase-2-computed field specifically to remove that risk (and to give
the later always-unboxed elision work, below, a single point of truth
to update instead of two).

## Emission (`Emit.idr`)

- `nativeCType : PrimType -> String` -- the raw C type (`int64_t`,
  `uint8_t`, `double`, ...).
- `nativeMk : PrimType -> String -> String` / `nativeUnbox : PrimType
  -> String -> String` -- box a native C expression into a fresh
  `IDRIS2RC2_Value*` / unbox a Boxed one down to a raw C expression
  (`idris2rc2_mkInt64(...)` / `idris2rc2_to_i64(...)`, etc.) -- the
  crossing points where a value moves between the two worlds (function
  boundaries, constructor fields, case scrutinees).
- `rcVarToNativeC`/`rcVarToBoxedC` -- read an `RCLocal` as a native or
  Boxed C expression respectively, Rep-aware (an already-Native local
  reads as-is; a Boxed one gets `nativeUnbox`'d on the spot; an
  `RCConst`/`InlineMap`'d local inlines its literal/expression text
  with no `var_N` ever declared for it). Never dup/drop on their own --
  any refcount adjustment a *use* needed was already made explicit as a
  wrapping `RDup`/`RDrop`/`RFree` node earlier in the tree (`ROp`'s
  `postDrop` is the one exception, carrying its own annotation).
- `cOp` (boxed-result ops, calls the boxed runtime function, e.g.
  `idris2rc2_add_Int64(x, y)` returning a fresh `IDRIS2RC2_Value*`) vs.
  `nativeOpExpr` (native-result ops, a raw C expression, e.g. `(x + y)`
  with no allocation at all) -- two renderers for the same `PrimFn`
  space, selected by whether `Types.opResultRep` said this op's result
  is native here.
- `emitNativeValue` -- the native-typed counterpart to `emitRC`,
  walking a chain of `RLet`/`RDup`/`RDrop`/`RFree` wrapping an
  `ROp`/`RPrimVal` to produce a raw C expression string (plus any
  pending Boxed-operand drops the *caller* must emit after actually
  using that expression -- see "the postDrop-ordering bug" below for
  why the caller, not this function, must be the one to emit them).
- `InlineMap` / `tryInlineNativeOp` -- a further optimisation on top of
  the basic Native/Boxed split: a native op used **exactly once** gets
  its expression spliced directly into that one use site instead of ever
  being declared as a `var_N` at all. Exactly-one-use is what keeps it
  free of recomputation. A Boxed operand the op reads does not stop it:
  its drop travels with the expression and is emitted only after the
  deferred read (next section). A bare literal operand is the single
  most common member of this category and is handled as a degenerate
  case of the same table.

### `InlineMap`: splicing a sole-use native local into its use site

`Emit/Util.idr`'s `InlineMap` holds, per local id, the already-rendered C
expression of a native local that is never declared as a C variable;
`rcVarToNativeC`/`rcVarToBoxedC` (its only readers) substitute the text.
Two cases fill it:

1. A bare literal. Phase 1 binds every non-trivial operand, literals
   included, to a fresh `let` purely for ANF shape; there is no sharing or
   evaluation-order reason to declare a variable.
2. A native op that Phase 2 (`annotate`) marked `RInlineNative`, used
   exactly once (inlining a multi-use value would duplicate its
   computation). Phase 2 decides this because use counts are unknown during
   Phase 1. A Boxed operand the op still reads (`ROp.postDrop`) travels
   with the expression as a pending drop list; the reader hands it back to
   its own caller, which discharges it once the deferred read happens.

   `inlineableRep` (in `annotate`'s `RLet` case, after `valueRC`'s `postDrop`
   and `bodyRC` are known) only ever *narrows* an existing `RNative ty` to
   `RInlineNative ty`: when `valueRC` is a bare `ROp` and the variable occurs
   exactly once in `bodyRC`. A literal-valued, multi-use or `RBoxed` let passes
   through unchanged; it never invents a native classification `Types.repOf`
   did not already decide. A non-empty `postDrop` is no obstacle: the canonical
   read-before-drop rule (`Compiler.RC2.Emit`'s `emitRC`) holds whether the
   op's C statement was emitted eagerly or deferred to its single use.

## Bool-producing comparison results are `alwaysUnboxed`-equivalent

A comparison that is neither fused into an `RCmpCase` nor bound as a
native `Bits8` (see "A comparison's result as a value" below) still
produces a `Boxed` `Bool`: `idris2rc2_{lt,gt,eq,lte,gte}_<T>` in
`support/rc2/idris2rc2_numeric.h` all end in `idris2rc2_mkBool(..)`, an
`Int8`-tagged immediate (`mkBool = mkInt8`). `dup`/`drop`/`free` on it are
no-ops, yet every `case` over the result used to start with a `drop`.

`alwaysUnboxedBoxedLocalsR` therefore also puts into `natives` the local of
a `Boxed` `RLet` whose value is, directly, a `ROp` with `lazy = Nothing`
and one of `LT`/`LTE`/`EQ`/`GTE`/`GT` at any `PrimType`
(`Types.boolResultOp`). The evidence is **producer-side only**: the `let`
value. It is deliberately not inferred from a consumer (a `0 ->`/`1 ->`
`case`), and a Bool bound any other way (a call result, a `case` value, an
alias, a parameter) stays tracked. Every `natives` consumer treats the
local as in the section above: no `dup`, no `drop`, no `postDrop` entry.
Parameters (DualABI's `wrapperPostDrop`/`alwaysUnboxedDropVar`, loop
parameters) are untouched; this covers `let`-bound locals only. There is no
`--directive` switch for it.

`rcexpr-lint`'s leak check has the same rule (`Leak.idr`,
`boundToComparison`), since it does not share `natives`.

## A `Char` out of a string, a cast to a small type (2026-11-14)

The same producer-side rule covers an op that runs on the boxed path but whose result is an
immediate all the same: `StrHead`, `StrIndex` (a `Char`) and a `Cast` to an `alwaysUnboxed`
type from a type that is not native-eligible (`Integer` to `Bits8`, say). `opResultRep` says
`Nothing` for these, since the computation is not native, so their `Boxed` local was tracked:
`Levenshtein.compute` passed the `Char` of `strIndex` to `isAlpha`'s worker with a `postDrop`
and compared it after, and `rcexpr-lint` read that as a use after free. `Types.immediateResultOp`
names the ops; `alwaysUnboxedBoxedLocalsR`'s `immProducer` puts the local into `natives`.

The call site needs the same knowledge: DualABI's `postDropFor` drops a `Boxed` argument that
the worker reads natively, and for a parameter of an `alwaysUnboxed` type that drop could only
ever be a no-op (the value is a tagged pointer), so it is left out whatever the argument's own
origin. The lint mirrors the producer rule (`Leak.idr`, `boundToImmediateOp`).
`Test177CharOpExempt`.


`Test13NativeArgChain`'s `check.sh` asserts that no comparison-bound local is
dup'd or dropped. On idris2-lsp's final IR (`--directive dumprcexpr`):

| | before | after |
|---|---|---|
| `drop` lines | 81,879 | 81,185 (-694) |
| `dup` lines | 81,217 | 81,217 |
| IR lines | 689,992 | 689,298 |
| `case` arms starting with a `drop` of a `0`/`1` scrutinee | 4,008 | 3,380 (-628) |

The remaining 3,380 are Bools that come from calls, aliases or branches;
covering them needs the type of the producer, not just its op.

### Stage 2: Bool-returning functions

Calls were the largest source of the remaining arm-start drops (call
results, 1,319 of the 4,008 originally). A function whose tails are `B8`
literals, native `Bits8` values or calls to such functions now has a
`ret= Native Bits8` worker (`boolReturnPlan`, `rc2/doc/dual-abi.md`'s "Bool
return"; `--directive noboolret` turns it off), so its callers bind the
result as a native `Bits8` and the `case` on it needs no `drop`. On
idris2-lsp the arm-start drops of `0`/`1` scrutinees went from 3,381 to
2,633 and the native `Bits8` workers from 362 to 594. Evidence is still
only from the producer: an `Int` `0` literal is not a `Bool`. A comparison
primitive is a producer, a `Bits8` op (`opResultRep`).

### Typed-constant case scrutinees

A `case` whose alts are all constants of an `alwaysUnboxed` type (`B8`,
`Char`, `Int8`, ...; `Types.litRep`) has a scrutinee that holds a tagged
immediate, by Idris2's typing (a local has one type): a `Bool`, an
all-nullary enum or a `Bits8`. `dup`/`drop`/`free` on it are no-ops, so
`Types.typedConstScrutinees` collects each such genuine `RCLoc` and
`RC.definitionNatives` unions it into `natives`, exactly as for an
operand of an `alwaysUnboxed` op (`alwaysUnboxedBoxedLocalsR`). Switch:
`--directive noboolcase`.

This is **not Bool-ness**. The evidence decides unboxing only, and it
is typed: the constant kind (`B8 0`), never a bare `0`/`1` (an `Int`
or `Nat` match has `I`/`BI` alts and does not qualify). A `Bits8` or an
enum scrutinee may hold 2..255, and a `1 -> A; _ -> B` case keeps its
exact semantics (nothing here, in `Emit` or in any pass, rewrites it into
a truthiness test or an "other of 0/1" branch); `boolBranches` (the only
0/1-shaped two-way rewrite) fires only on a fused comparison result. None
of `boolProducer`, `boolReturnPlan` or the `B8 0`/`B8 1` literal checks
reads this set.

Because a call that reads such a local natively used to add it to the
`postDrop` of its `RAppNameRep`, `applyCallSiteRewrite` removes these
locals from every `postDrop` of the def (`stripImmediatePostDrop`), or
`annotate` would have no dup to pair with that drop.

The dump prints an alt constant of an always-unboxed type as `u: <c> ->`
(`Pretty.immediateMark`), so `rcexpr-lint`, which cannot see constant
types, re-derives the same set (`Leak.typedImmediateAlts`; fixture
`tools/rcexpr-lint/tests/typedcase.rcexpr`). A `u:` local is therefore
exempt from the leak check even in a `--directive noboolcase` dump, so the
check is weaker there. `DualABI` recomputes the set on its own input, which can
differ from `annotate`'s if a later pass adds or removes such a `case`; that is
harmless at run time (immediates) and idris2-lsp's IR is lint-clean.

Measured on idris2-lsp (same compiler, `--directive noboolcase` against the
default):

| | `noboolcase` | default |
|---|---|---|
| `drop` lines | 80,467 | 78,871 (-1,596) |
| `dup` lines | 79,112 | 79,113 |
| IR lines | 680,384 | 678,789 |
| `case` arms starting with a `drop` of a always-unboxed-constant scrutinee | 1,463 | 526 |

By origin the 1,453 (the `B8`-only count from the kind-tagged dump used for the
measurement; the 1,463 above also counts `Char` and the other always-unboxed alt
kinds) were: constructor fields 508, `case`-value `let`s 253,
`dup` aliases 231, call results 204, other 181, parameters 6, loop
parameters 1 (a parameter scrutinised by `B8` alts is already a native
`Bits8` through `paramEligibility`, which is why a whole-program producer
fixpoint over parameters would add under 1%). The constructor fields (about
500 of them) are handled by the next section. The origins listed add up to
1,384, not 1,453, so about 70 are not itemised.

### Always-unboxed constructor fields (`--directive noboolfield`)

A constructor field that a typed-constant `case` scrutinises is an immediate
too, but two passes after `annotate` still gave it refcount operations
without looking at `natives`:

* `Reuse.resolveReuse` `dup`s every destructured field that the alt does not
  `drop` before the scrutinee is dropped, and lists every field in the
  `reuseOffer`'s `dupOnShared`/`dropOnUnique`.
* `ConAltNative.shadowOneField` re-derives a promoted field's ownership from
  scratch (`reannotateFieldOwnership`, a trailing `drop`).

Both now take the set `typedConstScrutinees` finds in the definition (`RC2.immOf`)
and leave those fields out: no pre-drop `dup`, no `dupOnShared`/`dropOnUnique`
entry, no re-derived `drop`. `--directive noboolfield` turns this off (it is also
off under `noboolcase`, whose evidence it uses). Only the refcount bookkeeping
changes. Why that is safe:

* The evidence is the same typed constant as above, never a bare `0`/`1`; the
  `case` and its default branch are not touched (a `Bits8` field may hold 2..255).
* `Emit.emitConAltBody` copies each field out of the cell into a C local at alt
  entry, before any `drop` of the parent runs, so the immediate stays valid after
  the parent is freed. An immediate needs no reference of its own.
* On a unique parent whose cell is reused, the field slot is overwritten and the
  old immediate needs no `drop`; on a shared parent the cell's own drop releases
  nothing for it.
* A field stored on into another constructor or passed Boxed to a call is still
  passed as the same tagged word; `natives`-listed locals are never counted.

`rcexpr-lint` needed a matching change, which is also the explanation for the
anomalies a first, broader attempt (stripping every refcount operation on these
locals after `ConAltNative`) reported: its use-after-free check treats a case
field as *borrowing* its scrutinee, so a field read after `drop [parent]` without
a `dup` is flagged, which is correct for a heap field and wrong for an immediate.
`Lint.idr` now seeds every `u:`-case local with an effectively unlimited count
(`seedImmediates`) and does not rebind it as a borrowed field, so such a read is
fine and a leftover `dup`/`drop` (the `noboolfield` form) cannot underflow.
`typedcase.rcexpr` has the field-after-parent-drop shape; the same file with the
`u:` marks removed is still flagged. One run of the narrow version also reported a
`con`-argument over-consume that was not a lint issue: a single `reuseOffer`'s
`dupOnShared` printed a wrong local id (`v271316` for `v261316`) in two
consecutive idris2-lsp compiles and in none of the six identical runs since
(unexplained; see TODO.md).

idris2-lsp, same compiler, `--directive noboolfield` against the default:

| | `noboolfield` | default |
|---|---|---|
| `dup` lines | 79,113 | 78,483 (-630) |
| `drop` lines | 78,871 | 71,191 (-7,680) |
| IR lines | 678,789 | 670,479 |
| arm-start drops of an always-unboxed-constant scrutinee | 526 | 120 |

(Of the 120 left, 13 are fields and 14 parameters; the rest are `let`-bound
Boxed call results and similar.) `Test13NativeArgChain`
covers fields of 2 and 255 through `1 -> ..; _ -> ..`, a field read after its
parent is dropped, and `tcBump`, which rebuilds a constructor (reuse) with such
a field on a shared and on a unique value; `check.sh` asserts fewer arm-start
drops and fewer `dupOnShared` entries than under the switch.

## Comparisons are a separate, narrower mechanism (`RCmpCase`)

Comparisons (`LT`/`GT`/`EQ`/`LTE`/`GTE`) are conspicuously **absent**
from `opResultRep` -- they never get a native `RLet.Rep` the way
arithmetic does. Instead, when a comparison is the sole, immediate
scrutinee of a two-way match on Idris2's own Bool encoding
(`False=0`/`True=1`), `RC.idr`'s `normalize` fuses the whole shape
directly into a dedicated `RCmpCase` IR node (`tryFuseCompare`,
`boolBranches`, `constantBoolValue`) -- the comparison becomes a raw C
boolean expression embedded straight into an `if`, with no boxed
value ever materialising at all, native or otherwise. This is a
distinct optimisation layered on top of (and reusing `nativeEligible`
from) this module, not an extension of the `RLet.Rep` mechanism -- see
`doc/`'s commit history / `BENCHMARKS.md`'s "比較/分岐融合" section for
the full design and its own bug (a double-free in `annotate`'s
`RCmpCase` case, unrelated to anything in this document).

### Comparisons over Boxed operands (`Integer`, `String`)

`Integer` and `String` are not `nativeEligible`, but `tryFuseCompareOp`
also fuses them (`Types.boxedCmpEligible`): the same `RCmpCase`, whose
operands are plain Boxed locals. The differences from the native case:

- **Condition.** `Emit.emitCmpCaseInto` reads the operands with
  `boxOpArg` (as an `ROp` does) and `Emit.Util.boxedCmpExpr` renders
  `idris2rc2_<op>_<ty>_raw(a, b)`, a `static inline int` helper in
  `idris2rc2_numeric.h` (`idris2rc2_integerCmp` for `Integer`, so the
  immediate fast path stays inline and the GMP path stays a call;
  `idris2rc2_strcmp3`/length-and-`memcmp` for `String`, so a NUL byte
  does not end a comparison). The `mkBool` forms `idris2rc2_<op>_<ty>`
  are now wrappers over the `_raw` ones.
- **Ownership.** Unchanged from the native case: `annotate`'s
  `RCmpCase` case gives each Boxed operand one `postDrop` entry (after a
  `dup` if the operand is still used), and `emitCmpCaseInto` drops them
  right after evaluating the condition, before either branch. No Bool
  local, hence no `dup`/`drop` and no `to_i64` of the result.
- **No shadowing.** The operand type is not native, so `Loop`'s
  `nativeArgTypes`/`nativeArgTypesFor` ignore such an `RCmpCase`:
  a loop parameter read only by `Integer` comparisons stays Boxed.

The shape condition is still the one above (the comparison itself is the
scrutinee of the two-way match); a `case` on a variable that was
`let`-bound to the comparison earlier is not fused.

### A comparison's result as a value

A comparison that is not a `case` scrutinee is still a `Bits8` 0 or 1:
`opResultRep` gives `Bits8` for one over a native-eligible type or
`Integer`/`String` (`Types.cmpResult`). So a `let` bound to it is a native
`Bits8` local, and a function whose tail is one returns a `Bits8`
(`boolReturnPlan`, `doc/dual-abi.md`). Upstream's natHack produces these
shapes: it makes `==` on `Nat` a bare `Integer` comparison, with no `case`
around it.

`Emit.nativeCmpValue` renders the value as `emitCmpCaseInto` renders the
condition: `nativeCmpExpr` over native operands, `boxedCmpExpr`
(`idris2rc2_<op>_<ty>_raw`) over Boxed `Integer`/`String` ones, whose
`postDrop` runs after the statement that reads them. The operands keep
their own type: `opArgTyFor` gives a comparison's operand type, and
`nativeOpArgTy` is `Nothing` for an `Integer`/`String` one, so
`NativeUse`, `DualABI.bareTailNativeReads` and Emit never read those
natively. Upstream types the comparison `Int`; a native `Bits8` 0 or 1 read
where an `Int` is expected has the same value, boxed or not
(`doc/immediate-ints.md`). `Test205NativeCmpResult`.

### Merging nested comparisons (`Compiler.RC2.Opts.CmpMerge`)

`compare x y /= GT` is `x <= y`, but once the callee-first inliner
(`doc/inlining.md`) has expanded `compare`, the result is two nested
comparisons with the same branch twice:

```
cmp <T  [x, y] then A  else  cmp ==T [x, y] then A' else B     -- A' equals A
==>
cmp <=T [x, y] then A  else  B
```

`Compiler.RC2.Opts.CmpMerge` rewrites this, on the `RCExp` before the dup/drop
annotation (after the early-inline refold, so it sees the splices as
well; the `postDrop` fields are still `[]`). `--directive nocmpmerge`
turns it off.

- **Pairs.** `{<, ==}` becomes `<=` and `{>, ==}` becomes `>=`, with the
  strict comparison outside or inside, and the operands in either order
  (`a > b` is read as `b < a`; `==` is symmetric). Both comparisons must
  have the same operand type, one that fuses at all (`nativeEligible` or
  `Types.boxedCmpEligible`: Int and the other fixed widths, Char, Double,
  Integer, String). The merged node keeps the strict comparison's
  operands.
- **Equal branches.** The two `then` branches must be equal up to source
  locations and up to the names of locals bound inside them (`RLet`
  variables and constructor-alt fields are matched in order). A
  constructor the equality does not handle compares unequal, which only
  costs a merge. `Db` constants are compared by their printed form, so
  `0.0` and `-0.0` stay apart although `==` calls them equal.
- **A comparison with equal branches** (`compare x y /= LT` leaves
  `cmp ==T [x, y] then T else T`) is dropped for its branch.
- **NaN.** Every merge keeps all results for a Double NaN: `<`, `==` and
  `<=` are all false for it, so both forms take the else branch.
  Negation or branch swapping is deliberately not done, because it would
  not hold: `cmp < then A else B` is not `cmp >= then B else A` for NaN.

Where it fires. On `idris2-lsp` almost nowhere (see TODO.md): the
`Ord Int`/`Integer` `compare` stays a call (its rewritten body is over
`delegatingThreshold`), and elsewhere `<=` is the primitive already. It
needs the `compare` expansion to be inlined, which happens for a
single-caller `compare` (early inline) of String, Char and Double, or
for a hand-written `if x < y then A else if x == y then A else B`.
Measured: 200 million iterations of a hand-written merged shape on Int
and on Double take 9.86s instead of 10.48s (about 6%); a String insertion
sort through `compare x y /= GT` takes 0.134s instead of 0.139s, one
`strcmp` fewer per comparison.

### Merging the alternatives of a case (`Compiler.RC2.Opts.CmpMerge`)

The same pass folds the alternatives of an `RConCase`/`RConstCase` whose bodies are equal, by the same
equality (`eqExp`). Inlining and the merges above leave such cases (`0 -> 10; 1 -> 10; _ -> 10`); a
`case` of the case tree is exhaustive or has an explicit `crash` default, so this changes no result.

- **An alternative that can move.** It reads none of the fields it binds (a constant alternative binds
  none). Its body then means the same in the default's place.
- **A default and an alternative with its body.** The alternative goes: the default does it. Several
  may go, and a `case` left with no alternative is its default (`mkConCase`).
- **No default.** The body that the most movable alternatives have, if two or more do, becomes the
  default and those alternatives go (the first of equally common bodies). A case without a default is
  one the frontend knows to be exhaustive (the `Unmatched` of a partial one is a `crash` default). `Emit`
  leaves out the test of the last alternative of such a case and takes it as the `else`, so a value
  outside the alternatives would reach that one; there is no such value, and what the default takes is
  what the removed alternatives took.
- **Constant alternatives with the same body become one**, whatever the default is: `0 -> a; 1 -> b; 2 -> a; _ -> c`
  is `0 | 2 -> a; 1 -> b; _ -> c`. The alternative holds a non-empty list of constants (`MkRConstAlt`), the dump prints
  `0 | 2 ->` (each constant with its own `u:` mark), and `Emit` tests them with `||`. A constant alternative binds
  nothing, so the merge is safe before the RC annotation, and every pass reads the list as it read the one
  constant (`ConstFold` takes the alternative a known constant is in; inside an alternative of one constant it
  still learns the scrutinee is that constant, inside an or-alternative it does not).
- **Not done.** Bodies that differ only in what `eqExp` does not handle compare unequal (it costs a
  fold, nothing else). Constructor alternatives that read their fields are left alone, and so is a group of
  equal constructor bodies when the default is another body: an alternative for several constructors would
  need the fields of each to be read from the same places (an experiment with a marker node for it,
  after the RC annotation, saved 0.83% of the C and 0.07% of the machine code; see TODO.md).

Measured (2026-12-06, rc2-norepl, against master): the C goes from 80,233,932 to 79,985,426 bytes (-0.31%), the IR from
577,542 to 575,094 lines (-0.42%), the `dup`/`drop` calls in the C from 152,633 to 152,033, and the `case`s from 44,661
to 44,555. The C and IR of the 31 benchmarks are identical. The stage takes 0.21 s instead of 0.05 s. 336 constant
alternatives and 81 constructor alternatives still share a body with another alternative while the default is a
third one.

Constant alternatives with the same body made one (2026-12-06, rc2-norepl, against master with the fold above): the C goes
from 80,041,239 to 79,947,988 bytes (-0.12%), the IR from 575,484 to 574,542 lines, the `dup`/`drop` calls in the C from
152,162 to 152,020. 86 or-alternatives hold 366 constants (36 of two constants, 19 of seven, 5 of eleven, and so on). The 31
benchmarks are identical; the stage takes the same time.

`tests/unit` builds these cases by hand (`mergeCmp`), as no program of the suite shows every shape.

## Refreshing a rep after folding

`Types.repOf` gives a `let` its rep when Phase 1 builds it, from the shape of
the value then. A value that only becomes an `ROp` later keeps `Boxed`. The
case is `mod`/`div` on `Int` (and the other fixed-width types): `Prelude.Num.mod`
is `case y == 0 of 0 => %Int x y; _ => crash`, which `repOf` calls `Nothing`;
inlining with a constant `y` and `ConstFold` leave `op %Int [x, #3]` in a
`let v : Boxed`. That `op` was emitted through the boxed `idris2rc2_mod_Int64`:
two `mkInt64`, the call, `to_i64`, a `drop`; 16 ns where the native
`idris2rc2_emod_i64` is under 1 ns (a loop of 100M `n mod 3` went from 1.7 s to
0.1 s).

`ConstFold.refreshReps` runs over each definition's folded body (in
`foldConstDef` and `foldConstDefWith`, so after the refolds of `PushCon` and
`SpecClosure` too) and gives a `Boxed` `let` whose value is now an
`ROp`/`RPrimVal` with a native result the rep `repOf` gives it. Phase 2
computes `natives` and `inlineableRep` after this, so it sees the same lets it
would have had from the start. A divisor that is not a constant keeps the
`case`, so `mod x y` is unchanged. `Test151IntModDivNative`.

## Types that depend on a value

Every decision above takes a native type from the reads of a local, all over the body: one
native read at `T` and none at another type makes the local a `T`. That is sound when a local has
one type. A local whose declared type is computed from another value does not
(issue #343):

```idris
Value : VT -> Type
Value AFlag = Bool
Value ACount = Nat
Value AText = String

text : (k : Key) -> Value (vt k) -> String
text k = encode (vt k)        -- encode AFlag b = if b then ...; encode ACount n = show n; encode AText s = s
```

The value is a `Bool` in one branch of the case on `vt k`, a `Nat` in another and a `String` in
the third. Only the `Bool` branch reads it natively, so it was made a `uint8_t` parameter of
`text`'s worker, and the other branches got a byte: `idris2rc2_mkBits8(v)` returned where a string
was expected, a segfault. A fold over `Dom o` (`Bool` or `Maybe (List Nat)`) gave its accumulator a
`uint8_t` loop variable the same way, and the `Maybe` branch then read fields out of that byte.

### The check: no read of another type

`NativeUse.consistentNative p body ty` keeps a native `ty` only if no read of `p` anywhere in
`body` contradicts it:

- every primitive type `p` is read at agrees with `ty` (`primReadTypesFor`), and a pointer or an
  erased value is read at none. Boxed reads count too: an operand of an op (a cast's source type, a
  string op's positions, the op's own type otherwise, `Double` for the `Double` functions), of a
  fused comparison, or the scrutinee of a constant `case` (the type of its literals);
- no constructor `case` on `p` has an alternative that binds fields (`takenApartFor`). There `p`
  is a `Maybe`, a record or a list.

In code where each local has one type, no local is read at two types (`believe_me` aside), so
the check costs nothing there. Every place that settles a native type asks it:

- `nativeArgType` and `nativeArgTypeBatch` (the operand reads);
- `CalleeTable.callNativeParams`, so `ptrParams` and `ptrCalleeTable` (a pointer passed on to a
  pointer parameter), and `callArgOrOpNativeTy` (the loop variables `Loop` shadows);
- `DualABI.paramEligibility` for the loop slots it takes over, which can come from a loop spliced
  in after `Loop` ran, the parameters that only hold the world or an erased value, and
  `nativePromotionFor`.

`consistentNatives` checks a whole map of choices in one walk of the body. Tests:
`Test184DependentParam` (a worker), `Test185DependentFold` (a loop variable),
`Test186DependentPtr` (a pointer).

### What it does not catch

A branch that only passes the value on, returns it or stores it has no read to contradict
anything. `encode ACount n = tally n`, with a `tally` that is not inlined, leaves the `Nat` branch
with no read at all, and the `Bool` branch's read wins. Whether the branches of `text` disagree
depends on inlining: `show n` on `Nat` is a cast when inlined and a call when not, and in a larger
program the same `text` miscompiles. See KNOWN-BUGS.md.

### Why judging each path separately does not work

A local has one type on each path, so the natural fix is to require a native read on every
path that uses the local, and give up when a path uses it without one. It breaks every
accumulator:

```idris
go : Int -> Int -> Int
go acc n = if n == 0 then acc else go (acc + n) (n - 1)
```

The `n == 0` path returns `acc`, with no read; locally it is the same as `encode AText s = s`. What
tells them apart is whether the case that separates the paths decides the local's type: `vt k`
decides the type of `text`'s value, `n == 0` does not decide `acc`'s. Nothing in the case trees
says which case does; only the type does. Trusting a read when no case on an enumeration separates
it from the other paths fits the repros, but an interpreter's `step Nop acc = acc` loses its
accumulator.

Specializing per path does not help either:

- **A run-time key**: a copy of `text` per key moves the case to the caller, which holds a boxed
  value from `dflt k` anyway. Nothing is gained, and each copy still has to be told its type.
- **A constant key** (`text Enable False`): a copy for `Enable` has one path left, and there the
  value is a `Bool`. That is safe, but it was this call that made the worker the run-time calls
  then shared. A copy for a constant key is a way to keep the native parameter, not the fix.
- **Unswitching a loop** on an invariant case (the fold's `case o`) gives one loop per order, each
  with one type for its accumulator. It wins back a promotion the check takes away; it does not
  find the loops that need it.

### The remaining way: the declared type

The type checker knows that `text`'s second parameter is `Value (vt k)`, a type-level function
applied to a variable and stuck there; `lookupTyExact` gives it, as `validateExport` uses it. A
parameter of such a type can be kept boxed, whatever its reads say. What it takes:

- the parameter positions have to survive `DeadArgs`, which removes arguments;
- a copy rc2 makes (specialization, `FunDedup`, a lifted lambda) has no type and needs its
  original's;
- a loop variable has no declared type. The fold's accumulator is `foldl`'s `b`, a plain variable,
  and vetoing every type variable would also take `foldl (+) 0` on `Int` away.

So the declared type is not a guarantee by itself, and neither is looking for the values whose
type depends on another value: a type variable is the same thing (the fold's `b` was `Dom o`), a
polymorphic field's type is lost with the scrutinee's type arguments, and a lambda's binder has no
type at all. What can be built is positive evidence only: a declared type whose representation is
fixed (a newtype judged by its field), or producers that are all native values of one type, and
everything else unknown and kept boxed across boundaries. "The strict mode" below is the declared-type
half of that; TODO.md keeps the producer half.

## The strict mode (`--directive strictnative`)

The check above only vetoes when a contradiction is visible. The strict mode adds the positive
side: a value is held natively across a function boundary only where its declared type shows the
representation. Everything else is unknown and stays boxed. It is opt-in (`Compiler.RC2.Opts.StrictNative`).

**The table.** `StrictNative.declarations` reads each function's declared type (`lookupCtxtExact`, normalized
with the binders instantiated with `Erased`, so a type that depends on one is stuck) and classifies
each compiled argument and the result:

| declared type | may be held as |
|---|---|
| a primitive type | that type |
| a type with no constructors (`Ptr`, `AnyPtr`, `Struct`, an external type) | a pointer |
| an enumeration (nullary constructors only, upstream's `ENUM n`) | `Bits8`, `Bits16` or `Bits32`, as `enumTag` |
| `Nat` | `Integer` |
| a function type, `Lazy`, any other constructor type | boxed only |
| a newtype | what its field's type allows (upstream erases the constructor) |
| a stuck application, a type variable, no declared type | unknown |

An `IO a` result is the world as one more binder and `a` as the result; a newtype of a function (a
record of an `IO`) is that function, looked through to a fixed depth. A compiled argument is matched
to its binder by name: `{arg:N}` is binder `N`, `{ext:K}` the `K`th binder after the case tree's
arguments (`Compiler.Inline.mergeLambdas`), a copy `ArityRaiseCExp` made (`raisedName`) the original's
arguments and the declared type's last binder, which has to be the world (`DeadArgs` may have removed
any of the arguments before it). Any other name, or arguments that do not account for the binders, make
the whole function unknown. `--directive dumpstrict` writes the table to `<output>.strict`.

**Where it is asked.** The table goes into `NativeUse.consistentNative(s)` as one more condition, so
every place that asks that check asks it: `nativeArgType*`, `CalleeTable` (pointer parameters and the
loop variables `Loop` shadows), `DualABI.paramEligibility` and the null-only parameters, and
`LateInline`'s parameter of a spliced callee. `ConAltNative` asks it for a constructor's fields, with a
second table: each constructor's declared field types, from its declared type with the erased binders
left out (a constructor whose binders do not come to its field count shows nothing). `returnEligibility` and `boolReturnPlan` keep a native
result only where the declared result shows it, and a `MutualLoop` merged function's slots get the
type their members' parameters were shown to have. The strict mode never promotes what the default
does not: it is the default's answer and the table's, so a wrong match of an argument to its binder
can lose a promotion or fail to veto, but cannot add one.

Struct return stays on, because it judges the producers (every tail a constructor of one known tag and
shape, `sameShape`), not the reads. `DualABI.nativePromotionFor` is asked without the table: it keeps a
worker call's result native in the caller, and a worker returns a native result only where
`retShown` found the declared result to show it. `noboolfield` is off: it takes a field to be an immediate because
a constant `case` reads it so, which is the reading that does not hold for a field whose type depends
on a value.

**What it does not do.** A loop variable or local whose value is produced by a native operation is
native in the default and here, and a local that is not a parameter is not asked of the table. The
producer evidence the TODO plans (every producer a native value of one type, constructors judged by
kind, `believe_me` unknown) is not built; what a local gets is the default's reads plus the check.

**Measured** (the `verify.sh` programs, the benchmarks and lambda-rogue, `strictnative` against the
default):

| | default | `strictnative` |
|---|---|---|
| `verify.sh` | 424 passed | 423 passed; only `Test13NativeArgChain`'s `noboolfield` count check fails, as the field mechanism is off in both runs it compares |
| generated C of the 119 `verify.sh` programs that predate the mode, default build | byte-identical to the build without the mode | |
| native worker parameters, all `verify.sh` programs | 1071 of 2113 | 513 of 1110 |
| native worker results, the same | 582 of 1068 | 339 of 542 |
| native locals, the same | 3149 | 2504 |
| the 31 `tests/bench` programs | same output; 24.38 s in all | same output; 24.84 s in all (+1.9%); the two slower than 10% are `BenchClosureChain`, 3 ms to 4 ms, and `BenchConAltNativeBoxed`, 9 ms to 12 ms (its field shadows) |
| lambda-rogue, native worker parameters | 466 of 1204 | 222 of 645 |
| lambda-rogue, native worker results | 293 of 489 | 175 of 272 |
| lambda-rogue, native locals | 2112 | 1461 |
| lambda-rogue test suite, run time | 2.32 s | 2.42 s (+4%) |
| lambda-rogue, compile time | 62 s | 59 s |

The mode halves the native parameters and results, and costs little time on these programs: the
values it keeps boxed are mostly ones whose native form was a conversion at each call. Two things
to read the counts with: the number of workers falls as well (a function with nothing shown native
gets no worker), and the benchmarks are small loops over `Int`, whose declared types are fixed.
The lambda-rogue test suite prints the same output in both builds (one of its settings tests fails
in both, with this environment's data directory).

## The default: a use on every path

The strict mode refuses everything the declared types do not show. The default keeps the evidence of the
reads for those, but only the part of it that a type depending on a value cannot break.

**The rule that was wrong.** "A local has one type, so one read of it at a type says what it is
everywhere." Three analyses relied on it:

- `NativeUse.nativeArgTypes*` (a native read anywhere chooses a parameter's, a loop variable's or a field's
  type; `consistentNative` only vetoed a visible contradiction);
- `Types.typedConstScrutinees` (a constant `case` on immediates anywhere makes the local refcount-free
  everywhere: `RC.definitionNatives`, `Reuse`, `ConAltNative`, `DualABI.applyCallSiteRewrite`);
- `RC.alwaysUnboxedBoxedLocalsR` (an operand of a small-integer or `Char` op or comparison anywhere, the
  same).

A local of type `Value (vt k)` has one type per branch of the `case` on the key. The first rule unboxed a
`String` as a byte (#343); the other two left the `dup` and `drop` of the `String` out, so `(s, s)` was
freed twice. The strict mode did not cover those two (`Test188DependentEveryPath`'s `CaseCounted` and
`OperandCounted` segfaulted under `strictnative` as well).

**The rule now.** What a local may be held as is decided by, in order:

1. its declared type, where that shows the representation (the strict mode's table, built for the
   program or for the module being compiled): only what it shows;
2. otherwise (a stuck application, a type variable, a lifted lambda's argument, a copy rc2 made, a
   constructor field whose type shows nothing): a read at that type **on every path through the local's
   scope that returns** (`NativeUse.mustReadsFor`, `Types.onEveryPath`). A path that crashes constrains
   nothing. A path that ends in a loop's `continue` or a tail call does return, without a read: the
   next iteration may run with another key, so it is not left out like a crash. The scope of a parameter is the definition, of a `let`, a field or a loop slot its body;
3. producers, as before: a `let` bound to an op with an immediate result, a comparison, `NULL`; the world
   and erased parameters `NullParams` finds; a result every tail of which is a native value.

Why 2 is sound: a path of the body is taken for some value of the key. A read every returning path makes
is made for every value of the key, so at every call the value has the representation the read needs
(a well-typed program does not read a `String` with a `Bits8` op). A read on some paths says that only
for the keys that take them. No type is needed, so it holds for a lambda and for a copy.

What counts as a read: an operand of a primitive op that is not delayed, of a fused comparison, the
scrutinee of a constant `case`, and a native `let` or loop slot bound to the local (an unboxing an earlier
pass decided under this same check). Passing the local to a function, returning it or storing it does not.

**What it gives up** against the default before it: a local whose declared type shows nothing and that
some path only passes on or returns. In practice that is an accumulator or an invariant of a function
with no declared type (a specialised copy of `map`/`foldl`, a lifted lambda) and a pointer chosen from the
calls of some paths. A function with a declared type keeps everything (`go : Int -> Int -> Int`: the type
shows `acc`). Of the 31 `tests/bench` programs 29 compile to the same C as before; `BenchListChurn` loses
the invariant `n` of its specialised `map (+ n)` (the `Cons` branch reads it, the `Nil` branch does not)
and takes 11% longer, as under `strictnative`; `BenchListFuse` differs and runs no slower.

What would win that back without the old rule is producer evidence for a closed function's parameters
(every call site passes a literal, a native local, or a parameter shown or found native: the shape of
`NullParams.forwardStates`), added to the table before `Loop` asks it. Not built.

With `--inc rc2` each module builds its table after world arity raising, before lowering.
In `Test188DependentEveryPath/Provider.idr` the `Flag` branch scrutinises a bit, but the
`Text` branch returns a string. The worker can take the key as `Bits8`. Its second
argument must stay boxed. Rebuild existing objects to get the check.

`--directive loosenative` builds without the table and the every-path rule for parameters (the reference
counting rules are not switched): for measuring only. Under `strictnative` it does nothing.

## Bugs found and fixed (chronological, see `git log`/`BENCHMARKS.md` for commit-level detail)

1. **`Cast Integer Int` memory corruption.** `opResultRep (Cast i o)`
   originally checked only `o` (the destination type), not `i` (the
   source). Casting *from* GMP `Integer` (always boxed, arbitrary
   precision) to a native-eligible destination was incorrectly treated
   as native-eligible, reinterpreting a heap pointer as a raw
   `int64_t`. Fixed by requiring `nativeEligible i` too.
2. **Synthetic-let opacity.** `d * 2` binds the literal `2` in a
   synthetic `RLet` (Phase 1's ANF normalisation binds *every*
   non-trivial-looking operand uniformly) wrapping the real `ROp`; an
   earlier version of `repOf`/`emitNativeValue` didn't see through that
   wrapper and missed the native-eligibility of the whole expression.
   Fixed by having `repOf` (and the corresponding emission logic) peel
   through synthetic `RLet` chains to find the real `ROp`/`RPrimVal`.
3. **Boxed-operand leak in native-result ops.** `annotate`'s ownership
   analysis applies the same owned/borrowed bookkeeping to a
   native-result `ROp`'s operands as to any other value's, treating a
   last-use as "consumed." But `Emit.idr`'s `emitNativeValue` (unlike
   `emitRC`'s boxed-`ROp` case) had no matching cleanup at all -- every
   Boxed operand read only through a native unboxing extraction leaked
   one reference per call. Found via `Test112Numeric/NativeInts.idr`; this is
   what `ROp.postDrop` (above) now exists specifically to make
   impossible to get wrong again (a single Phase-2-computed field both
   `emitRC` and `emitNativeValue` lower identically, rather than two
   independently-hand-written cleanup sites).
4. **The postDrop-ordering regression** (found *while fixing* bug 3,
   before landing the real fix). The naive first attempt added the
   missing drop call at the same relative position as `emitRC`'s own
   boxed-`ROp` case -- but `emitNativeValue` returns an *inline
   expression string*, not a complete statement; the caller is what
   actually emits the statement embedding that expression. Dropping
   immediately upon return meant the drop executed (as a C statement)
   *before* the statement that actually reads the value via that
   expression -- a genuine use-after-free. Only visible for 64-bit
   types (`Int64`/`Bits64`, real heap allocations); 8/16/32-bit types
   use `alwaysUnboxed` tagged-pointer representations where dup/drop
   are no-ops, masking the bug entirely for those widths. Fixed by
   making the caller (whoever actually emits the statement that reads
   the expression) responsible for dropping `postDrop`'s locals, and
   only *after* emitting that statement -- never inside the
   expression-producing function itself. This is why
   `emitNativeValue`'s own doc comment is explicit about "not here, the
   caller" -- it's recording the exact shape of a bug already made
   once.
5. **`keepBoxedLocals`'s inverted filter** (predates the `postDrop`
   field's introduction, discovered alongside the RDup/RFree work).
   The filter's condition was backwards: "already registered in
   `RepMap` (i.e. let-bound)" excluded locals, when the intent was to
   exclude only genuinely `RNative`-Rep ones -- a let-bound *Boxed*
   local was incorrectly excluded from drop lists too, leaking it.
   Fixed by filtering on the `Rep` value itself (`RNative _` only),
   not on `RepMap` membership.
6. **`alwaysUnboxed`'s own elision, wired into `RC.idr`'s `annotate`
   pass since this document's original writing, missed two later,
   structurally separate wrapper-generation code paths entirely.**
   Not a defect in anything above -- `Types.alwaysUnboxed` itself and
   its consultation from `annotate` (`alwaysUnboxedBoxedLocalsR`, see
   "The `natives` set" above) were correct from the start. But two
   dual-ABI-related code paths added a couple of days later, each
   synthesising its own always-Boxed wrapper function, never consulted
   it: (1) `Compiler.RC2.Opts.DualABI`'s `synthesizeWorker` (Stage 3a, the
   always-Boxed wrapper a dual-ABI-eligible ordinary function gets
   rewritten into) -- its `wrapperPostDrop` unconditionally dropped
   every natively-promoted parameter regardless of `PrimType`; (2)
   `Compiler.RC2.Emit`'s `emitGenericForeignWrapper` (the always-Boxed
   C wrapper stub for an ordinary `%foreign` declaration) -- its
   `removeVarsArgList` dropped every FFI argument by variable name
   alone, with the argument's own `CFType` discarded before the drop
   decision was ever made. Neither was a correctness bug --
   `idris2rc2_drop` on an `alwaysUnboxed` value is a guaranteed
   runtime no-op by construction (see the `alwaysUnboxed` bullet
   above), so both merely emitted wasted C code, never wrong C code --
   but both defeated the entire point of `alwaysUnboxed` existing, on
   these two paths specifically. Fixed by filtering both against
   `Types.alwaysUnboxed` directly: `DualABI.idr`'s `wrapperPostDrop`
   now filters its own `eligible : List (Int, PrimType)` through
   `alwaysUnboxed`, keeping only the non-always-unboxed positions in
   the drop list; `Emit.idr` gained a shared `alwaysUnboxedDropVar :
   (String, String, CFType) -> Maybe String` helper (in the same
   `where`-block as `createFFIArgList`/`discardLastArgument`, used by
   `emitGenericForeignWrapper`'s own `removeVarsArgList`; it also served a dedicated
   wrapper for the replaced `fastPack`/`fastConcat`, since removed, whose arguments were
   always `CFUser` and never actually hit the `alwaysUnboxed` case in
   practice) that returns `Nothing` (skip the drop) when
   `cfTypeNative vt` is `Just ty` and `alwaysUnboxed ty` holds. A third
   related spot, `Emit.idr`'s own `emitFFIWorker` (Stage 3c's
   native-ABI FFI worker, not an always-Boxed wrapper), was checked
   and needs no fix: its Boxed positions are, by construction, exactly
   the ones where `cfTypeNative` already returned `Nothing` (not
   native-eligible at all), and `cfTypeNative` always returns `Just`
   for an `alwaysUnboxed` type, so such a type structurally can never
   appear in that worker's own Boxed-position drop list in the first
   place.

## Files

- `rc2/src/Compiler/RC2/Types.idr` -- all the pure decision functions
  described above.
- `rc2/src/Compiler/RC2/RC.idr` -- Phase 1 (`bindOne`/`bindCompound`
  calling `repOf`), Phase 2 (`nativeLocalsR`, `alwaysUnboxedBoxedLocalsR`,
  `definitionNatives`, `splitBorrows`, `boxedOperands`, `tryFuseCompare`
  for the comparison-fusion side channel).
- `rc2/src/Compiler/RC2/RCExp.idr` -- `Rep`, `RLet.rep`, `ROp.postDrop`,
  `RCLocal.RCConst`, `RCmpCase`.
- `rc2/src/Compiler/RC2/Emit.idr` -- `nativeCType`/`nativeMk`/
  `nativeUnbox`, `rcVarToNativeC`/`rcVarToBoxedC`, `cOp`/`nativeOpExpr`/
  `nativeCmpExpr`, `emitNativeValue`, `InlineMap`/`tryInlineNativeOp`,
  `RepMap`; also `alwaysUnboxedDropVar` (bug 6 above), consulted by
  `emitGenericForeignWrapper`'s own `removeVarsArgList`.
- `rc2/src/Compiler/RC2/Opts/DualABI.idr` -- not otherwise part of this
  document's own Phase 1/2 machinery, but `synthesizeWorker`'s
  `wrapperPostDrop` is a second, separate consumer of
  `Types.alwaysUnboxed` (bug 6 above), filtering its own dual-ABI
  wrapper's drop list the same way `annotate`'s
  `alwaysUnboxedBoxedLocalsR` does for ordinary functions.

## Verification methodology

1. Build + regression baseline: see `CLAUDE.md`'s "Build & test" section
   (`idris2 --build rc2.ipkg`, then `tests/refc-suite/run.sh`, expect 19/19).
2. `tests/Test112Numeric/NativeInts.idr` specifically exercises all 8 fixed-width
   integer types (signed/unsigned, all widths) through the same
   arithmetic chain, byte-diffed against real `idris2 --cg refc` output
   including boundary-value wraparound -- this is the test that found
   bug 3/4 above, re-run it first when touching anything in this area.
3. `tests/bench/BenchChain.idr`'s `poly` function is the canonical
   demonstration that the whole mechanism works end-to-end: compare its
   generated C's heap-allocation/dup/drop counts against RefC's (see
   `BENCHMARKS.md`'s "算術チェイン" section for the exact expected
   numbers -- 3 allocations / 3 dup / 4 drop for rc2 vs. RefC's 8/6/16,
   a regression here should show up as those numbers drifting back
   toward RefC's).
4. Grep generated `.c` for the specific PrimType's native C type
   (e.g. `int8_t`) appearing as a bare stack-declared variable, not
   wrapped in `IDRIS2RC2_Value*`/`idris2rc2_mk*`, to confirm the
   unboxing actually fired for a given test case.
5. Bug 6 above (the two dual-ABI wrapper paths that missed
   `alwaysUnboxed`) has its own separate regression coverage, since
   neither path is reachable through `RC.idr`'s own `annotate` pass
   that `Test112Numeric/NativeInts.idr` above was written to exercise: hand-check
   `tests/build/Test112Numeric_rc2.c`'s `Main_chainInt8`/`chainInt16`/
   `chainInt32` (and the Bits8/16/32 equivalents) to confirm their
   dual-ABI wrappers no longer call `idris2rc2_drop` on their arguments
   at all, while `Main_chainInt64` (native-eligible but *not*
   `alwaysUnboxed` -- a real heap allocation outside the small-int
   cache) still correctly drops both of its arguments, unchanged;
   likewise `tests/build/Test27FFIDualABI_rc2.c`'s `Main_prim__bumpChar`
   (the `CFChar`/`Char` `%foreign` wrapper) no longer drops its
   argument, while `Main_prim__mixed` (`Int`+`String`, neither
   `alwaysUnboxed`) and `Main_prim__noop` still correctly drop theirs.
   Full `verify.sh --regen-expected` (85/85) and `refc-suite/run.sh`
   (19/19) both pass, consistent with this being a pure codegen-waste
   fix with no behavior change.
