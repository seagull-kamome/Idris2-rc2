# Raising a closure-returning function's arity (world arity raising)

Status: implemented and on by default since 2026-09-26
(`Compiler.RC2.Opts.ArityRaiseCExp` on the case trees and
`Compiler.RC2.Opts.ArityRaise` on `RCExp`; `--directive noarityraise` turns it
off).
Grew out of `struct-return.md`'s "`apply` tails" open question.

## The problem

A function returning `IO` (or upstream's `Core`, a record around
`IO (Either Error a)`) often reaches the IR with its world argument split
off into a lambda of its own. Its body builds a closure waiting for the
world, and every caller applies that closure at once:

```
def TTImp.WithClause.mergeMatches  (fun args= [v1, v2, v3, v4] ret= Boxed)
  partial TTImp.WithClause.{mergeMatches:0} missing= 1 [v1, v2, v3, v4]

-- a caller
let x : Boxed =
  let c : Boxed =
    call TTImp.WithClause.mergeMatches [a, b, c, d]
  apply c [w]
case x of
  Prelude.Types.Left ... -> ...
  Prelude.Types.Right ... -> ...
```

Each call allocates the closure, captures (and so `dup`s) every
argument, dispatches through `apply`, and frees the closure again. The
`Either` the lambda returns sits behind the `apply`, so struct return
(`struct-return.md`) never sees it: the callee's result shape is
unknown.

A tail may also be a constant closure, one that captures nothing
(`#Main.{sumPos:0}/1~closure`, `RCConstPartial`), and a function may
pattern-match on its explicit arguments before choosing which closure to
return. A small `Core` clone shows both:

```idris
sumPos : List Int -> Core Int
sumPos [] = pure' 0
sumPos (x :: xs) = if x < 0 then throw' "negative"
                   else sumPos xs `bind` \s => pure' (s + x)
```

```
def Main.sumPos  (fun args= ["v38:Boxed"] ret= Boxed)
  case v38 of
    _builtin.NIL ... -> #Main.{sumPos:0}/1~closure
    _builtin.CONS ... args= [v39, v40] -> partial Main.{sumPos:2} missing= 1 [v39, v40]
```

### Where the shape comes from

Upstream's own dumps (`--dumpcases`, `--dumplifted`, see
`idris2-src/docs/source/reference/debugging.rst`) show it already in the
case trees: the elaborator matches on the explicit arguments first and
puts the world's lambda inside each branch.

```
-- --dumpcases
Main.sumPos = [{arg:0}]: (%case !{arg:0}
  [(%concase _builtin.NIL ... (%lam {eta:0} (Main.pure' [0, !{eta:0}]))),
   (%concase _builtin.CONS ... [{e:2}, {e:3}] (%lam {clam:0} (%case ...)))] Nothing)
-- --dumplifted
Main.sumPos = [{arg:0}][]: %case !{arg:0} of
  { %conalt _builtin.NIL() => <Main.{sumPos:0} underapp 1>()
  | %conalt _builtin.CONS({e:2}, {e:3}) => <Main.{sumPos:2} underapp 1>(!{e:2}, !{e:3}) }
Main.{sumPos:2} = [{e:2}, {e:3}][{clam:0}]: ...
Main.main = ... Main.sumPos(...) @ (!{ext:0}) ...
```

Lambda lifting turns each branch's lambda into a function of its own
whose captured variables come first and the world last (`args` then
`scope`), so appending the world to a `partial`'s arguments is exactly
the saturated call. A caller's `f(...) @ (w)` becomes the
`let c = call f ...; apply c [w]` pair in the `RCExp`.

## Soundness: the prefix of a raised function must not act on the world

Replacing `f` with a wrapper that returns a closure of `f#` moves the
part of `f` before its closure tail (the *prefix*) from construction to
application. That is invisible when the prefix only matches on arguments
and builds values. It is wrong when the prefix performs
effects, which happens for `f : ... -> IO (IO a)` once the world has been
folded into `f`'s own parameters (a lambda `\env, done => do done 1; pure
cancel` is lifted to `(env, done, w)`; the case tree shows it as
`\env => \done => \{world:0} => let _ = done 1 {world:0} in \{eta:0} => ...`):
its closure tail is the *result* `pure cancel`, not a world lambda, and the call
`done 1` with `w` would run only when somebody applies that result, if ever.

The IR has no types. The name `{eta:N}` can refer to the world lambda of
`sumPos` or to a returned action. The world is often the last parameter, but
it can also be a field of one, as in `settle p (Good v w) = ... w ...`, or
an erased value after inlining.

Both passes check the `let` values on the way to a closure. Before lifting,
the check also covers case scrutinees and arguments of tail calls.
`Opts/Acting.idr` follows calls back from functions that can have effects.
These include external primitives,
foreign functions returning `IORes`, applications of unknown closures and
calls to definitions missing from the current module. The bodies of delayed
expressions and lambdas do not run when their closures are built.

After lowering, a named call needs an argument that could carry the world.
Native values and locals used as numbers or compared with constants are
excluded. Erased arguments still count. An unknown closure may already hold
the world. Applying it, even to a number, can perform IO. Both passes therefore
treat the application as potentially effectful. `FoldrLoop` shares the closure
analysis and checks its step's accumulator separately (`foldr-loop.md`).

The regression tests are in `rc2/tests/Test171ArityRaiseCases`:
`ArityRaiseWorldParam` (a cut-down `Control.Task`: the callback called in the
lambda, through a named function, and through a local action),
`ArityRaiseCancelWorld` (a lambda in tail position that is the result) and
`ArityRaiseResultWorld` (the token is in a field or captured by a closure).
`libs/control-async/tests/TestTask` hits the first through the library.

The following measurements predate the change to `Acting`.

Raised functions / raised call sites of the RCExp run, before its guard
(`worldInPrefix`) and with it, the case-tree run's `actsIn` not yet there (`TestWidget`
and `TestProgram` of termui, `TestWebAPIPure`, `Test92ArityRaise`,
`Test93ApplyFold`, `TestTask`): 8/12 and 8/12, 21/38 and 16/29, 2/10 and 2/10,
3/8 and 3/8, 3/5 and 3/5, 11/16 and 6/15. The functions lost are the `Async`
starters of `Control.Task` and the callbacks of the termui program, which do
act on their world.

## Sharing a pure computation

Even a pure prefix can take time. In `Test239SharedPrefix` the loop in
`mk` should run once for each call to `outer`, however often its result
is applied.

```idris
mk n k = let t = go n 0 in \y => t + y + k
outer n = let h = mk n 1 in \y => h (y + 1)
```

Replacing `mk` with a wrapper would repeat `go` at every application.
Moving `mk n 1` to the one use of `h` would do the same, since that use
is inside another lambda.

Both passes use the same tail-call analysis twice. The effect check
decides which functions can have a raised version. The second check
decides which can become wrappers. It rules out a call, force or
external primitive before the closure, including work reached through a
tail call. Building a lambda or delay does not run its body. This is a
cost heuristic. It does not estimate the cost of arithmetic or allocation.

## Measurements (idris2-lsp, 2026-09-26)

A throwaway tool in the session scratchpad parsed the final `dumprcexpr`
with struct return off.

Of the 2,148 functions that struct return would add if every `apply`
tail were allowed (an upper bound: 4,245 cased call sites become 4,656),
the closure in those tails comes from:

| closure origin | `apply` tails |
|---|---|
| the result of a call | 1,181 |
| a field of a constructor (`MkMonad`/`MkApplicative`: 283) | 324 |
| a parameter (a continuation, `mapTTImp f`) | 253 |
| other | 112 |

A dictionary field or a parameter says nothing about what the closure
returns without specialisation, and the whole upper bound is small. The
call results are the pattern above:

- **622 functions** return a closure missing exactly one argument in
  every tail (a `partial ... missing= 1`, a constant closure missing 1,
  a crash, or a tail call to another such function). 136 of them are
  bare wrappers, `f args = partial g missing= 1 args`.
- **4,069 `apply` sites** saturate a call to one of them: 1,057 in a
  tail, **2,826** switched on at once.
- With the world passed as an extra parameter instead, 338 of the 622
  become eligible for struct return, and 1,247 of the 2,826 sites become
  cased calls to a struct-returning worker (struct return has 4,245
  cased sites today: +29%).

The pattern belongs to `Core`-style code: idris2-missing-containers has
two such sites.

## The transformation

For each function `f` in the set `R` above, make `f#` taking one more
parameter `w`:

- a tail `partial g missing= 1 xs` becomes `call g (xs ++ [w])`;
- a tail constant closure `g/1~closure` becomes `call g [w]`;
- a tail call `call h ys` to `h` in `R` becomes `call h# (ys ++ [w])`;
- a crash stays.

A caller that stores the closure still calls `f`. For a cheap prefix,
`f` becomes the bare wrapper `partial f# missing= 1 args`. Otherwise
`f` keeps its prefix and builds a closure over the result. The body of
that closure is already a separate function after lifting. A bare
wrapper `f` of `g` needs no `f#`. Its sites call `g` directly.

A call site `let c = call f xs` in `R` whose `c` is used exactly once,
by an `apply c [w]` evaluated right after it (the `let`'s body, or the
value of the next `let`, as in the examples), becomes
`call f# (xs ++ [w])`. Moving the call past nothing keeps evaluation
order intact. The call may end a chain of `let`s in the value
(`let c = (let a = ...; call f [a]); apply c [w]`, what an inlined
argument leaves); the raised call takes its place at the end of that
chain. Everything else keeps the closure.

`R` is a greatest fixpoint, like struct return's plan: tails are read
through `let` bodies and the branches of every `case`, and a function
must reach at least one closure tail. A lazy call or a lazy `apply` is
left alone, and so is a function of no arguments (a CAF: its closure is
built once and shared, see `caf-memoization.md`).

## Placement

World arity raising happens at three points of the pipeline
(`Compiler.RC2.RC2`'s `compileExprWhole` and `toRCDefs`), the first two
raising functions and the third a fold:

1. **On the named case trees, before lambda lifting**
   (`Compiler.RC2.Opts.ArityRaiseCExp`, `raiseNamed`): after `LazyCaf`,
   `InlineCExp` and dead-argument removal (`DeadArgs`), right before
   lambda lifting and RC normalization. The case trees name locals by
   name, so a parameter can be added without renumbering anything. A
   lambda in a tail position is turned into a `let` in place, so its
   body sits in the raised function instead of in a lifted definition
   that the raised function calls. An incremental compile (`--inc rc2`,
   `incCompile`) runs it too, after inlining but without dead-argument
   removal.
2. **On the pre-RC `RCExp`** (`Compiler.RC2.Opts.ArityRaise.applyArityRaise`),
   in `toRCDefs` after the early inline and the lazy fold, before TRMC,
   `ClosureCtx`, CAF memoization and RC annotation. It catches what the
   first run could not see (an `%inline` function's `bind` is only
   spliced in at the early inline, say). Where the first run left a bare
   wrapper the new sites call its target directly. There are no `dup`
   or `drop` nodes yet, so `annotate` decides ownership for the new
   calls as for any other.
3. **Post-RC fold** (`Compiler.RC2.Opts.ArityRaise.applyFoldApplied`), on the
   annotated, loop-converted `RCExp`, right after `LateInline` and before
   the optional post-RC `PushCon`, `Sink` and DualABI. See "Post-RC fold"
   below.

Everything after the first run sees direct calls: `ConstFold`, `PushCon`,
the specialisations and the inliners. A small raised function may inline
into its caller, and a known constructor coming back from it may fold.
DualABI then gives the raised function native parameters and a struct
return like any other function.

`--directive noarityraise` turns off both raising runs and
`--directive noapplyfold` the fold.

A tail call to `g` inside a raised function is an ordinary tail call:
`Loop` turns a self tail call into a `goto`, and any other goes through
the trampoline as before. Before the rewrite, the function returned the
closure to its caller's `apply` instead, which is no deeper.

## Implementation

**Case-tree run** (`ArityRaiseCExp.applyArityRaiseCExp`). `raisePlan`
reads each function's tails through `let` bodies and every `case`
branch: a tail is a lambda, a crash, a saturated call to a named
function, or something else. The functions to raise are the greatest
fixpoint of "every tail is a lambda, a crash or a saturated call to
another function in the set" that reach at least one lambda; a function
with no arguments (a CAF) is never in the set. For each function `f` in
the set:

- `rc2_raised_f` takes the arguments of `f` and a world `w` last. A tail
  lambda `\x => b` becomes `let x = w in b`, a tail call to `g` in the set
  becomes a call to `rc2_raised_g` with `w` appended, a crash stays.
- For a cheap prefix, `f` becomes `\w => rc2_raised_f args w`.
  Otherwise `share` gives each tail lambda a function taking its captures
  and then its argument. Both the returned lambda and `rc2_raised_f`
  call it directly. The inliner counts these two calls and can see
  that the body is shared.
  A `let` binding another producer used once can benefit from different
  rewrites in the two versions. Leave its body in place so the raised
  version can turn a recursive application into a direct call after
  binding `w`.

Call sites everywhere (including `main`) are rewritten: an application
`(f xs) w rest` with `f` in the set and `xs` saturating it becomes
`rc2_raised_f (xs ++ [w])`, applied to `rest` if any. A `let x = f xs`
whose `x` is used exactly once, as `x w rest` somewhere inside the body,
can be rewritten at that use. Crossing a lambda or delay requires a cheap
prefix and arguments free of work. A binder that would capture a name
read by the moved call always prevents the move.

**`RCExp` run** (`ArityRaise.applyArityRaise`). It makes the same
transformation as described in "The transformation" above, on the shapes
`partial`/`call`/`apply`: `raisePlan` finds the functions whose tails are
closures missing exactly one argument, crashes and calls to others in
the set. Callers of a bare wrapper `partial g missing= 1 [its parameters]`
can call `g` directly. For the others `raiseTails` builds a fresh
`rc2_raised_f`. Only functions with cheap prefixes become bare wrappers.
`rewriteSites` replaces adjacent construction and application with a
direct call in every body.

**Fold** (`ArityRaise.applyFoldApplied`) is described under "Post-RC
fold".

Two existing bugs surfaced on the new shapes, both fixed with it:

- `Sink` moved a `let` whose value reads a local past a `drop` of that
  local (`branch-sinking.md`'s "Not sinking a read past its operand's
  drop"); `rcexpr-lint` caught it on idris2-lsp.
- `MutualLoop` shared parameter slots between members by position, so
  one slot could hold one member's closure and another member's `Int`,
  and native-shadow promotion then unboxed the closure
  (`loop-conversion.md`'s "Bugs found" 8); `BenchArityRaise` crashed
  on it. Members now share slots only within one class of parameter
  (by the native type Loop would promote it to), and a class-less slot
  is never promoted.

## Results (2026-09-26)

idris2-lsp, final `dumprcexpr`, `rcexpr-lint` clean both ways:

| | `noarityraise` | raised |
|---|---|---|
| definitions | 22,798 | 19,530 (1,325 raised) |
| `apply` | 9,161 | **3,771** (−59%) |
| `partial` | 11,115 | 8,556 |
| struct workers | 726 | 1,345 |
| `let ... : RetN` (cased struct sites) | 6,164 | **9,952** (+61%) |
| `reuseOffer` | 17,768 | 12,658 |
| `con` | 51,038 | 49,498 |

The definitions that go are mostly the closures' own lambdas
(`{f:0}`), now called only from the raised version and inlined into it,
and the originals whose every site was rewritten.

`tests/bench/BenchArityRaise.idr` (`BenchStructReturn`'s `step` chain against
a `Core` clone whose `pure` and `>>=` are `%inline`, as upstream's are;
five million calls, best of five): **2.15 s → 1.02 s**. Without the
`%inline` the `bind` is only inlined after RC annotation, where this
pass no longer runs, and the gain is 3.21 s → 1.77 s. `Test92ArityRaise`
covers pattern matching, a constant closure, a tail delegation, closures
kept in a list and applied later, and a plain `IO` function.

idris2-missing-containers (two such sites; six alternating runs, the first
left out, averaged): 8.05 s → 7.83 s (−2.8%), identical output.

## After `LateInline` (investigated 2026-09-26)

The pass runs before RC annotation, so a site that only `LateInline`
exposes afterwards keeps its closure. idris2-lsp's final IR has 3,788
`apply` sites left; by where the closure comes from:

| closure | `apply` sites | without `LateInline` |
|---|---|---|
| a parameter (a continuation, a higher-order argument) | 1,161 | 2,467 |
| a call result | 1,092 | 860 |
| a constructor field (a dictionary method) | 857 | 848 |
| a `case` and the like | 318+ | 262+ |
| a `partial` in the same function | **110** (52 exact, 58 with more arguments) | 75 |

Of the call results, 186 apply the result of a raised function's
wrapper (`partial f# missing= 1`) at once (72 without `LateInline`).
Upstream's `>>=` is `%inline`, so its splice happens before RC
annotation and this pass sees it; only a non-`%inline` `bind`, like
`BenchArityRaise` without it, leaves the shape to `LateInline`. So the
post-`LateInline` part is about 300 sites: the "post-RC fold" below.

The remaining call results mostly come from callees whose tails mix a
`partial` with other closures: `partial`+`apply` (190), `partial`+a
variable (72), only `apply` (226), only a call (218). Raising those
too (a tail `apply h ys` becomes `apply h (ys ++ [w])`, a variable `x`
becomes `apply x [w]`, a call to an unraised function `h` becomes
`let c = call h ...; apply c [w]`) is sound, but saves a closure only in
the `partial` branches. Not pursued yet (`TODO.md`).

### Post-RC fold (implemented 2026-09-26, `--directive noapplyfold`)

Right after `LateInline`, before `Sink` and DualABI, a `let c` whose
value ends (through leading `let`s and `dup`s) in `partial g m xs`, or
in a call to a bare wrapper `f xs = partial g m xs`, and whose `c` is
applied exactly once afterwards, by an `apply c ys` outside any loop, and
otherwise only dropped:

- `|ys| == m`: the `apply` becomes `call g (xs ++ ys)`;
- `|ys| == m + 1` and `g` is itself a bare wrapper of `h` missing one:
  it becomes `call h (xs ++ ys)`.

The value's leading `let`s and `dup`s stay where they were; only the
closure's construction moves to the `apply`. No `dup`/`drop` changes:
`partial`, `call` and `apply` all consume their arguments, and moving
the construction later keeps every reference count the same until
then, since the closure's references to `xs` were the ones the code in
between never touched. Annotation has every path consume `c` somewhere,
so every path either applies it there or drops it (below).

A `drop c` on a path that never applies the closure becomes a `drop`
of what the closure held, its Boxed captured arguments: the closure is
fresh and nobody else holds it, so dropping it would have dropped
exactly those. A captured `RInlineNative` local (spliced where it is
read) keeps the closure in place, since its read must not move.

Results: `BenchArityRaise` with a non-`%inline` `bind` (Test93's shape)
runs 1.77 s → **1.18 s** (with `%inline`: 1.02 s, unchanged). On
idris2-lsp, `apply` goes 3,771 → 3,507, a `partial` applied in its own
function 110 → 25, cased struct sites 9,952 → 9,984; `rcexpr-lint`
clean. `Test93ApplyFold` checks `run` is left with no `apply`.

### Raising functions whose tails mix closures: estimate (2026-09-26)

Not implemented. On idris2-lsp's final IR (with the pass and the
post-RC fold), 915 `apply` sites still apply a call's result at once;
for 839 of them (84 callees; 374 switched on at once, 66 in a tail)
every tail of the callee is some closure. Weighting each callee's tails
equally, per site:

| raised tail | weight | closure allocation |
|---|---|---|
| `partial ... missing= 1` → a call | 250 | saved, as in the pass itself |
| `partial ... missing= m > 1` → `partial ... missing= m - 1` | 51 | one saved |
| `apply h ys` → `apply h (ys ++ [w])` | 270 | saved when `h` was under-applied (most) |
| a variable `x` → `apply x [w]` | 47 | none (the `apply` just moves) |
| a call to an unraised `h` → `let c = call h ...; apply c [w]` | 222 | none |

About 300 sites save a closure for certain, 570 counting the `apply`
tails: one to two tenths of what the pass itself reached (4,069). An
`apply` or variable tail leaves the raised function's result shape
unknown, so struct return gains next to nothing, unlike the pass
itself. The best candidates are mostly-`partial` functions with a few
`apply` tails (`goPTerm` 97 sites, `schExp` 80, `processDecl` 12);
restricted to callees whose tails are only `partial`s and `apply`s,
292 sites (188 cased) remain, and the rewrite needs only the `apply`
rule on top of the pass. How often these run is unknown while
idris2-lsp cannot reach C generation.

## On the case trees (2026-09-29)

The first run moved before lambda lifting (`Compiler.RC2.Opts.ArityRaiseCExp`),
after inlining and dead-argument removal (see "Placement" above). It used to
run on the pre-RC `RCExp`, because the case trees were then de Bruijn
indexed; rc2 now reads them by name. A function whose every tail is a
lambda, a crash or a saturated tail call to another such function gets
`rc2_raised_f` taking the world `w` last; a tail lambda `\x => b`
becomes `let x = w in b`, so its body sits in the raised function
instead of a lifted definition it calls, and `f` becomes `\w => rc2_raised_f
args w`. Every `(f xs) w` calls `rc2_raised_f` directly. The run after
early inline stays on the pre-RC `RCExp`.

idris2-lsp, `rcexpr-lint` clean, against the RCExp version:

| | before | after |
|---|---|---|
| definitions | 18,921 | 18,213 |
| `con` | 51,716 | 48,571 |
| `partial` / `apply` | 8,019 / 4,006 | 7,499 / 3,672 |
| `dup` / `drop` | 89,424 / 179,394 | 83,513 / 171,149 |
| constructors returned by value | 8,923 | 9,507 |
| `MutualLoop` fall-through crashes | 459 | 96 |

A raised function that called its own lifted lambda, which called it
back, is now simply self-recursive, so fewer mutual loops are merged.
Arity raise takes 0.14s instead of 0.45s, early inline 4.76s instead
of 5.52s, and the run after early inline 0.27s instead of 0.77s.
