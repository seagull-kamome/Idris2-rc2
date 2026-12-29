# Tail recursion modulo constructor (TRMC)

Status: phases 1 to 3 implemented (2026-09-26 and 2026-09-27,
`Compiler.RC2.Opts.Trmc`), phase 4's hole address and phase 5 too
(2026-12-27); the rest of phase 4 was done elsewhere (see "Plan"). What
remains is tracked in `TODO.md` ("tail recursion modulo constructor").
Motivation is in `KNOWN-BUGS.md` ("deep non-tail recursion overflows
the C stack").

## Problem

```idris
mergeBy order (x::xs) (y::ys) = case order x y of
    LT => x :: mergeBy order xs (y::ys)
    _  => y :: mergeBy order (x::xs) ys
```

The recursive call sits under `::`, so it isn't a tail call. Every
element costs one C stack frame. rc2 runs on the C stack (8 MB), so
`mergeBy` crashes at 100k elements, `[1 .. n]` (`takeUntil`) likewise,
and `sort` at 1M. Chez grows its stack and completes all of these.

Measured on idris2-lsp's final RCExp (`TODO.md` has the full table):
- 283 tail `::` sites have one recursive field;
- 365 more are on other constructors, mostly term traversals;
- 151 have two or more recursive fields.

## Idea: destination passing

Build the cell *before* the recursive call, with the recursive field
left as a hole. Then let the recursive call fill that hole instead of
returning. The recursive call becomes a tail call, and the existing
Loop conversion turns it into a loop.

Every cell is fresh (`RCon`) and unreachable from anywhere but the
chain under construction until the function returns. Writing into it
is therefore unobservable, the same argument as Perceus/Koka's TRMC and
this project's own `reuse=`.

## Shape of the rewrite

For an eligible function `f`, the pass emits two functions.

**`f#`** (`MN "rc2_trmc_<f>"`) is the accumulating version. Its
parameters are `f`'s parameters plus two more, `res` and `last`:
- `res` is the first cell of the chain, returned at the end.
- `last` is the address of the hole that is still open, a native `Int`
  ("The hole is an address" below).

`res` is an ordinary owned `Boxed` local. Until the first site has built a
cell, `res` is NULL and `last` is 0 ("no chain" below). `f#`'s body is `f`'s body with
each tail rewritten:

| Tail of `f` | Tail in `f#` |
|---|---|
| recursive site: `let v = call f as'; C [.., v, ..]` | `let c = C [.., NULL, ..]; let h = hole c.k; let res' = (no chain: c; else fill last = c; res); call f# as' res' h` |
| plain self tail call `call f as'` | `call f# as' res last` |
| any other tail `e` | no chain: `e`; else `let r = e; fill last = r; res` |
| `crash` | unchanged |

Here `k` is the hole's field index, which each site knows statically.

"No chain" is a `cmp EQ_Int [last, #0]`. At a site only `res'` is chosen by
the test; the call that continues is written once.

**`f`** keeps its name and signature, so no caller changes. Its body only
starts the chain:

```
call f# as [__] #0
```

LateInline splices this one call into every caller, so `f`'s body exists
once, in `f#`. A call that never reaches a site returns `e` from the "no
chain" branch: it allocates nothing more than `f` did, and costs one test
of `last`.

#### Why the entry holds no copy of the body (2026-11-24)

The first version gave `f` its own body with the sites rewritten to start
the chain (`let c = C [..]; call f# as' c c`), so that a call that never
recurses did not test `last`. That copy is a peeled first iteration: the
test cannot be hoisted, since `last` is NULL only on the first one. In
`rc2-norepl` the copies cost more than the test:

| | C of `rc2-norepl` |
|---|---|
| `--directive notrmc` | 101.5 MB |
| entry with its own body | 111.7 MB |
| entry that only starts the chain | 107.7 MB |

The benchmarks of `rc2/tests/bench` run as fast as before (`BenchListFuse`,
which maps and filters a long list through TRMC loops, within 0.3%).

After Loop conversion, `f#` is a loop over the original parameters plus
`res` and `last`, `last` a C `int64_t`. Each iteration does one allocation
(usually a `reuse=` of the dying input cell) and one field store.

### Several hole indexes (phase 3)

The sites may fill different field indexes, such as `Bind` and `App` in one
term traversal. Nothing in `f#` depends on it: each site takes the address of
its own hole (`hole c . 0`, `hole c . 1`), and a fill stores through the
address whatever field it is. Every constructor keeps its fields in `args`
(`constructor-layout.md`).

Before the hole was an address, `f#` took the index of `last`'s hole as a
third extra parameter, `hk`, and until 2026-11-24 a fill was a `case` over it.

### Several recursive fields (phase 3)

Of a site such as `Node (f l) x (f r)`, only the last-evaluated
recursive call becomes the hole. The earlier ones stay ordinary calls
to `f`; once LateInline has spliced the entry, they call `f#` with no
chain (`call f# l [__] #0`). They are not tail calls, so `f` and `f#`
never form a cycle that MutualLoop would merge. A tree map therefore loops
down its right spine and recurses only as deep as the tree's left
branches.

### The hole is an address

`last` is the hole's address, held as a native `Int` (`int64_t`). It counts
no reference, so it needs no `dup` or `drop`, and no new `Rep`: every pass
already carries a native `Int`.

**It stays valid because `res` owns the chain.** `res` holds the first cell
and each cell's hole field holds the next one, so the newest cell is alive as
long as `res` is. `f#` gives `res` up only in the tail that returns it, after
the last fill (and in `crash`, which does not return).

**It is taken before the cell is consumed.** At a site, `let h = hole c . k`
comes before the `fill` or the `res'` that takes `c`. After that `c` may not
be named without a `dup`.

**Passes learn its type from the pass that made it.** TRMC runs after native
inference, so the parameter is declared `Boxed`, and Loop and DualABI make it
native as they do any parameter that is read natively. `last` has no read on
some paths (a `filter` step that drops its element only passes it on), which
the default mode would take as no evidence
(`native-type-inference.md`, "The default: a use on every path"). `applyTrmc`
therefore returns the `last` parameters, and `toRCDefs` adds them to the
table of declared types (`NativeUse.showNatives`).

A `Boxed` `last` is still correct, only slower: with `--directive noloop` it
is a boxed `Int`.

## The IR nodes: `RHole` and `RFill`

```
RHole : FC -> (cell : RCLocal) -> (field : Nat) -> RCExp
RFill : FC -> (hole : RCLocal) -> (value : RCLocal) -> (postDrop : List LocalId) -> RCExp
```

`RHole` (`hole v1 . 1` in the dump) is the address of a field, bound by a
native `Int` `let`. It borrows `cell`, and has no `postDrop`: the pass that
builds it always consumes `cell` afterwards. It is not an `ROp`, so Sink,
which moves a pure op to where it is used, does not carry it past that
consumption. Emit lowers it to
`(int64_t)(intptr_t)&((IDRIS2RC2_Constructor *)cell)->args[field]`.

`RFill` (`fill v2 = v3`) evaluates to Unit, like `RStructSet`, and is always
`let`-bound:
- It stores `value` at `hole` without dropping the old content, which is the
  `NULL` hole.
- It consumes `value`.
- It reads `hole` as a native `Int`; `postDrop` names it only where it is
  held `Boxed`.

Emit lowers it to `*(IDRIS2RC2_Value **)(intptr_t)hole = value;`.

The cases that matter in the passes are:

- **RC (`annotate`):** `value` is a consumed operand, `hole` and `cell` are
  borrowed.
- **DeadVars/Sink:** `RFill` has an effect. It must never be removed
  as a dead `let`, never sunk into a branch, and never moved past
  another `RFill`.
- **NativeUse, Loop, ConAltNative, LateInline:** `hole` is a native read at
  `Int`, like an operand of an `RCmpCase`.
- **Pretty, and rc2base's AST/Parser/Lint:** the `hole` and `fill` lines.

The hole itself is written as `RCNull` in the `RCon`'s argument list.
That is safe because nothing after this pass projects fields out of a
let-bound `RCon`:
- `RCConstCon` is only created by ConstFold, which runs earlier.
- `PushConRC` only uses the tag.

## Eligibility

A function `f` is rewritten when all of the following hold.

1. It is a `RCFun` with at least one *recursive site*. A recursive site
   is a tail `RCon C args`:
   - one of whose `args` is a local bound (through any nest of `let`s) to a
     strict, saturated `RAppName f as'`, or to another `RCon` with such an
     argument, at any depth ("A hole in a held cell");
   - that local, and that of each `RCon` on the way, is used nowhere else.
2. (Phase 1 only; lifted by phase 3.) All its recursive sites use the
   same constructor field index `k`. `::` always uses field 1.
3. The `C` of each site, and each `RCon` on the way, is a real heap constructor: arity ≥ 1, not a
   newtype, not one of the NULL-represented nullary ones.
4. No `let` evaluated between the recursive call and the `RCon` can have an
   effect ("Work after the recursive call"). The rewrite evaluates those lets before the recursive call,
   which only reorders pure computations. A crash or divergence inside
   one of them now happens before the recursion's, and the result is
   the same.
5. The function is not `%foreign`, not a CAF, and not already a loop
   body produced by MutualLoop. Mutual recursion is phase 2.

When a tail has two or more such calls, the last-evaluated one that calls a
member of the group (phase 2) is the one to rewrite; the others stay ordinary calls (phase 3). They are evaluated before it,
so they are not among the lets that eligibility 4 checks.

### A hole in a held cell

`x :: y :: f xs` is two cells in the tail, and the hole is in the inner one.
The tail constructor is still what fills the previous hole (or becomes `res`),
and only the address passed on differs:

```
let w = con (::) [y, [__]]
let h = hole w . 1
let c = con (::) [x, w]
let res' = (no chain: c; else fill last = c; res)
call f# as' res' h
```

`h` is taken right after `w` is built, before `c` consumes it. ANF puts `w`'s
`let` inside the `let` of the argument it is, so `flattenCons` first lifts it
out; only a function that has a site keeps the flattened body.

### Work after the recursive call

In `f xs :< g x` the recursive call is not the last thing evaluated: `g x`
comes after it, and the rewrite evaluates it before. That is unobservable
unless `g x` has an effect. A `let` may move when it is an operator, an
allocation, a `case` of such, or a call to a function that is *effect-free*
(`effectFree`, on `Util.reachOnly`): no body it can reach runs an `RExtPrim`, a C function, a
struct access, an `RApp` or an `RForce`. The bodies are searched only for a
call that stands after a candidate, and the search stops at the first effect:
classifying every function of the program took 3s on `rc2-norepl`.

**Why not "takes no `%World`".** In the IR an effect needs a token, but the
token need not show: a function's own world parameter is a local like any
other, and a library may thread a token type of its own, which the IR cannot
tell from data. A closure's or a lazy value's effects do not show at all. So
`map`'s `map f xs :< f x` for an unknown `f` stays a recursion, while the copy
SpecClosure makes of it for a known `f` calls `f` directly and qualifies.

## Through a wrapper

`Compiler.RC2.Opts.TrmcWrap`, right after `Trmc`; disable it alone with
`--directive notrmcwrap`.

```idris
checked (x :: xs) = if x < 0 then Left x else do
  ys <- checked xs
  Right (x + 1 :: ys)
```

The recursive call is not under a constructor: its result is taken out of a
`Right`, goes into a cell, and the cell into a new `Right`. `Maybe`, a pair
(`partition`, `span`, `splitAt`, `unzip`) and any other constructor work the same.
In the IR a *site* is a self call bound to `r`, followed by a `case r` where

- every alternative but one gives `r` back as it was (`Left e -> Left e`);
- the remaining one, for the *wrapper* `W v1 .. vn`, ends in every tail with a `W`
  whose field `i` is `vi` itself or a cell (or cells, "A hole in a held cell")
  holding it, and uses `vi` nowhere else.

Each field that some site puts in a cell gets a `res` and a `last` of its own, so
`Either` and `Maybe` have one chain and `partition` has two. The twin builds the
cells and calls itself. A tail `W v1 .. vn` closes the chains (`vi` goes in the open
hole, `resi` in the new `W`), and a tail with another constructor returns it and drops them:

```
checked# xs res last =
  case xs of
    [] -> let y = (last == 0: [__]; else fill last = [__]; res) in con Right [y]
    x :: xs' ->
      if x < 0 then con Left [x]
      else let c = con (::) [x + 1, [__]]
           let h = hole c . 1
           let res' = (last == 0: c; else fill last = c; res)
           call checked# xs' res' h
```

A tail that is another function's result is taken apart first; with one chain that is
still empty it stays a tail call.

**What a failure skips.** The lets between the call and the `W` run before the
call now, so they must have no effect, as in "Work after the recursive call". When
another constructor than `W` can come back there is more to it: a `Left` from
further down used to skip them, and

```idris
  ys <- shares xs
  Right (100 `div` x :: ys)
```

would divide by zero where it returned a `Left`. There they must also be sure to
return (`alwaysReturns`): no `div` or `mod`, no partial string operator, no call that can
recurse. A function that breaks this stays a recursion.

**The price of a failure.** The recursion built no cell until it knew the end was
good; the loop builds one per element and drops them all when it fails ("Phase 6").

**What it leaves alone.** Every tail that is no site gets code to close the chains. A
function over a list has a few such tails, but a walk over a term has dozens, and its
depth is the term's: a function with more than eight (`maxClosings`) is not rewritten. Nor
are the mutual groups of phase 2, which are mostly such walks. Results that go through
an operator again on the way (`Left e -> Left (f e)`), and a wrapper in a wrapper
(`Right (as, bs)`), are not covered.

## Pipeline position

TRMC goes after "Arity raise (after early inline)" and before "CAF
memoization" and "RC annotate":

- **After ConstFold, PushCon, SpecClosure, SpecConstCon and Early
  inline**, so it sees the specialised clones, such as the 33 copies of
  `Data.Vect.map`. It also means no later pass folds a hole cell into
  a static constant.
- **Before RC annotate**, so RC places every dup/drop for `res`, `last`
  and the new cells. Reuse can then offer the dying input cell to the
  new `RCon`, which makes `map`-like functions work in place.
- **Before Loop conversion**, which runs after RC and turns
  `call f# ... res c` into an `RLoopContinue`.

A `notrmc` directive disables the pass, like every other stage.

## Cost and risk

- **Code size:** each rewritten function exists twice, as `f` and
  `f#`. That is 364 functions in idris2-lsp. Later passes can shrink
  `f` again: LateInline splices it, DeadCode drops an unused `f#`.
  Check idris2-lsp's build time and C size with `--timing 3`.
- **Per-element work:** one loop iteration plus one store, instead of a
  C call, a return and a frame. It should be faster as well as safe; verify with a benchmark.
- **Evaluation order:** see eligibility 4.
- **`f#`'s result is not struct-returnable** (`res` is a parameter).
  `f` may lose struct return where its recursive tails used to be
  constructors. Measure; the stack-safety gain dominates.

## Plan

1. **Phase 1 (this document):** self recursion, one recursive field,
   one field index per function; `RFill`; the `notrmc` directive.
   - `Test113DeepRecursion/Trmc.idr` covers `mergeBy`, `map`, `zipWith`,
     count-up-to builders, a `Link`/`End` chain, and a `filter` that
     mixes self tail calls with `::` sites, each at 1M elements, under
     valgrind.
   - Re-measure with the `scratchpad` `trmc` tool (sites left), the
     `sort` benchmark against Chez, and idris2-lsp's `--timing 3`.
2. **Phase 2 (done):** mutual recursion. See "Phase 2 design" below.
3. **Phase 3 (done):** differing field indexes and multi-field
   sites (rewrite the last-evaluated call).
4. **Phase 4 (done):** a raw hole address instead of an owned `last`; see
   "Phase 4 results". Also constructor contexts (Koka's `ctx`) for
   difference lists, representing `zs . (y ::)` as `(res, last)`: done
   by `Compiler.RC2.Opts.ClosureCtx` (`closure-accumulator.md`).
5. **Phase 5 (done):** a hole in a cell the tail constructor holds, and pure
   work after the recursive call; see "Phase 5".

## Phase 2 design: mutual recursion (2026-09-27)

### Shapes

Measured on idris2-lsp built with `--directive nomutualloop`, so that
MutualLoop has not merged anything yet. Take the tail constructors
whose last-evaluated field is a call to another function. In 65 of
them, the callee reaches back to the caller through tail calls and such
fields alone. Only these can become loops. They come in two kinds:

- **A function and its `case block` helper (19 `::` sites and a few
  others).** `buildDoLets`, `collectDefs`, `mergeStrLit`,
  `compressLefts`, `words`, `getOpts`, ... The helper builds
  `x :: f xs`, and `f` tail-calls the helper. The recursion is as deep
  as the list is long, so these can overflow the stack today.
- **A term traversal and a specialised `Maybe` `map` (38 sites).** For
  example, `substEnv`'s `CConCase` ends in `map (substEnv ..) mDef`,
  and that clone of `map` builds `Just (substEnv .. x)`. The recursion
  is only as deep as the term, but the rewrite handles it the same way.

The other 90 mutual sites cannot become loops. Their last-evaluated
call reaches back only through a non-tail call: `substEnv`'s `CApp`
ends in a `mapAppend` clone that calls `substEnv` for each head.

### Rewrite

Phases 1 and 3 treat "the function" as the only target of a site.
Phase 2 makes it a set, a *group*:

1. **Edges.** For every eligible function (a `RCFun` returning
   `RBoxed`, with parameters), collect:
   - its tail calls;
   - the callee of each hole candidate. That is the last-evaluated
     call bound to a field of a tail `RCon`, used once, with no
     unreorderable `let` after it: phase 3's rules, with any callee
     allowed.

   Only edges between eligible functions count.
2. **Groups.** A group is a strongly connected component of that graph
   (`MutualLoop.tarjanSCCs`) with at least one site. A one-member group
   is exactly the phase 1 and 3 case.
3. **Accumulators.** Every member `m` gets `m#`. Its parameters are
   `m`'s own plus `res` and `last`. Every member takes the same extra parameters,
   including a member with no site of its own (`f` in the helper
   pattern), because the chain passes through it.
4. **Bodies.** A member's `m#` body is `m` with each tail rewritten as
   in phase 1, where "`f`" now means any member:
   - a site calling member `g`:
     `let c = C [.., NULL, ..]; let h = hole c.k; fill last = c; call g# as' res h`;
   - a tail call to member `g`: `call g# as' res last`;
   - any other tail: fill `last` with it and return `res`.
5. **Entries.** Each `m` keeps its name and signature, and its body is
   `call m# as [__] #0`, as in phase 1.

The `m#` functions now tail-call each other and nothing else in the
group. MutualLoop runs after RC. It merges them into one function, as
it does any mutual tail recursion, and Loop turns that into one loop.
`res` and `last` are ordinary parameters to MutualLoop's slot sharing, and
`last`, a native `Int` of every member, gets a slot of its own class.

### Why a group, not per-function rewriting

Rewriting `f` alone cannot help the helper pattern. `f`'s site calls
`g`, and `g` has no site that calls itself. Each accumulator must
continue into the *callee's* accumulator, so the whole cycle needs
accumulators at once.

### Costs and risks

- **Code size.** Every member is duplicated, including the 19 `Maybe`
  `map` clones. LateInline and DeadCode shrink what ends up unused, as
  in phase 1.
- **MutualLoop groups grow.** A merged `m#` group has one alternative
  per member. The entries are not part of it: each calls into one `m#`
  once.
- **Order of evaluation.** Unchanged from phase 1, eligibility 4, per
  site.
- **Members that already tail-call each other.** Their entries remain
  such a group, and MutualLoop merges them as before. The `m#` versions
  form a second, separate group.

### Test

`Test113DeepRecursion/TrmcMutual.idr` covers two cases, at a million elements each:
- a function and a helper that builds `x :: f xs` (the helper
  pattern);
- a chain through a second type, `Node Int Opt`, where `mapOpt` fills
  the recursive field of `One`, `Two` or `Three` at index 0, 1 or 2.
  With `mapE`'s own hole at field 1, the group's holes use indexes 0 to 2.

Both helpers are larger than Inline's threshold. A small helper is
inlined into its caller before this pass, and the pair becomes plain
self recursion. The same happens to `Maybe`'s own `map`: inlined, it
leaves a `case` inside the field, which no phase handles.

The expected output comes from Chez. The test must run clean under
valgrind, and overflow the C stack with `--directive notrmc`.

## Phase 1 results (2026-09-26)

**Correctness.** `Test113DeepRecursion/Trmc.idr` builds lists and a `Link`/`End` chain of
a million elements through `map`, `filter`, `zipWith` and
count-up-to builders, and runs clean under valgrind. With
`--directive notrmc` the same test overflows the C stack.
`Data.List.mergeBy` also merges two 1M lists now; before this pass it
crashed at 100k.

**idris2-lsp** (static counts from the final RCExp, using the same
measurement as `TODO.md`):

| Remaining sites | before | after |
|---|---|---|
| `::`, one recursive field, self | 247 | 10 |
| other constructor, one recursive field, self | 314 | 211 |
| mutual (phase 2) | 87 | 84 |
| two or more recursive fields (phase 3) | 151 | 133 |

- 59 `rc2_trmc_*` functions survive to the final program. The rest were
  spliced into their entry by LateInline or dropped as dead.
- 202 of the 211 remaining one-field sites on other constructors are
  in functions whose sites build several different constructors (`Bind`
  and `App` in one term traversal). Their holes sit at different field
  indexes, which phase 1 declines; that is phase 3.
- `rcexpr-lint` finds no anomalies in the dump.

**Build time.** The pass itself takes 0.1s on idris2-lsp. The
following stages together grow by about 0.3s (RC annotate +0.15s,
DeadCode +0.07s, ...).

**Speed.** A loop that maps, filters and sums a 50k-element list 200
times runs in 3.19s instead of 3.47s (-8%). Peak RSS falls from
10.0 MB to 6.7 MB, because the recursion no longer uses the stack.

**Still crashing at 1M elements** (`KNOWN-BUGS.md`): `sort`, because of
`splitRec`'s closure accumulator (phase 4 / `TODO.md`). `[1 .. n]` also
crashed, in the runtime's recursive teardown; that is fixed separately.

## Phase 3 results (2026-09-27)

**Correctness.** `Test113DeepRecursion/TrmcHoles.idr` covers:
- a million-long chain alternating `A Int Alt` and `B Alt Int` (holes
  at fields 1 and 0);
- a map over a million-deep right spine of a tree, with the left
  subtree an ordinary call;
- the same map over a small balanced tree.

Its output matches Chez's, and it is clean under valgrind. With
`--directive notrmc` it overflows the C stack.

**idris2-lsp** (same measurement as phase 1; both columns built from the
same tree, with only `Trmc.idr` differing):

| | phase 1 only | with phase 3 |
|---|---|---|
| functions with a remaining site | 108 | 94 |
| of which self recursion only | 50 | 15 |
| sites, one recursive field | 305 | 130 |
| sites, two or more recursive fields | 133 | 52 |
| sites whose fields call only `f` itself | 329 | 27 |
| sites with a field calling a function that calls `f` back | 109 | 155 |
| `rc2_trmc_*` functions in the final program | 59 | 97 |

- The self sites left are ineligible. For example, `addLocs` reads
  the recursive result again to build the head.
- The rest involve mutual recursion (phase 2). 46 sites moved from
  the self to the mutual row. `substEnv`'s `CApp` is one: its
  last-evaluated field maps over the argument list through a
  specialised `mapAppend` that calls `substEnv` back, so phase 3 cannot
  make the self call the hole. Why the measurement counted it as self
  recursion before phase 3 was not tracked down.
- `rcexpr-lint` finds no anomalies. The pass still takes 0.12s.

## Phase 2 results (2026-09-27)

**Correctness.** `Test113DeepRecursion/TrmcMutual.idr` matches Chez's output and runs
clean under valgrind. With `--directive notrmc` it overflows the C
stack. In its dump, both pairs end up as one MutualLoop loop that
dispatches on the member tag.

**idris2-lsp** (same measurement as phases 1 and 3):

| | phase 3 | with phase 2 |
|---|---|---|
| functions with a remaining site | 94 | 57 |
| sites | 182 | 104 |
| sites with a field calling a function that calls `f` back | 155 | 77 |
| `rc2_trmc_*` functions in the final program | 97 | 100 |

The design predicted 65 of the mutual sites; 78 went. `rcexpr-lint`
finds no anomalies.

**Build time.** The pass went from 0.12s to 0.51s on idris2-lsp:

| Stage | Time |
|---|---|
| sites | 0.13s |
| call graph | 0.10s |
| SCCs | 0.13s |
| groups | 0.04s |
| rewrite | 0.02s |

The graph and SCC stages are new; finding sites now considers calls to
any function, not only to `f`. A first version fed every function to
Tarjan and took 0.60s. The graph now leaves out self edges and
functions without an edge to another function, since a one-member
group needs no SCC.

## Phase 4 results (2026-12-27)

**A raw hole address instead of an owned `last`** ("The hole is an address").
It saves one `dup` of each new cell and one `drop` of the previous one. Best
of 25 runs of loops that do little but rebuild a list (`x + 1` over
`List Int`), gcc -O2:

| | owned `last` | address |
|---|---|---|
| 1,000 elements, input unique (cells reused) | 0.211s | 0.133s (-37%) |
| 1M elements, input unique | 0.234s | 0.169s (-28%) |
| 1,000 elements, input shared (cells allocated) | 0.271s | 0.232s (-14%) |

The gain is a fixed cost per element, so it shrinks as the loop does more, or
waits for memory. Phase 4 was first dropped (2026-09-27) on such a loop: a map
and filter over a shared 1M-element list, where deleting the counts by hand
saved 0.3%. The input cells it could not reuse, and the cache misses on them,
hid it.

**A hole under a `case` in a field** (`Node x (case m of .. Just (f
e))`, left by inlining `Maybe`'s `map`) occurs 3 times in idris2-lsp.
Not worth a pass.

## Phase 5: held cells and later work (2026-12-27)

The two conditions above, "A hole in a held cell" and "Work after the
recursive call". `Data.List.intersperse` (`sep :: y :: ..`) and `SnocList`
functions now loop.

**Correctness.** `Test113DeepRecursion/TrmcNested.idr`: holes two and three
cells down, in a cell of another type, and with a call and an `if` after the
recursive call, each a million deep; and functions whose later work prints,
which must keep their order. The output comes from Chez, and with
`--directive notrmc` it overflows the C stack.

**`rc2-norepl`** (compiled with itself; both columns have phase 4):

| | without phase 5 | with phase 5 |
|---|---|---|
| holes taken (`hole` lines) | 949 | 990 |
| C | 82.34 MB | 82.45 MB |
| the pass | 0.58s | 1.01s |

`rcexpr-lint` finds no anomalies. The time goes to `flattenCons` and to the
search for candidates (0.17s to 0.60s), on a busy machine.

## Phase 6: through a wrapper (2026-12-28)

`TrmcWrap` ("Through a wrapper"). Seconds of CPU time, best of 7, with
`--directive notrmcwrap` and without; the depth is the largest list tried (30k, 60k, 80k,
100k, 130k, 170k, 250k, 500k, 1M, 3M) that does not overflow an 8 MB stack.

| | depth before | after | 10 elements | 1,000 elements |
|---|---|---|---|---|
| `Data.List.partition` | 80k | 3M | 0% | -7% |
| `Data.List.span` | 60k | 3M | 0% | -10% |
| `Data.List.splitAt` | 80k | 3M | -10% | -12% |
| `Data.List.unzip` | 30k | 3M | -5% | -11% |
| `Maybe`, by hand | 170k | 3M | +3% | -5% |
| `Either`, by hand | 130k | 3M | -10% | -27% |
| the same, failing at the last element | 130k | 3M | +97% | +73% |

The last row is the price of a failure, 3 to 4 ns per element before it; failing at
the first element costs nothing.

`rc2-norepl`, compiled with itself: no change in time (`prelude`, its own C) and the same
`.ttc`. The executable grows by 0.24%; without `maxClosings` it was 1.5%, and with the
mutual groups too 2.2%.

**Correctness.** `Test113DeepRecursion/TrmcWrapped.idr`, against Chez: `Either`, `Maybe`,
pairs and a type of three constructors a million deep, succeeding and failing, and a
division by zero and an endless loop that a failure skips. With `notrmcwrap` it overflows
the C stack.

## Bugs found

1. **LateInline aliased two parameters onto one caller local.**
   `mergeBy xs xs` passes the same local twice. Once TRMC made
   `mergeBy`'s entry non-recursive, LateInline could splice it, and
   `buildSplice` aliased both parameters onto that one local. The two
   `reuseOffer`s then shared one reservation, and two new cells were
   built in the same storage, so `mergeBy xs xs` returned a truncated
   list. `buildSplice` now binds a fresh local for a parameter whose
   argument also appears later in the same call, as it already did for
   a loop-carried parameter.
2. **`where`-bound sets in `applyTrmc`.** The pass first took 20s on
   idris2-lsp. The set of newtype constructors was bound in `where`,
   so it was rebuilt for every definition (the "`where`-clause trap"
   in `constant-constructor-specialization.md`). Binding it with
   `<- pure` brought the pass down to 0.1s.
3. **Reuse offered a field-less constructor.** Phase 3's tree test
   crashed in `mapT f Leaf = Leaf`, with or without TRMC. Reuse
   offered the scrutinee's cell to the `Leaf` built in that branch, so
   Emit called `idris2rc2_isUnique` on it. But a folded constant holds
   `Leaf` as a tagged pointer (`RCEmptyCon`), not a cell, and reading
   its refcount faulted. A field-less alternative has nothing worth
   reusing, so `Reuse.resolveAlt` no longer offers one.
4. **ConstFold left a `case` over a folded `Nothing`.** Phase 2's test
   failed to compile, with or without TRMC: an undeclared C local in
   `case v of Nothing -> ..`. After Inline, a `case` read the `Nothing`
   field of a pair that ConstFold had folded. The field's local
   resolved to `RCNull`, which the `RConCase` case had no clause for.
   So the `case` kept naming the local, whose `let` was gone from the
   output. Which pass dropped it was not tracked down. A `NULL` scrutinee now selects the alternative of
   `Nil`, `Nothing`, `Z` or `MkUnit`, whichever the `case` has.
