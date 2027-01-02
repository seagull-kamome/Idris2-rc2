# Evaluating at compile time (`Compiler.RC2.Opts.StaticEval`)

The CAFs: on by default, off with `--directive nocafeval` (or `noconstfold`). The calls
too: opt-in, `--directive staticeval`. Whole-program compiles only.

## The problem

A lot of code computes a constant at run time:

- a CAF such as `isWindows = os `elem` ["windows", "mingw32", "cygwin32"]`, once
  `prim__os` is a literal (directives.md, section 9);
- `mkNamespace "_builtin"`, `show 10`, `words "some help text"` and
  `fastConcat ["a docstring"]`, with constant arguments.

`ConstFold` folds primitive operations and known constructors, and the inlining copies
small bodies. Nothing runs a recursive function. The value of `isWindows` is a `foldl`
over a constant list, so it stayed a memoized CAF, and each of its 18 callers in
rc2-norepl stayed a run-time branch.

## The pass

A small interpreter for the named case trees. It runs twice:

1. before `InlineCExp`, so the inlining copies the values into their callers and
   folds a `case` on them;
2. once more after it, for the calls the inlining gave constant arguments
   (`show 1` after a level was inlined).

The values are literals, constructors, closures (a lambda and its environment),
global functions given fewer arguments than they take, erased values and thunks.
The interpreter evaluates `let`, `case`, application, global calls (recursive
ones too), `Delay` and `Force`. An operation, and the branch a `case` on a
constant or a constructor takes, are the rules `Compiler.RC2.Opts.NamedFold` folds by
(`foldConst`, `constAlt`, `conAlt`; named-fold.md): an operation is
`ConstFold.constFoldOp`, so the interpreter folds exactly what `ConstFold` would,
with the same exclusions (`believe_me`, a `Double` operand, the casts in
cast-fold-scope.md), within the bounds below.

`fastPack`, `fastUnpack` and `fastConcat` are foreign, but pure. They are evaluated
too: upstream's `%transform`s make `pack`, `unpack` and `concat` of strings these, so
without them nothing on strings would evaluate.

It gives up, and leaves the code as it is, on:

- `%extern` primitives, other foreign functions and the world token (so nothing
  with an effect is ever run, `unsafePerformIO` included);
- `crash`, or a `case` that no alternative matches;
- a `case` on a constant whose alternatives are of another type than the
  scrutinee: the representations disagree, and taking the default would be
  wrong;
- an operation `constFoldOp` does not fold;
- the fuel running out, or one of the bounds below.

What is tried:

- the body of a CAF (a 0-argument function), unless it is a `Delay`;
- with `staticeval`, each call, `let` or `case` with no free local, outermost first. A `let` or
  `case` is what upstream's own inlining leaves of a call (`elem` in a
  caller is a `let` of the `Foldable` dictionary and a `case` on it).

The result replaces the expression only when it is first order: literals,
constructors and erased values. A closure or a thunk is left alone.

## Sharing CAF results

A CAF can refer to an earlier one more than once. Following every reference
from scratch turns a chain of n such definitions into a tree with up to 2^n
leaves. The interpreter used to run out of fuel even when every individual
definition was cheap.

Each run of `applyStaticEval` now builds a table for that run alone.
`InlineCExp.defCalls` supplies the dependency edges, including names under
delays. Visit the strongly connected components in dependency order.
For a CAF outside a cycle, record the interpreter value or the fact that
evaluation failed. Each lookup still spends a step. Reification checks the
size of the expanded value at each use, so sharing cannot bypass the node
limit. A cyclic component retains its definitions and uses the existing
fuel bound when read. Calls with parameters are still interpreted normally.

`Test231CafSharing` checks two reads of the preceding CAF at every level,
a dependency on `unsafePerformIO` and two streams that refer to each other.
Compare the named dump with `--directive nocafeval`.

## Bounds

| What | Bound | Why |
|---|---|---|
| Steps of one attempt | 20,000 | A step is a call, an application, a `Force` or a CAF. A loop that does not end in time gives up. Every list cell is made by a call, so the fuel bounds a list too. |
| Nodes of a call's value | 64 | The value is copied where the call was. |
| Nodes of a CAF's value | 4,096 | It replaces the one body. |
| Length of a string | 4,096 | One `++` doubles a string without a step of fuel. |
| Size of an `Integer` | 2^256 | One `*` doubles its size without a step. |
| Count of a shift | 256 either way | `shiftL 1 100000000` alone would exhaust the memory, so it is checked before the operation (`constFoldOp`, shifts.md). |

A value shared in the interpreter (`(x, x)` applied 30 times) is small there, but
the node count is taken on the tree it would become, so it gives up too.
`fastPack`, `fastConcat` and `fastUnpack` check the size of what they would make
before making it.

## Measured

### The CAFs (the default)

rc2-norepl, master (nothing evaluated) and the CAFs evaluated:

| | master | the CAFs |
|---|---|---|
| C | 79,261,157 bytes | 78,851,538 bytes (-0.52%) |
| IR | 569,376 lines | 564,620 lines |
| `.text` | 14,614,136 bytes | 14,457,608 bytes (-1.07%) |
| Executable | 17,058,296 bytes | 17,002,992 bytes (-0.32%) |
| Folded | | 231 CAFs (first run, 0.9 s); 2 CAFs (second run, 0.6 s) |
| Build | 405 s | 403 s |

No bench changes: none has a CAF with a value worth evaluating. `verify.sh`: one IR
check read a CAF meant to be computed at run time (`Test149StrLiteralFold`'s
`orderRuntime`, through `pack . unpack`); it now reads the command line.

### The calls too (`staticeval`)

rc2-norepl, the same compiler with and without the directive, measured before the CAFs were
evaluated by default (so "without" evaluates nothing):

| | without | with |
|---|---|---|
| C | 79,069,508 bytes | 78,438,920 bytes (-0.80%) |
| IR | 568,148 lines | 560,034 lines |
| `.text` | 15,580,326 bytes | 15,467,054 bytes (-0.73%) |
| Executable | 17,016,296 bytes | 17,056,648 bytes (+0.24%) |
| Folded | | 231 CAFs and 3,358 calls (first run, 4.0 s); 2 CAFs and 408 calls (second run, 2.3 s) |
| Build | 408 s | 408 s |

The code shrinks; the data grows by more (the executable is 0.2% bigger): a folded value is a constant,
which `ConstFold` makes a static. `isWindows`, `mkNamespace "..."` and
`fastConcat [...]` with constant arguments are all gone; the calls with only
constant arguments went from 3,167 to 1,630.

`verify.sh --directive staticeval`: every program prints what it should, and
valgrind finds no leak. 18 IR checks of 11 tests fail (19 of 12 before `Test149StrLiteralFold`'s
run-time reference read the command line): their inputs are constants, so what
they look for (a struct-returning worker, a merged loop, a specialised clone)
is evaluated away.

## Tests

`Test201CafEval` builds one program as it is, with `staticeval`, with `nocafeval` and with
`target-os=dynamic`; every build prints the same. In the named dump of the default build,
`isWindows` and a list built by `map` are values, while `unsafePerformIO (pure 1)`, a CAF
holding an `IORef`, a foreign function with no `IO` in its type and a CAF that prints stay. A
call with a constant argument inside a function stays unless `staticeval`; `nocafeval` and
`target-os=dynamic` keep `isWindows`.

## Not done

- A call whose value is a closure or holds a thunk (`pretty "x"` makes a `Doc`
  with lazy fields) stays.
- A CAF read in the interpreter is evaluated again at each read; a cache would
  save fuel.
