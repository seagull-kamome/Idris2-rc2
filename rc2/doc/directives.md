# rc2's directive system (`--directive VALUE` / `%cg rc2 <directive>`)

A reference for every directive rc2 recognises: what each one does, why
it exists, and how to actually pass one. Companion to
`doc/reading-the-ir.md` (which documents `dumprcexpr`'s own *output*
format in depth -- this document is about the directive mechanism
itself and every directive built on top of it).

## 1. The mechanism

Idris2 has a generic, backend-agnostic `%cg <codegen> <directive>`
source pragma (parsed, aggregated across transitive imports, persisted
in TTC) alongside a repeatable CLI `--directive VALUE` flag -- both
entirely generic upstream machinery (`Core.Context.addDirective`/
`cgdirectives`, `Idris.Session`'s CLI parsing); no idris2-src changes
were needed to support any directive documented here, including the
rc2-only ones. `Compiler.RC2.RC2.compileExpr` reads the union of both
sources once, up front, via `getDirectives (Other "rc2")` (rc2's own
registered codegen name), into a single `directiveList : List String`
that every directive below is checked against.

```idris2
%cg rc2 noloop
%cg rc2 dumprcexpr
%cg rc2 extraRuntime=path/to/helpers.c
```

```sh
idris2-rc2 --cg rc2 --directive noloop --directive dumprcexpr Program.idr -o program
```

Real upstream RefC never reads `--directive`/`%cg` for anything at all
(nothing in `idris2-src/src/Compiler/RefC/RefC.idr` calls
`getDirectives`/`getSession`) -- every directive in this document is
either rc2-only in behavior, or (`extraRuntime`) rc2 simply consuming a
generic mechanism RefC happens not to.

## 2. Pipeline-stage disabling (`no<stagename>`)

For A/B regression isolation ("does this observed difference/leak trace
back to one specific pass") without editing `Compiler.RC2.RC2.toRCDefs`
and rebuilding `idris2-rc2` by hand. Each stage is purely
additive/optional: skipping it should still produce *correct* (if less
optimised, and possibly no longer byte-for-byte matching real
`idris2 --cg refc`'s own output shape) C -- none of them is required by
anything downstream of it for correctness, only for the optimisation it
itself provides. Coarse by design: a whole-stage on/off switch, not
fine-grained per-function/per-node control.

| Directive | Disables |
|---|---|
| `nopowers` | `Compiler.RC2.Opts.Powers` builds successive elements in one walk for definitions like `upTo (S k) = 0 :: map S (upTo k)`. Runs before inlining for whole programs and individual modules. See [powers.md](powers.md). |
| `noinline` | `Compiler.RC2.Opts.InlineCExp`'s whole-program inlining, before lambda lifting, both criteria: small call-free callees at every call site, and loop-free callees at their only call site, and the case-of-case collapse after it (`doc/inlining.md`). |
| `noinlinecalls` | Criterion A' of `Compiler.RC2.Opts.InlineCExp` alone: a small body *with* saturated calls to named functions (at most 6 nodes, no lambda, delay, force or foreign call, outside any call cycle) is spliced at every call site (`doc/inlining.md`, "Criterion A'"). |
| `noconstfields` | `Compiler.RC2.Opts.ConstFields`: keeps the closures in fields of constant constructors that no `case` alt binds, and the functions they name (`doc/dead-fields.md`, "Constant constructors"). |
| `nosharesubtrees` | `Compiler.RC2.Opts.ShareSubtrees`: keeps the subtrees of a function that are equal up to the numbering of their locals where they are, instead of one new function each copy calls (`doc/shared-subtrees.md`). |
| `nojoinpoints` | `Compiler.RC2.Opts.JoinPoints`: keeps the tail subtrees of a function that are equal up to the numbering of their locals where they are, instead of one join point each copy jumps to (`doc/join-points.md`). |
| `noconstfold` | `Compiler.RC2.Opts.ConstFold`'s whole-program fixpoint fold -- arithmetic/comparison/constructor/closure/CAF folding *and*, on the named case trees, the fold of `prim__codegen`, and of `prim__os` unless `target-os=dynamic` (section 9), and `Compiler.RC2.Opts.NamedFold`'s fold in the inlining (`doc/named-fold.md`). |
| `noknowncon` | Only `Compiler.RC2.Opts.ConstFold`'s known-constructor fold -- resolving a `case` on a non-escaping constructor built in the same function, which drops the construction (`doc/constructor-escape-analysis.md`, "Rewrite A") -- and its closure analogue, turning each saturating `apply` of a non-escaping partial application into a direct call. The rest of `ConstFold` still runs; implied by `noconstfold`. The refolds `Compiler.RC2.Opts.PushCon` (the definitions it changed) and `Compiler.RC2.Opts.SpecClosure` (its clones) run keep the fold: they rely on it to finish. |
| `nopushcon` | `Compiler.RC2.Opts.PushCon`, which pushes a `case` into the tails of the value it scrutinises so each constructor-building tail meets only its own alt and is folded away (`doc/constructor-escape-analysis.md`, "Rewrite B"). Implied by `noconstfold`, since the push relies on ConstFold to finish. |
| `nospecclosure` | `Compiler.RC2.Opts.SpecClosure`'s speculative, profitability-gated closure-argument specialization -- cloning a function per distinct closure target observed at its call sites and resolving `apply` to a direct `call` (`doc/speculative-closure-specialization.md`). |
| `nospecconstcon` | `Compiler.RC2.Opts.SpecClosure`'s constant-constructor argument specialization -- cloning a callee per distinct constant dictionary observed at its call sites, which folds the destructuring `case` away and resolves each method `apply` to a direct `call` (`doc/constant-constructor-specialization.md`). Separate from `nospecclosure` despite sharing a module: they specialize on different argument shapes. |
| `noconaltnative` | `Compiler.RC2.Opts.ConAltNative`'s native-shadow field caching (`doc/con-alt-native.md`). |
| `nomutualloop` | `Compiler.RC2.Opts.MutualLoop`'s mutual-tail-recursion merge. |
| `noloop` | `Compiler.RC2.Opts.Loop`'s self-tail-call -> `goto` conversion, plus native-shadow/loop-invariant promotion (`doc/loop-conversion.md`). |
| `noearlyinline` | The early run of `Compiler.RC2.Opts.LateInline`'s single-caller splicing, right after SpecConstCon and before RC annotation, followed by a ConstFold/PushCon refold of the result (`doc/constructor-escape-analysis.md`, "The shapes `LateInline` creates"). It never splices a CAF. Implied by `nolateinline` and `noconstfold`. |
| `notinyinline` | Only the tiny-callee criterion of the early inline (`doc/inlining.md`, "Criterion C: tiny callees"): callees of at most 2 `RCExp` nodes are no longer spliced at every call site, nor those of at most 8 where an argument is a closure the caller built. The early inline still repeats its rounds while one changes something (single-caller splices, pushes and folds still do), up to `maxEarlyInlineRounds`. Implied by `noearlyinline`, `nolateinline` and `noconstfold`. |
| `nopushapply` | `Compiler.RC2.Opts.PushApply`, which moves an `apply` into the tails of the branching value it applies when a tail builds a closure or forces a lazy value, so each is applied at once instead of being built (`doc/inlining.md`, "Pushing an apply into the tails"). Part of the early inline, so implied by `noearlyinline`, `nolateinline` and `noconstfold`. |
| `nolateinline` | `Compiler.RC2.Opts.LateInline`'s whole-program single-caller inlining, run after Loop/MutualLoop conversion (`doc/inlining.md`'s "Criterion B, revisited"). |
| `nosink` | `Compiler.RC2.Opts.Sink`'s branch-local sinking (`doc/branch-sinking.md`). |
| `nocmpmerge` | `Compiler.RC2.Opts.CmpMerge`: two nested comparisons of the same operands (`<`/`==`, `>`/`==`) whose `then` branches are equal become one `<=`/`>=` node, and a comparison with equal branches is dropped (`doc/native-type-inference.md`, "Merging nested comparisons"), and `case` alternatives that do the same are folded into the default (same document, "Merging the alternatives of a case"), and constant `case` alternatives with the same body become one (`1 \| 2 -> body`). |
| `nodualabi` | Both `Compiler.RC2.Opts.DualABI`'s worker/wrapper synthesis *and* its call-site rewriting together -- the rewrite needs the worker table the synthesis step builds, so splitting them wouldn't be meaningful (`doc/dual-abi.md`). |
| `noboolret` | `Compiler.RC2.Opts.DualABI`'s Bool return (`boolReturnPlan`, `applyBoolReturnTails`): a function whose tails are `B8` literals, native `Bits8` values or calls to such functions returns a native `Bits8` (`doc/dual-abi.md`'s "Bool return"). |
| `noboolcase` | The typed-constant case scrutinee rule (`Types.typedConstScrutinees`): a local scrutinised by an `RConstCase` whose alts are all `B8`/`Char`/`Int8`... constants is not given `dup`/`drop` (`doc/native-type-inference.md`'s "Typed-constant case scrutinees"), and DualABI's call-site rewrite then no longer strips such a local from a `postDrop`. |
| `noboolfield` | The field half of the typed-constant rule: `Reuse.resolveReuse` and `ConAltNative.shadowOneField` stop leaving refcount operations (a pre-drop `dup`, `dupOnShared`/`dropOnUnique` entries, a re-derived `drop`) on a constructor field that a typed-constant `case` scrutinises (`doc/native-type-inference.md`'s "Always-unboxed constructor fields"). Also off under `noboolcase`. |
| `noapplyfold` | `Compiler.RC2.Opts.ArityRaise.applyFoldApplied`, right after `LateInline`: a closure built and applied at once (and otherwise only dropped) becomes a call (`doc/world-arity-raising.md`'s "Post-RC fold"). |
| `nodeadargs` | `Compiler.RC2.Opts.DeadArgs`: removes a parameter whose only use is being passed on to another dead parameter, and its argument at every call (`doc/dead-args.md`). Always off in incremental compilation. |
| `noarityraise` | `Compiler.RC2.Opts.ArityRaise`: a function returning a closure waiting for one more argument (the world) gets a version taking it, and a call whose closure is applied at once calls that version (`doc/world-arity-raising.md`). |
| `notrmc` | `Compiler.RC2.Opts.Trmc`: a function whose recursive call sits under a constructor (`x :: f xs`) gets an accumulating twin that fills the previous cell's hole and loops (`doc/trmc.md`). |
| `noctx` | `Compiler.RC2.Opts.ClosureCtx`: a parameter extended with `c . (y ::)` on every self call and applied once becomes a chain of cells with an open hole (`doc/closure-accumulator.md`). |
| `nodropnullparams` | The last step of `Compiler.RC2.Opts.DualABI`: keeps a worker's `NULL`-typed parameters (the world, an erased value) in its signature and in the calls to it, passing `NULL` there (`doc/null-params.md`, "Out of the worker's signature"). Implied by `nodualabi`. |
| `nocafeval` | `Compiler.RC2.Opts.StaticEval` on the CAFs: a CAF whose value needs nothing from run time is no longer evaluated at compile time (`doc/static-eval.md`). Implied by `noconstfold`; `staticeval` runs it whatever these say (the table under `staticeval` below lists each combination). |
| `nonullparams` | `Compiler.RC2.Opts.NullParams`: a parameter every caller passes the world or an erased value in, or that reaches a `%foreign` world slot, gets no worker-side `dup`/`drop` and is passed as an opaque `NULL` pointer (`doc/null-params.md`). Implied by `nodualabi`. |
| `nostructreturn` | `Compiler.RC2.Opts.DualABI`'s struct return (`applyStructReturn`): a function whose every tail is a constructor of at most eight fields, and which some caller gains from, gets a worker returning an `IDRIS2RC2_Ret1`..`IDRIS2RC2_Ret8` struct; a call that switches on the result at once reaches that worker (`doc/struct-return.md`). Implied by `nodualabi`. |
| `nomutualstruct` | `Compiler.RC2.Opts.DualABI`'s struct return for `MutualLoop`-merged functions: without it they are excluded from `structReturnPlan`, as before (`doc/struct-return.md`'s "Eligibility"). Implied by `nostructreturn` and `nodualabi`. |
| `notrmcwrap` | `Compiler.RC2.Opts.TrmcWrap`: a function that takes its own result out of a `Right`, `Just` or pair, puts it in a cell and wraps it again stays a recursion (`doc/trmc.md`, "Through a wrapper"). Implied by `notrmc`. |
| `nofoldrloop` | `Compiler.RC2.Opts.FoldrLoop`: a `foldr` over a list whose step returns a function (`for_`, `traverse_` and `sequence_` in `IO`) builds the action of the whole list, one stack frame per element, before the first one runs, instead of becoming a loop (`doc/foldr-loop.md`). |
| `nodeadcode` | `Compiler.RC2.Opts.DeadCode`'s pruning of definitions left with zero remaining callers (`doc/dead-code-elim.md`). |
| `nopushdown` | `Compiler.RC2.Opts.PushDown`: a run of `dup`/`drop` nodes right in front of a `case` moves into the arms, where a `dup` meets the arm's own `drop` of the same local (`doc/pushdown.md`). |
| `nodupmerge` | `Compiler.RC2.Opts.DupMerge`'s batching of several individual `RDup` nodes into one higher-`extra` `RDup`, *and* its `cancelDupDrop` peephole (an `RDup` whose local an `RDrop` in the same refcount-only run, or the `postDrop` of the read-only node right after the dups, releases again; an alias `let x = w; drop [x]` becomes `drop [w]`). |
| `noleaftail` | `Compiler.RC2.Opts.LeafTail`'s direct tail calls: every tail call to a known function goes back through a closure for the trampoline. See `leaf-tail-calls.md`. |
| `noborrowparams` | `Compiler.RC2.Opts.BorrowParams`: every worker owns its Boxed arguments again, and drops them. See `borrow-params.md`. |
| `nofwdalias` | `Compiler.RC2.Opts.FwdAlias`: a function that only calls another with its own parameters, in order, stays, and so does every closure that names it. See `fwd-alias.md`. |
| `noconstalias` | `Compiler.RC2.Opts.DeadVars`'s removal of `let x = <constant>` and of the `dup`/`drop` of `x` (the constant is read in its place). See `dead-vars.md`, "Constant aliases". |
| `noreusenested` | `Compiler.RC2.Opts.Reuse`'s search for a same-name constructor inside the *value* of a `let` (a `case`/`let` tree) when the body claims nothing; with it the reuse pass behaves as before (`doc/reuse-analysis.md`, "Nested let values"). |
| `nodropspec` | `Compiler.RC2.Opts.Reuse`'s offer on a scrutinee whose fields all move out of an alternative that builds no constructor of the same name; with it such a scrutinee is taken apart with a `dup` of each field and a `drop` of the cell, as before (`doc/reuse-analysis.md`, "Unpacking a unique scrutinee"). |
| `noreuserecheck` | `Compiler.RC2.Opts.Reuse.recheckReuse`, the pass after `DualABI` that gives a dead offer (released up front because an inner offer once claimed its constructor) a claim again when `DualABI`'s struct return removed the inner claim; with it the reuse result stays as `Reuse` left it (`doc/reuse-analysis.md`, "Re-checking dead offers after DualABI"). |

Directives that look like they belong on this list but don't:

- **`noreuse` is retired, not merely undocumented.** It used to disable
  `Compiler.RC2.Opts.Reuse`, but disabling it reliably corrupted the heap in
  most smoke tests, for a root cause never diagnosed. `applyReuse` now always runs unconditionally;
  passing `--directive noreuse` today is a harmless no-op, same as any
  other unrecognized directive string.
  The likely root cause surfaced on 2026-09-25: `Reuse`'s `resolveReuse`
  also inserts the field `dup`s `annotate` leaves to it (its
  `dupOnSurvive`), so without `Reuse` a field read after its scrutinee
  is dropped has no reference of its own -- the use-after-free a missing
  `RMemoize` case in the same function caused in `refc-suite/clock`
  (`doc/caf-memoization.md`).
- **`listdivert` is an opt-in stage.** It turns *on* `Compiler.RC2.Opts.ListDivert`:
  upstream's two-pass tail-recursive `++`/`map`/`filter`/`mapMaybe` are replaced by
  naive definitions that TRMC makes one loop (`doc/list-divert.md`). Off by default
  because a program of short lists gains nothing and its code grows (the compiler's
  own executable by 5.5%), while list-heavy programs gain about a quarter of their
  time. Whole-program compiles only. `verify.sh --directive listdivert` exercises it.
- **`listfuse` is an opt-in stage** that also turns `listdivert` on. It makes one loop of a
  chain of `map`/`filter`/`mapMaybe` calls, and of such a call followed by `++`, so no list is
  built between them. The order in which the stage functions run changes (an
  `unsafePerformIO` or `crash` in one is treated as pure). See `doc/list-divert.md`,
  "Fusion".
- **`deadfields` is an opt-in stage.** It turns on `Compiler.RC2.Opts.DeadFields`: a call whose result
  is taken apart at once, some fields unread, calls a copy of the function that does not make
  them; a `Dec`-returning recursion like upstream's `isLTE` becomes a loop. Off by default: on the
  compiler and on lambda-rogue it changed nothing measurable (`doc/dead-fields.md`).
- **`staticeval` is an opt-in stage.** `Compiler.RC2.Opts.StaticEval` runs the CAFs by default
  (`nocafeval`); this turns it on for a call,
  `let` or `case` with no free local too: each is run at compile time by a small interpreter and replaced by
  its value when that is a small constant (`doc/static-eval.md`). Nothing with an effect is run,
  and fuel and size bounds stop a long loop or a value that grows. Off by default: on the compiler
  it shrinks the code by 0.7% and grows the data by more: the executable is 0.2% bigger.
  Whole-program compiles only.

  What `StaticEval` evaluates, by the directives given (the CAFs and the calls are switched
  apart; `staticeval` wins over the other two, since it asks for more than the CAFs):

  | Directives | CAFs | Calls, `let`s and `case`s inside functions |
  |---|---|---|
  | none | evaluated | not |
  | `nocafeval`, or `noconstfold` | not | not |
  | `staticeval` | evaluated | evaluated |
  | `staticeval` with `nocafeval` or `noconstfold` | evaluated | evaluated |

  `noconstfold` stops the CAFs because evaluating a CAF is a constant fold too; it does not
  stop `staticeval`, which is asked for by name.
- **`loosenative`** builds without the declared-type table and the every-path rule that the default applies to a parameter whose declared type shows nothing (`doc/native-type-inference.md`, "The default: a use on every path"); the every-path rule of reference counting stays. It miscompiles values whose type depends on a value; it is there to measure what the rule costs. With `strictnative` it does nothing.
- **`strictnative` is an opt-in stage.** A value is held natively across a function boundary (a
  worker's argument or result, a loop variable, a spliced callee's parameter) only where its
  declared type shows the representation; a lifted lambda, a copy rc2 made and a type variable are
  not shown, and stay boxed. Always-unboxed constructor fields (`noboolfield`) are off under it, and a
  constructor field is shadowed natively only as far as its declared type shows. For programs whose types
  depend on values (`doc/native-type-inference.md`, "The strict mode"). An incremental compile uses the
  declarations of the current module. In a whole-program compile `dumpstrict` writes the table to `<output>.strict`.
- **`latepushcon` is the other opt-in stage.** It turns *on*
  `Compiler.RC2.Opts.PushCon`'s post-RC push (`applyPushConRC`), right after
  the later `LateInline` run: the same case-into-tails push, with each
  known tail folded against its alt by explicit ownership transfer
  (`doc/constructor-escape-analysis.md`, "What is left after Early
  inline, and the RC-aware fold"). Off by default because on
  idris2-lsp it folds 243 tails but leaves the static constructor count
  unchanged. Kept so it can be measured on real workloads; run
  `verify.sh --directive latepushcon` after touching it, since the
  default suite never exercises it. Travels in the same list as the
  disables (`Stage.idr`'s `OptIn`).
- **`nomain` is a real, currently-supported directive, just not a
  pipeline-stage disable.** It's read as its own plain `Bool` directly
  in `compileExpr`, not threaded through `toRCDefs`/`disabled` at all,
  and only controls whether `Compiler.RC2.Emit`'s `footer` emits a C
  `main()` -- see section 5 below and `doc/export-support.md`'s
  "Linking as a library" section for the end-to-end scenario it exists
  for (linking an `%export`ed program into a hand-written C driver that
  supplies its own `main`). Because that generated `main()` is also
  where the runtime lifecycle hooks are called, a `nomain` driver must
  call `idris2rc2_rtInit()` / `idris2rc2_rtFinish()` itself -- see
  `doc/runtime-lifecycle.md`.
- **`multithreaded`** makes the generated `main()` switch reference
  counting to atomic operations right after `idris2rc2_rtInit()`, for a
  program whose threads start where the runtime cannot see them
  (`doc/hybrid-refcount.md`). A `nomain` driver calls
  `idris2rc2_enableMultiThreading()` itself instead.

## 3. Debug-dump directives

All of these share `directiveList`, checked *after* `toRCDefs` has already
produced its result (unlike section 2's stage disables, which
`toRCDefs` itself needs to consult *before* it runs).

If rc2 cannot write a requested dump, it reports the path and fails the
build. This also applies to a module's `.rcexpr` under `--inc rc2`.

- **`dumprcexpr`** -- dumps the final `RCExp`, after every non-disabled
  pipeline stage, to a `.rcexpr` file next to the `.c` output. See
  `doc/reading-the-ir.md` for the full format reference and how to read
  one.
- **`dumpnamed`** -- dumps the named case trees (`NamedDef`, upstream's
  `--dumpcases` format, its integer literals typed as in `reading-the-ir.md`,
  "Literal types") that `lowerProgram` is about to lambda-lift, after
  inlining, dead-argument removal and arity raising, to a `.named` file
  (whole-program compiles only). Combine with `noinline` to see them
  before inlining.
- **`dumpdualabi`** -- dumps `Compiler.RC2.Opts.DualABI`'s own Stage 2
  eligibility analysis to a `.dualabi` file, same directive mechanism as
  `dumprcexpr`. See `doc/dual-abi.md`. A first line counts the functions
  eligible to return by value, and each such function's line ends in
  ` ret1` (`doc/struct-return.md`).
- **`staticlib`**, **`sharedlib`** -- build the `%export`ed functions into
  `lib<name>.a` / `lib<name>.so` instead of an executable, and write
  `<name>.h` (the prototypes) and `<name>.link` (the link flags) next to
  it. Imply `nomain`; exclusive. Whole-program compiles only. See
  `doc/library-output.md`.
- **`sharedruntime`** -- link an executable, or write the `.link` of a static
  library, against `shared/libidris2rc2.so` instead of the runtime archive:
  the way for a program to use shared libraries built by rc2. See
  `doc/library-output.md`.
- **`dumppending`** -- writes a `.pending` file for `Compiler.RC2.Opts.Pending`
  (whole-program compiles only): how many non-tail call sites there are and
  how many of them need no trampoline, then the C names of the functions
  that never return a pending closure. See `doc/trampoline-elision.md`.
- **`dumpcc`** -- prints the exact C compile/link command(s) about to
  run, to stdout.
- **`writecc`** -- writes the same commands to `<name>.cmd` next to the
  `.c` (whole-program compiles only), one per line after a key: `cwd` (the
  directory they run in, since they name files relative to it), `object`
  (the object file), `compile` (the C source to that object) and `final`
  (the object to the executable, or the library of `staticlib`/`sharedlib`).
  `tools/c-split` reads it to write a Makefile for the parts it splits the
  `.c` into.
- **`ironly`** -- writes the same final `.rcexpr` as `dumprcexpr` and
  stops before generating C. For whole-program builds such as the
  `rcexpr-lint` self-check. Incompatible with incremental compilation,
  execution, `staticlib`, `sharedlib` and `writecc`.
- **`nocc`** -- writes the `.c` (and the `.h`/`.link` of a library, and the
  `.cmd` of `writecc`) and stops there: the C compiler does not run
  (whole-program compiles only). For a build that compiles the C another
  way, such as `tools/c-split`'s Makefile. With `dumpcc`, nothing is
  printed, since nothing runs; `writecc` writes the commands.
- **`keepforeign`** -- writes the C wrapper of every `%foreign` declaration,
  also one no call names any more (its calls were all inlined). Without it a
  whole-program build leaves such a wrapper out, headers and libraries kept
  (`doc/dead-code-elim.md`, "Not written, but not pruned"). For the tests that
  read a wrapper's shape.
- **`dumplifts`** -- writes a `.lifts` file listing each lifted
  definition with the top-level definition it came from, whether it
  was a lambda or a `Delay` (with its `LazyReason`), and its own
  parameter count. See `doc/lambda-lifting.md`.

## 4. Code-injection directives

Two directives splice arbitrary C straight into the generated `.c`,
right after its own `#include`s and before any generated definition
(`Compiler.RC2.Emit`'s `header`) -- so the injected code can use rc2's
own runtime types (`IDRIS2RC2_Value` etc.) and be called from generated
function bodies below it:

```idris2
%cg rc2 extraRuntime=path/to/helpers.c
%cg rc2 inlineRuntime=int64_t helper(int64_t x) { return x * 2; };
```

- **`extraRuntime=<path>`** reads the whole file and splices its
  contents in verbatim -- the same generic directive (and the same
  `Compiler.Common.getExtraRuntime`) the Chez backend already uses for
  `%cg chez extraRuntime=file.ss`.
- **`inlineRuntime=<code>`** is rc2's own text-instead-of-a-file
  companion (no upstream equivalent).

### The order of injected code is not guaranteed

When several `inlineRuntime` snippets (or several `extraRuntime` files) are
given, the order in which they appear in the generated file is not
guaranteed. It is the order in which the compiler hands the directives
back, and that may change between compiler versions (a compiler that keeps
its directives in a set, for example, returns them sorted by text, not in
the order they were written). So one snippet must not rely on another: a
`static` helper, a `typedef` or a macro defined in one snippet may come
after the snippet that uses it. Code that depends on other code goes into
the same `inlineRuntime=` snippet or the same `extraRuntime=` file.

### The two `inlineRuntime` landmines

Both are inherent to Idris2's own generic `%cg` lexer/parser, not
fixable without touching idris2-src, and not specific to any one
directive value -- they'd bite any sufficiently multi-line/brace-ending
`%cg` directive text, rc2-defined or not.

1. **Must stay on one line.** The `%cg name { ... }` braced form stops
   at the *first* literal `}` with no nesting support, so any real C
   function body (which has one) would get silently truncated. Writing
   the code right after `inlineRuntime=` (not `{`) instead hits the
   lexer's other, unbraced fallback, which just consumes the rest of
   the line verbatim with no brace-balancing at all -- but only if it's
   all on one line.
2. **Must not end with a literal `}`.** `Idris.Parser`'s own
   `stripBraces` unconditionally strips one trailing `}` (and one
   leading `{`) from *any* `%cg` directive's captured text, whichever
   lexer form produced it -- it can't tell a real function body's own
   closing brace from the braced form's delimiter. Since a C function
   definition always ends in `}`, this silently eats it, and the
   resulting mangled C only fails much later, at the gcc step, far from
   the real cause. A trailing `;` after the function's own `}` (a
   harmless empty top-level C declaration) sidesteps it, since that `;`
   becomes the new last character instead. For anything longer or
   trickier than a one-line snippet, use `extraRuntime=` and a real file
   instead.

### Natural pairing: bare `%foreign "C:funcName"`

The natural pairing for either directive is a *bare*
`%foreign "C:funcName"` declaration -- no lib/header field at all --
calling straight into the injected code by plain textual order in the
one generated translation unit. That skips building any separate
static library or wiring up `IDRIS2_CFLAGS`/`IDRIS2_LDFLAGS` entirely;
contrast with `libs/rc2base`'s own README, which needs all of that
because its C helpers live in a real separate `.a`.

## 5. Struct-typedef suppression (`externStruct=<name>`)

`Compiler.RC2.Emit`'s struct-collection pass (Part C,
`doc/c-struct-support.md`'s "Design" section) emits a `typedef struct
{ ... } name;` per distinct struct name reachable from any `%foreign`
def's own `Struct "name" [...]`-typed argument/return -- unconditionally,
with no check for whether `name` is already `typedef`'d by an included
system/library header. A struct name real code actually wants to bind
against (not just a program's own private struct, like
`Test24CStructSupport`'s own `test_point`) is frequently already
defined that way -- the sibling `idris2-curl` repo's own
`doc/version-info-struct.md` has a real example: libcurl's own
`curl/curl.h` already `typedef`s `curl_version_info_data`. Compiling
both typedefs into the same translation unit fails with `error:
conflicting types for 'name'`, from gcc, not from rc2 itself.

```idris2
%cg rc2 externStruct=curl_version_info_data
%cg rc2 externStruct=some_other_struct_name
```

Repeatable, one name per occurrence. Each named struct is skipped only
in `header`'s own typedef-emission step -- `StructDefs` (the field
name/type table `RStructGet`/`RStructSet` resolve a field against) is
never filtered, so `getField`/`setField` on a `Struct` of that name
keep working exactly as normal, compiling to the same
`((volatile name*)ptr)->field` C expression as any other struct.

**The Idris-side field list becomes purely nominal for a name in this
set.** Ordinarily (no `externStruct`), that field list is
authoritative -- it *is* rc2's own generated struct's real field order
and layout, byte for byte. Once a name is marked `externStruct`, rc2
emits no typedef of its own for it at all, so `((volatile name*)ptr)->field`
compiles against whichever real definition the included header
actually provides -- the C compiler resolves that field's offset from
*that* definition, never from the Idris declaration's own order. So a
field's name and type in the `Struct` declaration still have to match
the real external struct's own field for the resulting cast to be
correct (same name; a C-type-compatible type per `cTypeOfCFType`), but
the declaration's field *order* is irrelevant to correctness, and it
never needs to list every field of the real struct -- only whichever
subset `getField`/`setField` call sites actually touch, in whatever
order is convenient.

**A struct known only by its tag** (`struct tm`, `struct dirent`: no
`typedef`, so C code must write the `struct` keyword) works the same way.
Use the full C spelling, space included, in both places:

```idris2
%cg rc2 externStruct=struct dirent
Dirent : Type
Dirent = Struct "struct dirent" [("d_ino", Bits64), ("d_name", String)]
```

The name is used verbatim in the generated cast (`((volatile struct dirent*)ptr)->d_name`),
and the directive's value is everything after the `=`, so the space needs no
quoting. Without the directive rc2 would emit `typedef struct { ... } struct
dirent;`, which is a syntax error. `Test120CStruct/CgSpacedStructName.idr` is
the test.

**A wrong field type is not caught.** `RStructGet` casts the raw field
read to `cTypeOfCFType ty` before boxing it, so that a real header's
extra qualifiers (`const char *ssl_version` declared `AnyPtr` on the
Idris side) don't fail the build. The same cast also silences a genuine
mismatch -- wrong width, wrong signedness, a different shape entirely
-- and the binding then reads garbage at run time with no warning.
Matching each declared type to the header is on whoever writes the
binding; check it at review time for every `externStruct` binding.
`Test120CStruct/CgExternStructPtrField.idr` covers the `const` case.

## 6. Using directives in practice

- Directly on the `idris2-rc2` command line: `--directive VALUE`,
  repeatable (see section 1's example).
- Via `rc2/tests/verify.sh`'s own `--directive VALUE` flag, repeatable,
  forwarded straight to `idris2-rc2` -- the standard way to isolate a
  regression to one specific pass while testing, e.g. `--directive
  noloop` or `--directive noconstfold`, without hand-editing
  `toRCDefs`/rebuilding in between runs.

## 7. Motivating smoke tests

`rc2/tests/Test121CgRuntime/CgExtraRuntime.idr` (`extraRuntime=`) and
`rc2/tests/Test121CgRuntime/CgInlineRuntime.idr` (`inlineRuntime=`) are the
dedicated regression tests for section 4's directives.
`rc2/tests/Test120CStruct/CgExternStruct.idr` is section 5's own, and its own
companion header's comment shows the `conflicting types` failure this
directive exists to avoid. All three are listed in `verify.sh`'s
`NO_REFC_DIFF_TESTS`, since real RefC never reads `--directive`/`%cg`
for anything at all -- there's no shared baseline behavior to diverge
from, and no meaningful RefC comparison for `verify.sh` to make.

## 8. Timing diagnostics (`timing`)

Most passes already print their own wall-clock time unconditionally
via `logTime`/`logTimeOver` at a nonzero threshold, gated by the
ordinary upstream `log`/log-level mechanism, not by any directive here
-- see e.g. `Compiler.RC2.RC2.toRCDefs`'s own `logTime 2 "rc2: ..."`
calls around every stage. `Compiler.RC2.Opts.SpecClosure`'s own
whole-pass-level step lines (collect+group, `rebuildCafTable`,
`buildAll`, `redirectAll`) are the one exception: they were
originally left permanently unconditional (bypassing `log`/log-level
*and* any directive) while diagnosing the `O(distinct keys x program
size)` slowdown `doc/speculative-closure-specialization.md` describes
fixing. That investigation is long concluded, so they now only print
with `--directive timing` (`applySpecClosure`'s own
`maybeLogTimeOver`), same as every other opt-in diagnostic in this
document:

```sh
idris2-rc2 --cg rc2 --directive timing Program.idr -o program
```

The same directive also prints, per specialization round, the time of each
half (`SpecRound N: closure half` / `const-con half`) and of its steps:
collecting the keys, building and folding the clones (`buildAll`,
`buildConstAll`) and the redirect pass. `reused` counts functions whose call
sites were already known on entry to the half. `skipped` counts functions
whose bodies needed no redirect walk. These counts exclude constructors,
foreign declarations and error definitions. The half includes acceptance,
table updates and counting in addition to the timed steps. Each round
also prints one `SpecRound N` summary line: the clones kept by each half,
the definition count (and how many are new) and the total node count.

## 9. Target OS (`target-os=<name>`)

`System.Info.os` is `prim__os`. By default rc2 folds it at compile time to
the name of the OS the compiler runs on, and the generated C starts with a
check that the C compiler targets that OS:

```c
#ifndef IDRIS2RC2_OS_IS_LINUX
#error "rc2: prim__os was folded to \"Linux\" (target-os), ..."
#endif
```

So a cross build that forgot the directive stops at the C compiler instead of
running with the wrong name.

| Value | Meaning |
|---|---|
| none, or `host` | The OS of the compiler. The Chez backend only says `unix` for every Unix but macOS, so rc2 asks `uname -s`. Left dynamic when that fails. |
| `windows`, `macOS`, `Linux`, `FreeBSD`, `OpenBSD`, `NetBSD`, `Unix`, `Other` | That OS, for a cross build. Case-insensitive; `darwin`, `mingw32` and `cygwin32` are accepted too. |
| `dynamic` | Not folded: `prim__os` reads `idris2rc2_osString`, which the C compiler decides (`support/rc2/idris2rc2_ioprims.h`). No check is emitted. |

The fold replaces each read of the primitive, wherever it is declared, along
with `prim__codegen` (always `"rc2"`). It runs on the named case trees
(`Compiler.RC2.Opts.TargetOs.foldTargetPrims`), before `ListDivert`
and the inlining. The bodies of `System.Info.os` and `codegen` are then
literals, which `InlineCExp` copies into their callers, so a `case` on one
of them is settled before lambda lifting. `noconstfold` turns the fold off;
then no check is emitted either.

The folded value is the string the runtime itself returns on that OS, so the
two modes agree. They differ from the strings the compiler's own Chez
backend returns (`unix`, `darwin`); a program that compares against those is
already wrong under rc2.

Different values in one build (`%cg` pragmas and `--directive` together) and
unknown names are errors. `noconstfold` turns the fold and the check off.
`Test148TargetOs` covers each case.

`isWindows` (`os \`elem\` [...]`) is a CAF `StaticEval` evaluates (doc/static-eval.md),
and `NamedFold` settles a `case` on it or on `os` (doc/named-fold.md): the branch not
taken is gone before lambda lifting, with any `%foreign` only it called
(doc/dead-code-elim.md, "A `%foreign` in a branch not taken"). So a branch for another
OS may call what this one cannot build. `Test202DeadTargetBranch` checks it for each
`target-os`.

## Files

- `rc2/src/Compiler/RC2/RC2.idr` -- `toRCDefs`'s own stage-disable
  wiring, `compileExpr`'s own `directiveList` fetch and every directive
  read from it, `getInlineRuntime`, `getExternStructs`.
- `rc2/src/Compiler/RC2/Emit/Util.idr` -- `InjectedRuntime`, the
  header-scoped state the two code-injection directives write into;
  `ExternStructs`, section 5's own.
- `rc2/src/Compiler/RC2/Opts/SpecClosure.idr` -- `maybeLogTimeOver`, section
  8's own `timing` gate.
- `rc2/tests/Test121CgRuntime/`,
  `rc2/tests/Test120CStruct/` -- the motivating smoke tests
  (section 7).
