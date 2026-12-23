# Constant-constructor argument specialization

Specializes a callee on an argument that is a compile-time-constant
*constructor* -- in practice an interface dictionary -- turning the
boxed method dispatch inside it into a direct call.

Lives in the lower half of `rc2/src/Compiler/RC2/Opts/SpecClosure.idr`
(`applySpecConstCon`), sharing that module's structural helpers and
pipeline position with its closure-argument sibling. Disable with
`--directive nospecconstcon`. See
`speculative-closure-specialization.md` for the closure half, whose
three-step shape and profitability discipline this deliberately
mirrors.

## The gap it fills

`SpecClosure` specializes a callee on a *closure* argument: a
parameter that gets **applied**. It cannot see the interface-dictionary
case, because there the argument is a record that gets
**destructured**:

```
def Prelude.Types.elemBy  (fun args= ["v10077", "v10078", "v10079"] ret= Boxed)
  case v10077 of                                       -- (1) destructure
    Prelude.Interfaces.MkFoldable [record] args= [_, _, _, _, _, v10085] ->
      let v10087 = apply v10078 [v10079]
      apply v10085 [..., v10087]                       -- (2) boxed dispatch
```

`v10077` is used *only* as a `case` scrutinee, and its callers pass a
dictionary `Compiler.RC2.Opts.ConstFold` has already folded to a single
`RCConstCon` whose fields are `RCConstPartial`s. Everything needed to
resolve the dispatch is therefore known at compile time -- it just
never reaches the callee's own body.

## Why nothing new is needed downstream

Getting the constant to the body **is** the whole rewrite. The existing
chain finishes the job on its own:

1. `ConstFold`'s `RConCase` scrutinee resolution folds the `case` away
   against the known `RCConstCon` and binds each alt field to the
   corresponding constant (`insertConArgs`).
2. Each method field is then an `RCConstPartial`, so `ConstFold`'s
   `RApp` case rewrites `apply` into a direct `RAppName` call (or an
   `RUnderApp` when under-applied). See `const-closure-fold.md`.
3. `Inline`/`LateInline`/`DualABI` can then see through the now-named
   call, which they never could through an `RApp`.

That is why there is no `rewriteApply` analogue here, unlike the
closure half: substitution plus the existing fold is the entire
transformation.

## The three steps

1. **Candidate detection.** For each call site `call g [..., c, ...]`
   where `c` is an `RCConstCon`, and `g`'s parameter at that position
   is used *nowhere* except as an `RConCase` scrutinee, as a
   passthrough of itself at the same argument position of `g`'s own
   recursive call, or as a *forwarding site* (handed to a parameter of
   another call; see "Transitive specialisation" below), with at least
   one scrutinee or forwarding site, record the triple
   `(g, argPos, c)`. `constParamUses` is the gate -- modelled on
   the closure half's `paramUses`, with `apply` swapped
   for "scrutinee of an `RConCase`" and sharing its
   `selfPassthroughOccurrences` and `forwardSites` verbatim. Because `ConstFold` has
   already run to a fixpoint over the whole program by this point, a
   constant argument is spelled out right at the call site and never
   still behind an `RLet`, so unlike the closure half there is no
   `Bound` environment to thread.

   **The self-passthrough allowance needs no machinery of its own**,
   which is why it is worth stating explicitly. A recursive `go`
   carrying its dictionary along on every step is the shape a real
   interface dictionary almost always has, and refusing it was
   rejecting most of the opportunity. Allowing it just works: the
   seeded fold substitutes the constant into the recursive call too,
   leaving it calling the *generic* callee with the constant spelled
   out, and step 3's whole-program redirect sweep runs over the clones
   as well as the originals -- so that call matches this very key's own
   redirect entry and becomes a call to the clone itself, argument
   dropped. The recursion specializes all the way down for free.

2. **Speculative clone + re-fold**, memoized per distinct triple.
   Clone `g` with the parameter dropped from the signature and its id
   seeded into the fold's own `Env` -- `ConstFold.foldConstDefWith`,
   added for exactly this.

3. **Profitability gate.** Keep the clone only if it holds strictly
   fewer `RApp` nodes than the original. After substitution the
   specialized parameter has disappeared entirely, so this is the
   honest structural question: did this remove the dispatch it was
   built to remove? Otherwise discard, and every call site keeps
   calling the generic `g`. The one exception is the pure forwarder
   of the next section, which is judged by what it reaches.

Pipeline position: straight after `applySpecClosure`, so it consumes
that pass's own clones (a clone is an ordinary `MkRCFun` by then), and
strictly before `insertMemoize`/Phase 2, so its own clones are likewise
ordinary by the time those see them.

## Transitive specialisation

A dictionary is very often not scrutinised by the function that receives
it but handed on (`f c x = g c x`, `g` does the `case`). The strict gate
refused all of those. The extension mirrors the closure half's
"Transitive specialisation" (`speculative-closure-specialization.md`):

- **Forwarding sites as a third kind of use.** `forwardSites` lists the
  saturated `RAppName` argument positions where the parameter is passed
  on (the self passthrough at the same position excluded). A parameter
  whose every other use is a forwarding site is eligible, and a
  scrutinee count of 0 is fine when there is at least one forward. A
  stored or escaping use still makes it ineligible.
- **A work list, not a one-shot per key.** Each built clone's `needs`
  (`constNeeds`) are read off the *folded* body: every call that spells
  the same constant at a parameter position, i.e. the keys
  `(callee', pos', same constant)`. `buildConstAll` queues them; the
  `seen` set memoises every attempt, failures included, so each key is
  built once and the loop terminates. The keys stay
  `(callee, argPos, constant)`.
- **Acceptance (`acceptConst`).** The greatest closed subset: a clone is
  kept if it is profitable on its own (`own`: fewer `RApp` nodes; its
  forwarded calls then merely stay calls to the generic callee, which
  is correct), or if it is a pure forwarder all of whose needs are
  accepted. Forwarders are first cut down to those that reach a
  profitable clone (a least fixpoint), so a cycle of forwarders none of
  which does any work cannot justify itself; then anything whose need
  is not accepted is dropped, like the closure half's `acceptClosed`.
- **No new rewrite for the forwarded calls.** The seeded fold already
  substitutes the constant into the forwarding call, and the one
  whole-program `redirectConstCallSites` sweep, which covers the clones
  as well as the originals, turns it into a call to the next clone. This
  is the same mechanism as the self passthrough.

`rc2/tests/Test128SpecConstConFwd/` covers a two-link forwarding chain
(`chain2 -> chain1 -> classify`), a recursive pure forwarder
(`countAll -> countOne`) and a function that stores its dictionary
(`stash`) and must stay generic; its `check.sh` asserts that the
forwarders' clones exist and contain neither a boxed dispatch nor a
call to the generic chain.

## The `where`-clause trap that got this reverted once

This pass was designed, implemented, measured and **rejected** on
2026-09-24, recorded in `TODO.md` as costing 103 seconds of a
whole-`idris2-lsp` build for 193 fewer dispatches. It was re-measured
the same day and the rejection was wrong. The cost was not the pass.

`goKeys` looked up each key's callee in a `defOf : SortedMap Name
RCDef`, written as a `where` clause:

```idris
  where
    defOf : SortedMap Name RCDef
    defOf = SortedMap.fromList defs        -- looks like a constant
```

A `where` definition is lambda-lifted into a function of whatever
enclosing pattern variables it mentions, so this is really `defOf
defs` -- **re-evaluated at every single use**. `goKeys` uses it once
per key, so ~1,600 keys meant ~1,600 rebuilds of a 38k-entry map.
Binding it once in the function body and threading it into `goKeys` as
a parameter (which `applySpecClosure`'s own `goKeys` already did):

| | before | after |
|---|---|---|
| `goKeys` | 102.9s | **0.010s** |
| whole `idris2-lsp` build | 131s | 27.7s |

The attribution was done by ablation, gating each phase behind a
throwaway directive and subtracting consecutive whole-build times.
Worth recording because two plausible suspects were measured **innocent**
before the real one was found, and the first investigation had named
one of them:

| phase | cost |
|---|---|
| build the `(Name, Nat, RCLocal)` key set -- deep constant trees as `SortedMap` keys | 0.044s |
| rebuild the CAF table | 0.001s |
| `goKeys` | **102.9s** |
| rewrite every call site, deep `RCLocal` `==` per entry | 0.085s |

The decisive step was counting nodes: all 1,598 keys' bodies came to
**23,911 nodes total**, and walking them took 104 seconds. At 4.3ms per
node the walk obviously was not the work, which left only the one
`lookup` beside it.

**If you add a `where`-bound collection to a pass, check how many times
it is referenced.** Once, handed onward as a parameter, is safe; once
per element of anything is not.

## Measured

Whole `idris2-lsp` build, against the same build with
`--directive nospecconstcon`:

| | off | on |
|---|---|---|
| `apply` nodes | 11,384 | **11,182** (-202) |
| definitions after `DeadCode` | 26,387 | **25,978** (-409) |
| successful constructor reuses (`reuse=`) | 21,829 | **22,195** (+366) |
| native `RLet`s | 3,349 | 3,422 (+73) |
| IR lines | 732,238 | 735,646 (+0.5%) |
| `dup` / `drop` | 93,645 / 77,223 | 94,165 / 77,813 (+0.6%) |
| compile time (median of 3) | 27.49s | 28.59s (+4.0%) |

The definition count *falls* despite the clones: `DeadCode` prunes more
newly-callerless originals than the profitability gate keeps clones.

Runtime, median of 5, each benchmark A/B'd against itself with
`--directive nospecconstcon`:

| | off | on | |
|---|---|---|---|
| `rc2/tests/bench/BenchSpecConstCon.idr` | 0.48s | **0.37s** | ~23% faster |
| `rc2/tests/bench/BenchSpecConstConRec.idr` | 0.49s | **0.40s** | ~18% faster |

`idris2rc2_applyClosure` call sites in each one's generated C go 4 to
0. The two cover the gate's two halves: the first reaches a
non-recursive callee, the second threads the dictionary through its
own recursion.

**The whole-program IR counts understate this.** Nine fewer `apply`
nodes is what the self-passthrough allowance is worth *statically* on
`idris2-lsp`, but a dictionary-threading recursion is a loop: the
dispatch it removes is paid once per iteration, not once per node.
`BenchSpecConstConRec` is the honest measure of that shape, and the
shape is the common one in ordinary Idris code.

## Measured after the transitive extension

Historical: the key and clone counts in this table came from counters the
pass no longer carries (see the note after "Why the pre-extension yield
was only ~1.8%"); only the final-IR and wall-clock rows can be
re-measured from the current output.

Whole `idris2-lsp` build (32,600 definitions entering the pass), against
the same build with `--directive nospecconstcon` (final-`RCExp` dump,
`--directive dumprcexpr`):

| | before the extension (earlier measurement) | after | `nospecconstcon` |
|---|---|---|---|
| distinct keys with a call site of their own | 2,113 | 2,113 | - |
| keys reached only by forwarding | - | 483 | - |
| keys past the use gate | 1,030 | 2,075 (of 2,596 attempted) | - |
| clones built | not measured | 1,752 | - |
| clones kept | 858 | **1,429** (394 pure forwarders) | 0 |
| final `RCExp` definitions | not measured | 17,934 | 18,871 |
| final `RCExp` lines | not measured | 666,813 (+1.2%) | 659,209 |
| `apply` nodes in the final dump | not measured | 2,924 | 3,575 |
| whole build, wall clock | not measured | 52.1s | 52.0s |

The 521 keys that still fail the gate: 122 forward mixed with a store or
escape, 320 stored only, 79 other escape. Growth is within the 4% budget
that was set for adding a bound, so none was added (no cap on
forwarding depth or total clones).

Runtime, median of 5, against `--directive nospecconstcon`:
`BenchSpecConstConRec` 0.072s to 0.044s; `BenchSpecConstCon` and
`BenchConstClosureApply` 0.044s both ways. Those two are at the process
floor, so they say nothing in either direction. The pre-extension
runtime numbers above are unchanged.

## Why the pre-extension yield was only ~1.8%

Historical: measured before the transitive extension above. Both
reasons were inherent to the strict gate, not bugs. On `idris2-lsp`, of
1,598 distinct keys:

- **903 (57%) fail the scrutinee-only gate** -- the dictionary is
  passed on to some *other* callee, not just scrutinised and carried
  through its own recursion. Resolving those needs interprocedural
  specialization (propagating the constant down a call chain), which
  is a different and much larger feature.
- **117 more fail the profitability gate** -- 695 keys pass the first
  gate and 578 clones are kept. The discarded ones folded the `case`
  away but left the dispatch somewhere the fold could not reach.

Of the 578 clones the pass keeps, 73 survive to the final IR. That is
not 505 wasted: a clone with exactly one caller is precisely what
`LateInline` splices away, which is better than the call it replaced.

These counts came from counters the pass used to carry; they were
removed once the investigation concluded (see the git log of
`SpecClosure.idr`), so re-deriving them needs a temporary patch.

## Captured in a partial application

A dictionary that is used again after a `>>=` is captured by the lifted
continuation: `Data.IORef.modifyIORef`, `newIORef`, `Network.Socket.close`
and every other `HasIO io =>` function of the libraries have the shape

```
case v3980 of  CONS [_, liftIO] -> ...
partial Data.IORef.{modifyIORef:2} missing= 1 [v3980, v3981, v3982]
```

The capture used to count as a stored use, so the gate refused them all and
each call went through the dictionary's `>>=` and `liftIO` with `apply`.
A lifted lambda takes its captured values as its first parameters, so a
capture at position `q` of `partial g ...` is a *forwarding site* to `g`'s
parameter `q`, like an argument of a call:

- `underAppSites` lists the captures; `constForwardSites` is
  `forwardSites` plus them. The closure half keeps `forwardSites`: its
  redirect does not rewrite partial applications.
- `collectConstOpportunities` and `constNeeds` read `RUnderApp` as well
  as `RAppName`, so a constant captured by a partial application is a key
  of its own and the continuation is cloned.
- `redirectConstCallSites` rewrites `RUnderApp g missing args` to the clone
  with the argument at `q` dropped; `missing` stays, since the clone has
  one parameter fewer and so does the application.

On `TestAsyncHTTPServer` the 26 calls of `modifyIORef` and the 11 of
`newIORef` with the constant `HasIO IO` dictionary all go to clones.
`rc2/tests/Test131SpecConstConCapture/` is the regression test.

Measured on `libs/web/bench/bench.sh` (2026-10-23): no change outside noise (`GET /hello`, one connection, one thread: 11 600 before, 11 340 after). The dispatch it removes is not where the Task server spends its time.

## Iteration

This half runs after the closure half in every round of
`applySpecRounds`, repeated until a round keeps no new clone; a kept
clone's body can now expose a new constant argument, and a closure clone
an new dictionary. Mechanics, the `idris2-lsp` convergence table (constant-
constructor clones kept per round: 1429, 163, 13, 1, 0) and the reasoning
behind the cap of 8 rounds are in `speculative-closure-specialization.md`,
"Iteration".

## Open

- **Multiple specialized parameters** (a function taking two
  dictionaries) -- measured: 153 call sites on `idris2-lsp` still pass
  two or more known dictionaries, but a joint clone over the final
  bodies succeeds for none of them, so it is not worth implementing
  (details at the end of `speculative-closure-specialization.md`).
- **Dictionaries that are stored or escape** -- (before captures in partial applications were forwarding sites, `Captured in a partial application` above) 320 stored-only, 79
  other escape and 122 forward-mixed-with-store keys on `idris2-lsp`
  still stay generic. Resolving them needs a different analysis, not a
  relaxation of the gate.

## Files

- `rc2/src/Compiler/RC2/Opts/SpecClosure.idr` -- `applySpecConstCon` and its
  own section, below the closure half.
- `rc2/src/Compiler/RC2/Opts/ConstFold.idr` -- `foldConstDefWith`, the
  seeded fold entry point this pass needs.
- `rc2/src/Compiler/RC2/RC2.idr` -- pipeline position, `nospecconstcon`
  as a `Stage` constructor (`Stage.idr`).
- `rc2/tests/Test87SpecConstCon/` -- correctness, plus `verify.sh`'s own
  assertion that clones are kept and no boxed dispatch survives.
- `rc2/tests/Test131SpecConstConCapture/` -- a dictionary captured by a
  continuation.
- `rc2/tests/bench/BenchSpecConstCon.idr`,
  `rc2/tests/bench/BenchSpecConstConRec.idr` -- the two runtime A/Bs above,
  one per half of the gate.

## Tried before lambda lifting, not kept (2026-09-29)

A version on the named case trees, before lifting, was built and
measured on idris2-lsp: clone a callee per constant dictionary (a CAF
whose value is a constructor of closed fields), fold the `case` on it,
and beta-reduce each call of a method lambda. It kept 75 clones, but
the program got worse: 1,031 more definitions, 43 more closures built,
41 more `apply`s, 594 fewer struct returns. Run before this pass
instead of in place of it, it saved 3 `apply`s for 232 more definitions.

The case trees have no counterpart of `RCConstCon`/`RCConstPartial`: a
dictionary can't be one shared static value there. Every copy of a
method lambda is lifted separately and built as a closure where it is
not applied at once, and a dictionary reached through another one (a
superclass field) is not a constant until `ConstFold` has run. That is
why this pass stays on RCExp, after `ConstFold`.
