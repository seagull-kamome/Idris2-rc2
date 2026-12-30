# Upstream's tail-recursive list functions, replaced (`Compiler.RC2.Opts.ListDivert`)

Off by default; `--directive listdivert` (or `%cg rc2 listdivert` in the program) turns it on.
Whole-program compiles only.

## The problem

`Prelude.Types` rewrites the list functions that recurse under a `::` into tail-recursive
ones, with `%transform` rules, for the backends whose stack a long list would overflow:

| source | at run time | passes | cells |
|---|---|---|---|
| `xs ++ ys` | `tailRecAppend`: `reverseOnto ys (reverse xs)` | 2 over `xs` | 2n, n of them an intermediate list |
| `map f xs` | `mapTR`: `mapAppend [<] f xs`, then `<>>` | 2 | 2n |
| `filter p xs` | `filterTR`: `filterAppend` then `<>>` | 2 | 2k |
| `mapMaybe f xs` | `mapMaybeTR` | 2 | 2k |

rc2 has `Compiler.RC2.Opts.Trmc` (`trmc.md`): the naive `x :: f xs` is one loop that fills the
hole of each cell, n cells, constant stack. Under rc2 the upstream rules only double the
allocation and the `teardown` of every `++`, `map`, `filter` and `mapMaybe`. In the case
trees of `rc2-norepl` the `++` shape appears 815 times, `mapAppend` 2,086, `mapMaybeAppend`
185, `filterAppend` 132.

## The pass

`applyListDivert`, on the named case trees right after `applyLazyCaf` and before
`InlineCExp` (`Compiler.RC2.RC2`): every call of an upstream helper becomes a call of a
definition of rc2's own, added to the program when used,

- `tailRecAppend xs ys`, and the shapes the inliner leaves of it (`reverseOnto ys
  (reverseOnto [] xs)`, `reverseOnto ys (reverse xs)`), to `rc2_append xs ys`;
- `mapAppend [<] f xs` (`mapTR` is `%inline`, so this is what the frontend leaves) to
  `rc2_map f xs`, and `filterAppend`/`mapMaybeAppend` with `[<]` to `rc2_filter`/`rc2_mapMaybe`.

The four definitions are the naive ones, in the shape TRMC takes (the recursive call the last
field of the `::`; `filter` and `mapMaybe` mix a plain tail call in, which TRMC's phase 1
covers). A `Bool` alternative is a `B8` constant, as upstream's `Compiler.Opts.Constructor`
makes enum constructors. `SnocList`'s own rules are left alone: a snoc list is built reversed
by nature. `length` is left alone too (`lengthPlus` allocates nothing).

Only a whole-program compile runs the pass: the added definitions are one per program,
and a per-module compile would add a copy to each module.

## Measured

Off by default, because the gain depends on the program: the compiler's own `prelude`
build, all short lists, is unchanged in instructions (27.97 G off, 28.00 G on: +0.09%) and in time, and
its executable grows 5.5% (the per-call-site clones of `map` are TRMC loops, 225 of them
at 49 lines against 197 `mapAppend` clones at 23); a list-heavy program gains about a
quarter of its time:

| | before | after |
|---|---|---|
| `BenchListAppend` (two 500k lists appended, 40 times) | 6.80 s | 5.18 s (-24%) |
| `BenchListChurn` (map, filter, sum of 300k, 50 times) | 2.35 s | 1.82 s (-23%) |

`Test178ListDivert`: `++`, `map`, `filter` and `mapMaybe` leave no upstream helper in the
IR and TRMC fills the holes under `listdivert`; the output is the same as without it and under RefC.

`verify.sh --directive listdivert` runs the suite with the pass on. Every output matches;
two checks that count IR nodes against a variant their `check.sh` builds without the
global directive (`Test112Numeric`'s comparison-merge counts, `Test13NativeArgChain`'s
`noboolfield` counts) report a difference there, as any global directive that changes the
list code would make them.

## Fusion (`--directive listfuse`)

With `listfuse` (which also turns `listdivert` on) the same pass makes one loop of a chain of
the diverted calls. A call `rc2_map f (rc2_filter p xs)` made a list that `map` read next; now
one function, `rc2_fuse_fm`, takes `f`, `p` and `xs` and does both per element, and TRMC turns
it into one loop that allocates only the result.

- **What is fused.** A chain of `map`, `filter` and `mapMaybe` calls, up to six, each the
  last argument (the list) of the next; and `xs ++ ys` whose `xs` is such a chain, where the
  loop ends in `ys` instead of `[]` (`rc2_fuse_mf_t`). A chain of one with no `++` is left as
  it is. The name spells the stages, first applied first (`m` map, `f` filter, `j` mapMaybe),
  and `_t` an end list. The definition is made once per shape and per program; a stage
  function stays a parameter, so `SpecClosure` still specialises it for a constant closure.
- **Where.** Bottom-up in the call rewriting that makes the diverted calls, so an inner chain is
  fused before the one that reads it, and an inner chain that has an end list is not extended
  (`map f (xs ++ ys)` is not `map f xs ++ map f ys`).
- **Consumers.** `foldl`, `foldr` and `length` (`lengthPlus`) of a chain are one loop too
  (`rc2_foldl_mf`, `rc2_foldr_m`, `rc2_length_f`): the stages, the consumer's own parameters
  (`g` and the accumulator, `z`, or the count) and the list. `foldl` and `length` are tail
  calls, so the loop never builds the list at all; `foldr` keeps the call it had, which makes
  the result. `sum` and the like are `foldl` once `Foldable` is specialised.
- **`foldMap`** of a chain is a call of `rc2_foldMap_<stages>`, which is upstream's own
  definition (`foldl (\acc, elem => (<+>) acc (f elem)) neutral`, the monoid a record of the
  two) with the `foldl` over the chain made one loop. It takes the stage functions, the monoid,
  `f` and the list. A small caller usually has `foldMap` inlined into a `foldl` already, and
  that is fused as one; this is the case where it was not (23 uses in the compiler).
- **Twice.** Inlining makes the shapes `length (filter p xs)` and `sum (map f xs)` have: a
  function's list argument becomes a `let` the body reads once (`let l = chain in
  lengthPlus [0, l]`). So the pass runs a second time after `InlineCExp`, and treats a `let`
  that only its body's last argument reads as the call's argument; the second run adds no
  definition the first made.
- **A fold over `++`.** `foldl`, `foldr`, `length` or `foldMap` of `xs ++ ys` (up to four lists,
  each a chain or not) folds `xs` and goes on into `ys` with what it made, so the list `++` makes is
  never built. `foldr` goes the other way round (the fold of `ys` is the start of the fold of
  `xs`), so its function still runs on the last element first. The function that does the split
  is small and inlined; what is left is a call of each list's loop (`rc2_foldl_` for a list that is
  no chain).
- **Walkers.** A function of the program, under any name, whose body takes one of its parameters
  apart as a list (`case p of [] => onNil; x :: rest => onCons`) and passes `rest` on only once,
  to a call of itself at the same position, can be fed by a chain: `rc2_thru_<f>_<stages>` is
  its own definition with each element first through the stages. An element a stage drops goes
  on to the rest with every other argument as it was, which is what the function would have done
  with that element not in the list; a kept one is its `x`. This holds whatever the function does
  with `x` and its other parameters (an accumulator, a result built with `::`, a counter), as long
  as the rest of the list is read only by that one call: a function that reads `rest` twice would
  run the stages twice, and is left alone. Not one of the functions this pass adds.

  The generated name uses `dumpName f` to identify the walker.
  In `Test181ListWalker` two implementations of `walk` display as `Main.walk`.
  Both take a single `map` stage, so the stage suffix alone cannot distinguish
  their copies.

  The call the rest goes to need not be of the function itself: it may be of another walker, at
  that walker's list (`intersperse sep (x :: xs) = x :: mergeReplicate sep xs`, or two functions that
  pass the rest to each other). The walkers are the least set closed under that, and a chain fed
  to one feeds the copies of every walker its rest reaches, for the same stages.
- **`zipWith`.** Upstream's `zipWith` is naive, but its case tree tests `xs` and then `ys` through
  default branches, so it is no walker. The pass replaces its calls by `rc2_zipWith`, which tests
  them in the same order with one `case` each, and is a walker of its first list (`zip` is a
  `zipWith`). A chain fed to the second list is not fused.
- **Intermediate lists are never shared.** A chain is only a call nested directly in the
  argument of the next, or a `let` whose one reader is that argument, so the intermediate list
  has no other reader.

### What becomes what

Written as source, with the rewritten expression on the right. `xs` is any list expression that is
not itself a chain. In the NamedCExp the calls are `rc2_map f xs` and so on; the fused loop is a
call of a definition added to the program, named after its stages, first applied first
(`m` map, `f` filter, `j` mapMaybe), with `_t` when the loop ends in a list.

**Chains of `map`, `filter`, `mapMaybe`** (the stage functions, innermost first, then the list):

| before | after |
|---|---|
| `map f (map g xs)` | `rc2_fuse_mm g f xs` |
| `map f (filter p xs)` | `rc2_fuse_fm p f xs` |
| `filter p (map g xs)` | `rc2_fuse_mf g p xs` |
| `filter p (filter q xs)` | `rc2_fuse_ff q p xs` |
| `mapMaybe h (map g xs)` | `rc2_fuse_mj g h xs` |
| `map f (filter p (map g xs))` | `rc2_fuse_mfm g p f xs` |

**A chain followed by `++`** (the loop ends in `ys`; the stage functions, `xs`, then `ys`):

| before | after |
|---|---|
| `map f xs ++ ys` | `rc2_fuse_m_t f xs ys` |
| `map f (filter p xs) ++ ys` | `rc2_fuse_fm_t p f xs ys` |

**A fold or `length` of a chain** (the stage functions, the consumer's parameters, then the list):

| before | after |
|---|---|
| `foldl g z (map f xs)` (`sum (map f xs)`) | `rc2_foldl_m f g z xs` |
| `foldr g z (filter p xs)` | `rc2_foldr_f p g z xs` |
| `length (filter p (map f xs))` (`lengthPlus 0 …`) | `rc2_length_mf f p 0 xs` |
| `foldMap h (map f xs)` | `rc2_foldMap_m f monoid h xs` |

**A fold over `++`** (each list's loop, the result of one the start of the next):

| before | after |
|---|---|
| `sum (map f xs ++ filter p ys)` | `rc2_foldl_f p g (rc2_foldl_m f g z xs) ys` |
| `length (xs ++ ys)` | `rc2_length_ (rc2_length_ 0 xs) ys` |
| `foldr g z (map f xs ++ ys)` | `rc2_foldr_m f g (rc2_foldr_ g z ys) xs` |

**A walker** (any function of that shape; here `sumSq acc [] = acc; sumSq acc (x :: xs) = sumSq (acc + x * x) xs`):

| before | after |
|---|---|
| `sumSq 0 (map f (filter p xs))` | `rc2_thru_Main.sumSq_fm p f 0 xs` |

**A walker reached through another, and `zipWith`:**

| before | after |
|---|---|
| `intersperse sep (map f xs)` | `rc2_thru_Data.List.intersperse_m f sep xs`, whose rest goes to `rc2_thru_Data.List.mergeReplicate_m` |
| `zipWith g (filter p xs) ys` | `rc2_thru_{rc2_zipWith:0}_f p g xs ys` |

**Through a `let`**, which is what inlining leaves: `let l = <chain or call> in <call> [.., l, ..]`
where one argument of the call is `l` and nothing else reads `l` is the call with the chain for
that argument, and then one of the rows above. `length (filter p xs)` in a function
that inlining took apart is `let l = rc2_filter p xs in lengthPlus [0, l]`, and becomes
`rc2_length_f p 0 xs`. The call may sit under further lets that do not read `l` (inlining binds
each argument in its own let): `zip (filter p xs) ys` inlined is
`let l = rc2_filter p xs in let m = ys in rc2_zipWith [g, l, m]`, and becomes
`let m = ys in rc2_thru_{rc2_zipWith:0}_f p g xs m`. The chain is then evaluated after those lets
rather than before, which "Design decision: the order of effects is not kept" below allows.

The loops the rewrite calls are these (`B8 1` is `True`; `f0`, `f1`, ... are the stage functions in
order):

```
rc2_fuse_fm f0 f1 xs        -- map f1 (filter f0 xs)
  = case xs of
      []        => []
      x :: rest => case f0 x of
                     1 => let v1 = f1 x in v1 :: rc2_fuse_fm f0 f1 rest
                     0 => rc2_fuse_fm f0 f1 rest

rc2_fuse_mj f0 f1 xs        -- mapMaybe f1 (map f0 xs)
  = case xs of
      []        => []
      x :: rest => let v0 = f0 x in
                   case f1 v0 of
                     Just w1 => w1 :: rc2_fuse_mj f0 f1 rest
                     Nothing => rc2_fuse_mj f0 f1 rest

rc2_fuse_m_t f0 xs ys       -- map f0 xs ++ ys
  = case xs of
      []        => ys
      x :: rest => f0 x :: rc2_fuse_m_t f0 rest ys

rc2_foldl_m f0 g acc xs     -- foldl g acc (map f0 xs)
  = case xs of
      []        => acc
      x :: rest => rc2_foldl_m f0 g ((g acc) (f0 x)) rest

rc2_foldr_f f0 g z xs       -- foldr g z (filter f0 xs)
  = case xs of
      []        => z
      x :: rest => case f0 x of
                     1 => (g x) (rc2_foldr_f f0 g z rest)
                     0 => rc2_foldr_f f0 g z rest

rc2_length_f f0 n xs        -- length of filter f0 xs, `n` the count so far
  = case xs of
      []        => n
      x :: rest => case f0 x of
                     1 => rc2_length_f f0 (n + 1) rest
                     0 => rc2_length_f f0 n rest
```

A stage that drops the element (`filter` false, `mapMaybe` `Nothing`) goes on to the rest of the
list; one that keeps it passes its result to the next stage; after the last, the element is
emitted (consed, folded in, counted). The recursive call of the `++` and chain loops is the last
field of the `::`, which is what `Compiler.RC2.Opts.Trmc` turns into a loop; `foldl` and `length` are
tail calls, which `Loop` does; `foldr` is as deep as upstream's.

**Left as they are:**

- a chain of one stage, with no `++` and no consumer (`rc2_map f xs`);
- `map f (xs ++ ys)`: the inner chain has an end, and is not extended;
- `(map f xs ++ ys) ++ zs`, and `xs ++ (map f ys)` (nothing to fuse: the second list of a
  `++` is not read by it);
- a chain of more than six stages;
- a list read twice (`let ys = map f xs in (map g ys, filter p ys)`): `ys` has two readers;
- a list that crosses a function the inliner did not take apart (`sum (chain n)` where `chain`
  is a function of its own), since the pass sees a call, not a chain;
- `foldl'`-like functions of their own, `all`, `any`, `elem`: not on the list of consumers;
- a function that reads the rest of its list more than once, or passes it to a function that is
  no walker;
- the second list of `zipWith`;
- a range (`[a .. b]`): `rangeFromTo` takes its `Range` dictionary and works through it, so no
  chain is seen until known dictionaries are resolved;
- a fold of what a general producer builds (`foldMap f (intersperse sep xs)`): the consumer side
  knows only the chains of `map`, `filter` and `mapMaybe`;
- a fold whose list comes out of a dictionary method that is not resolved: `fromList` of
  `Data.SortedMap` folds through a `Foldable` record it was given, and the record is known (a
  `let` of the instance) but the pass does not take a method out of it.

### Design decision: the order of effects is not kept

Fusing changes the order in which the stage functions run: `map f (map g xs)` ran `g` on
every element and then `f` on every element, and the loop runs `g` and `f` on one element
and then on the next. For pure functions that is unobservable. A stage function that calls
`unsafePerformIO`, or `crash`, is taken to be pure by whoever wrote it, and its effects may
come in a different order or, for a filter that drops an element a later stage would have
crashed on, not at all. The pass does not look for them: such a function is written knowing
it may be treated as pure, as it is by every other pass, and the whole stage is opt-in. IO
loops (`traverse_`, `forM_`, `mapM_`) are other functions and are not touched; a list of
`IO` actions is only built by `map`, and running them is later.

In an IO loop that a walker is (`printAll (x :: xs) = do printLn x; printAll xs`), the IO effects
keep their order: the loop's own body is not changed, only where an element goes through the
stages. The stage functions now run between the loop's effects, one element at a time, instead of
all of them before the loop. So `printAll (map boom xs)`, with `boom` crashing on the fifth element,
prints four lines and then crashes, where without fusion it crashes before printing anything; an
action that is run twice runs its stages twice, and one that is never run never runs them. This is
the same decision (a stage function is taken to be pure), and was kept for IO loops too.

### Measured

Survey of the compiler's own NamedCExp (static, 3,350 diverted calls): about 70 chains of
two, 126 `++` whose first argument is `map`, `filter` or `mapMaybe`, and 63 folds
(`foldMap`, `foldr`, `foldl`) that read one directly.

| | `listdivert` | `listfuse` |
|---|---|---|
| `BenchListFuse` (four chains of 500k, two of them consumed by `sum` and `length`, 40 times) | 6.54 s | 5.44 s (-17%) |

The compiler's own `prelude` build (short lists; self-built with the directive, instructions
and executable size): off 27.964 G, 15.68 MB; `listdivert` 27.984 G, 16.56 MB; `listfuse`
27.990 G, 16.56 MB with the consumers (27.979 G, 16.55 MB before them). Fusion neither helps
nor costs there.

`Test180ListFuse`: nine fused shapes, with and without an end list, and a `foldl`, `foldr` and
`length` over a chain, over a list, `[]` and a list a filter empties; the output is the same as
without the directive.
