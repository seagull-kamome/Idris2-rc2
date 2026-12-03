# Parameters that hold NULL: the world and erased values

The world token and an erased value are always C `NULL`
(`doc/world-erased-marks.md`). `Compiler.RC2.NullParams` finds the
parameters that can only ever hold one of them, and `DualABI` gives each
such parameter a native type, so the worker takes no reference count on it.

## The types

`NativeTy` has `TPrim WorldType` (the world) and `TErased`. Both carry no
value, so `Types.tyAlwaysUnboxed` is true and `Types.nullTy` picks them out.
Their C types are pointers to opaque structs, `IDRIS2RC2_World *` and
`IDRIS2RC2_Erased *` (`support/rc2/idris2rc2_datatypes.h`), so the C compiler
keeps them apart from each other and from an `IDRIS2RC2_Value *`.

- Boxing one (`tyMk`) is a `NULL` `IDRIS2RC2_Value *`; unboxing (`tyUnbox`)
  is a typed `NULL` whatever the Boxed value was.
- `nullOfTy` is what a constant `[__]`, `[erased]` or `[world]` reads as where
  a native type is wanted.
- A dump prints them as `Native %World` and `Native Erased`.
  `rcexpr-lint` counts both as always-unboxed (`Leak.unboxedTypeNames`).

## Where the types come from

`NullParams.nullParamTable roots defs` returns, per function, the parameter
ids that are NULL-typed. Two sources:

1. **By type, backward.** A `%foreign` declaration's `CFWorld` slot is the
   world. A parameter passed at such a slot of a `call` (`RAppName`) or a
   partial application (`RUnderApp`) is the world too, and so on through
   named callees until nothing new is found. A variable has one type, so this
   holds for a function that escapes as well (a closure, an export).
2. **By value, forward.** A function is *closed* when every reference to it
   is a call or an `RUnderApp` with a known argument list (not a constant
   closure, an `RDelay`, a dual-ABI worker call, nor a root). For such a
   function, parameter `i` is NULL-typed when every call passes `[world]` or
   `[erased]` at `i`, or a parameter of the caller that is itself NULL-typed;
   an `RUnderApp` must cover `i` (the arguments after its prefix come from
   callers this pass cannot see). The analysis starts from "every parameter is"
   and removes what a site contradicts, so a parameter that is only handed
   round a recursion stays unreported. All world: `TPrim WorldType`;
   otherwise `TErased` (both are NULL).

In both analyses a boxed `let x = p` can carry information about the
parameter through a chain of immutable renames. A loop slot takes its
initial value on entry and a new value at each continue, and a join parameter
takes its value at each jump, so a whole-function alias may cross such a binder
only when every incoming value denotes the same parameter. In an ordinary loop
they do (its slots are the function's parameters, each of one kind, whatever
the continues compute). In a loop that `MutualLoop` merged (`stateLoop`: every
`continue` feeds the first slot a constant, and the body dispatches on it) the
slots are shared by position between the states, and one slot can carry a list
in one state and the world in another (`Test194LoopParamAlias`). `paramAliases`
leaves the ids of such a loop's slots, and of every join parameter, out of its
initial parameter map and out of newly recorded let-renames; every other loop
keeps its aliases. A loop that only looks like a merged one costs an
optimisation, not correctness. On rc2-norepl the choice leaves the output
unchanged; excluding every loop's slots (the first form of this fix) cost
+0.37% of the text and +0.5% of the `dup`/`drop` calls. `Test93ApplyFold`'s
`step` is called from such a merged loop, so its world stays a boxed third
parameter.

Before `paramAliases` followed immutable renames, the analysis stopped
when a world was passed on through such a `let`. The parameter then
stayed `Boxed`, and the `let` was left in the C as a `var_x = var_y;` that
nothing read,
since `Emit` writes `NULL` at a world position. On rc2-norepl, following
the renames takes the `Native %World` mentions in the final IR from 4,494
to 9,495, the `dup`/`drop` calls in the C from 150,840 to 149,406, and the
`let`s used only at a world position from 71 to 9. The functions that get
a worker only for this add 190 KB of C (the object's text is 3 KB larger).

The value of such a `let` may `dup` or drop first: when this analysis runs,
before `DupMerge` moves the `dup` out, a rename is often
`let x = (dup p; p)`, and it names `p` all the same. `Core.TTC`'s
`toBuf (WithData fs a)` passes its world on that way, to `Core.Binary.Prims.tag`
and `toBuf FC`. Until this was seen, its world stayed `Boxed` and a `dup`
of it went with every such call.

Functions merged by `MutualLoop` are left out. `--directive nonullparams`
turns the analysis off.

## What `DualABI` does with it

`applyDualABI` adds the NULL-typed parameters to a function's `eligible`
list, so it gets a worker (native parameters) and a thin wrapper that keeps the
Boxed signature, like any other native parameter.

- The worker's `dup`/`drop`/`free`/`postDrop` on the parameter are removed
  (`stripOwnership`); `RExtPrim`'s `postDrop` is stripped too. Every read of
  the parameter (and of its aliases) becomes the constant `[world]` or
  `[erased]` (`nullReads`), so a later pass sees a constant.
- A `let` that only renames a NULL-typed local is NULL as well, so it becomes
  a native local of the same type and loses its ownership operations
  (`nullAliasTypes`, `nativeAliasLets`).
- An `RLoop` whose parameter has the same id as the function's parameter takes
  the same native type (`retypeNullLoopParams`). `Emit.declareLoopParam`
  declares nothing for it when the C variable of that id already has that
  type (the parameter, or the alias `let`), as the loop start now reads a
  constant rather than the variable itself.
- The wrapper does not drop such an argument: it is NULL.
- Callers are rewritten to call the worker by the ordinary call-site rewrite.

The parameter stays in the wrapper's signature. Arity, the position of the
world and the order of effects do not change, so `ArityRaise` and `IO`
evaluation are untouched; `worldInPrefix` is still the guard there, as a mark
of "is the world" does not prove "is not the world" (`doc/world-erased-marks.md`).

## Out of the worker's signature

The worker drops it. As the last step of `DualABI`
(`applyDropNullParams`), once every worker and every call to one is in
place, a worker loses its `NULL`-typed parameters, and every `RAppNameRep`
loses the arguments at a `NULL`-typed position. The positions come from the
call's own `argReps`, which copy the worker's parameter `Rep`s, so a caller
and its callee agree without either looking at the other. That also holds
for modules compiled apart. A worker is never stored in a closure, so no
other reference needs the full arity. Two kinds of signature keep the
parameter:

- the wrapper, which other code sees through its Boxed signature (a
  closure, an export, `ArityRaise`);
- a `%foreign` worker (`ffiWorkerPrefix`), whose C function takes the world
  for real.

In the worker, every read of the parameter is a constant already
(`nullReads`). A loop that carries it under the same id
(`retypeNullLoopParams`) only passes `NULL` round from one `continue` to the
next, so the slot goes too (`dropNullSlots`): from the loop's parameters and
start, and from each `continue` of that loop, not of a loop nested in it.
A slot still read in the loop, passed on in another slot say, stays. A loop
left with no slot is a label and a jump, the loop of a function whose state
lives in the world (an `IORef`, a file). `Test129NullParams`' `tick` has
such a loop.

### The wrapper's world

A wrapper keeps its arity, but the boxed parameter it hands to the worker's
world position would then be owned and never released: a drop for it costs
a call in the C (about 100 bytes of text each, 1,000 or so on rc2-norepl),
for a value that is always `NULL`. A boxed parameter of a function other
than a worker that is passed at a `NULL`-typed position of a call to a
worker and otherwise only `dup`'d and dropped (`nullHeldParams`) holds `NULL`
whoever calls it: `NullParams`' type rule holds for a closure caller too,
and an erased position is `NULL`-typed only when every caller passes one.
A root (`main`, an `%export`) keeps it boxed: the C entry `Emit` writes for
an export calls it with `IDRIS2RC2_Value *` arguments. Any other such
parameter becomes native (`RNative %World` or `Native Erased`), loses
its `dup`s and drops, and, owning nothing, needs no drop where it is no
longer passed. The function keeps it in its signature, as `IDRIS2RC2_World *`
in the C. Three kinds of call reach it:

- a call not in tail position passes the native argument as such: it becomes
  an `RAppNameRep` with the function's `Rep`s, through the same rewrite that
  makes calls to workers (`applyCallSiteRewriteBody`);
- a direct tail call (`LeafTail`) takes the callee's parameter `Rep`s too, so
  it passes `((IDRIS2RC2_World *)NULL)` there. When a caller's boxed local
  would go there, the call stays a closure instead;
- a closure, or a tail call that builds one, passes every argument as an
  `IDRIS2RC2_Value *` through a function pointer cast to
  `IDRIS2RC2_Value *(*)()`. That is a different pointer type from the
  parameter's, with the same bits (`NULL`) in the same register on the ABIs
  rc2 targets. Strictly, C leaves such a call undefined.

A boxed local still passed at such a position (one used otherwise as well)
was handed over to the worker, unless the call's `postDrop` released it.
Once the argument is gone, the caller still owns it, so the call's `postDrop`
gains it, once for each occurrence that was handed over (`dropNullArgs`), and
`rcexpr-lint` finds every reference released.

`--directive nodropnullparams` keeps the parameters.

## Measured

Before the constant rewrite, over the 56 smoke-test IR dumps: 190 parameters marked (169 world, 21
erased); `dup` 2111 -> 2058, `drop` 3795 -> 3782.

On idris2-lsp (`9a2f0ad`, 13.2k definitions), against the build before this
change (master at the merge of #119):

| | before | after |
| --- | --- | --- |
| `dup` | 73320 | 69886 (-4.7%) |
| `drop` | 62606 | 61594 (-1.6%) |
| both | 135926 | 131480 (-3.3%) |
| workers | 1687 | 2031 |
| IR lines | 629736 | 628232 |

667 parameters are marked (639 world, 28 erased). 344 functions gain a worker
only for this; the IR still shrinks, as the `dup`/`drop` lines they save
outnumber the lines the workers add. `rcexpr-lint` finds no anomaly in either
dump. Compile time was not measured.

## Loops that share a slot

`MutualLoop` merges the states of mutually recursive functions into one loop
whose slots mean different things in different states, and `LateInline` can
put such a loop inside any function. A loop slot that holds a NULL-typed
parameter (or an alias of it) is therefore kept `NULL`-typed only when the loop
start and every `continue` feed that slot a NULL-typed local or `[__]`,
`[erased]`, `[world]` (`DualABI.mixedSlots`). Any other slot makes the
parameter stay `Boxed`. Without this check 6 loops on idris2-lsp passed an
object in a slot typed as the world.


## Compile time

On idris2-lsp the whole build goes from 56 s to 58 s (two runs each,
`--directive nonullparams` against the default); `DualABI` from 2.6 s to 2.8 s.
The analysis keys its fixpoints by a number given to each name once (comparing
`Name`s was most of the first version's cost). Two traps cost minutes before
they were found:

- `let x : T` with a separate `x = e` (and a zero-argument `where` definition)
  makes `x` a *function*: every use
  evaluates `e` again. A value is bound as `let x : T := e`. The first version
  ran the whole forward fixpoint once per function.
- `concatMap` over a list of lists nests `++` to the left and copies the
  accumulated list per element (`foldr (\g, acc => ... ++ acc) []` does not).

## Not done

- `Loop` does not see these types: a loop parameter that is not the function's
  own parameter (or an alias of it), and is initialised from one, stays Boxed.
- A parameter only passed on (never to a `%foreign` world slot, nor by every
  caller as a constant) stays Boxed.
