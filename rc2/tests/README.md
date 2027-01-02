# rc2 tests

What each test is for and how it is checked. `verify.sh` runs all of
them; its header comment says how to run one by hand.

## How `verify.sh` checks

`verify.sh` runs, in order:

1. **Build**: `idris2-rc2` and its runtime.
2. **refc-suite**: programs ported from upstream's RefC tests, see
   `refc-suite/README.md`.
3. **Smoke tests**: every `TestN/TestN.idr` below, compiled with
   `--directive dumprcexpr` and run.
4. **valgrind**: the leak-sensitive tests again, failing on any memory
   error or on any leak (`KNOWN_LEAK_BYTES` is empty).
5. **tsan**: the threaded tests under ThreadSanitizer (`tsan.sh`), failing on any
   warning or on a wrong output.
6. **Expected output regeneration** (`test-regen.sh`), using stand-in compilers in a temporary tree.
7. **cell pool, String primitives and libraries** (`pool/run.sh`, `strings/run.sh`, `library/run.sh`).
8. **unit tests** (`unit/`): the compiler package on `RCExp` built by hand, for shapes of a
   `case` that no program of the suite produces (`mkConCase`/`mkConstCase`, `DualABI.structCase`
   and `structSites`), and the C names of Idris names (`doc/c-names.md`), built against the
   **installed** `rc2` and compared with `unit/unit.expected`.
   `verify.sh --skip-build` does not install: after a change to the compiler, run
   `idris2 --install rc2.ipkg` in `rc2/` first, or the test checks the old one.

To run some tests only: `./verify.sh --only 193`, `--only 'Test13*'` or
`--group leak` (repeatable; see the header of `verify.sh`). The selected run
skips refc-suite, tsan, the regeneration check, the cell pool, the String model,
the library checks and the unit tests.

A smoke test's output is checked one of two ways:

| mark | expected output |
|---|---|
| refc | `TestN.expected`, regenerated from `idris2 --cg refc` with `--regen-expected` |
| saved | `TestN.expected` only, verified by hand once. For programs real RefC can't build or prints differently for a known reason (`NO_REFC_DIFF_TESTS`, each with its reason in `verify.sh`) |

To update one reference, run `./verify.sh --skip-build --regen-expected --only 90`
with the test number you need. The runner replaces that test's file only
after both programs succeed and their stdout matches byte for byte, including
trailing newlines. Empty output is valid. Ordinary runs include rc2's stderr
in the comparison, so regeneration rejects unexpected rc2 diagnostics.
Inspect `build/TestN_{rc2,refc}.{out,err}` and `build/TestN.diff` on failure.
A failure leaves the old file intact and does not prevent other tests from
updating theirs.

The runner counts each `FAIL  ` line from a `check.sh` or suite script.
If a script exits unsuccessfully without reporting a failure, the runner
counts one failure for that script. A failed `check.sh` prevents its own
test's saved answer from being replaced.

Every pass also fails a program that does not exit 0, even when its output
is right: one can crash while it releases its values at the end.

Other marks in the tables below:

| mark | meaning |
|---|---|
| valgrind | in `LEAK_SENSITIVE_TESTS` |
| check.sh | `TestN/check.sh` greps the generated C or IR for something an output diff can't see (a pass fired, a value stayed native) |
| tsan | also run under ThreadSanitizer |
| C | a companion `TestN.c` is compiled and linked (its `.h` files are what the `%foreign` declarations name) |

## Merged tests

Tests that share a subject and are checked the same way (refc or saved)
are merged into one program: `TestN/TestN.idr` imports one module per
former test
(`TestN/Section.idr`, module `TestN.Section`) and calls each one's
`run`, formerly its `main`. A section's code is otherwise the original
test, doc comment included, and `TestN.expected` is the sections'
outputs in order. A merged test's companion `TestN.c` only
`#include`s the sections' own `.c` files.

A merged test is leak-checked if any of its sections was, so every
section must be leak-free: `Test68ClosureFastPathStackSafety` leaks by
design and stays on its own.

rc2 optimizes the whole program, so merging can change what a section
compiles to: a helper with one caller in the original test may have
several once merged and stop being inlined. When the merge was done,
each section's IR was compared definition by definition with its
original test's, and every difference was confirmed to be in printing
code (`show`, `printLn`) or in a shared Prelude function, not in what
the section tests. Deep-recursion sections keep their real check: they
overflow the C stack unless the pass they test fires.

A `check.sh` that names generated functions must check the program that
contains them. Test118 checks the portable FFI calls and Test119 checks
the GMP expressions that need rc2's `Integer` calling convention.

## Language basics

| test | what it covers | checked |
|---|---|---|
| `Test111Basics/Basics` | `Integer` and `Int` recursion, a self-tail loop, `IORef`, strings, `map` over a range | refc valgrind |
| `Test111Basics/Recursion` | mutual and non-tail recursion | refc valgrind |
| `Test111Basics/Closures` | closures, higher-order functions, partial application (the boxed path) | refc valgrind |
| `Test173DataRep/ConstructorFields` | ADTs mixing native and boxed fields, nested `Maybe`/`List` | saved |
| `Test173DataRep/EmptyCon` | nullary constructors as operands need no binding (`RCNull`/`RCEmptyCon`) | saved |
| `Test169Strings/StringNul` | a `String` holding a NUL byte survives the C emission and the FFI | saved valgrind |
| `Test169Strings/Utf8Invalid` | each invalid UTF-8 sequence decodes to one U+FFFD | saved valgrind |
| `Test169Strings/StrBufLen` | a payload of `UINT32_MAX` bytes asks for a buffer of 2^32 bytes, NUL included (checked in C, no such String built) | saved valgrind |
| `Test169Strings/SubstrRange` | `strSubstr` with a negative or too large start or length gives the type checker's answer, stated as proofs | saved valgrind |
| `Test161StringOpConsume` | consuming string operations preserve characters, embedded NULs and shared operands | saved valgrind check.sh |
| `Test215StringPositions` | long Strings read by position and from the front: contrib's parser, two readers of one String, `strUncons`, `substr`, the rest of a String iterator, `++` after a tail (`doc/string-positions.md`), with the output Chez prints; the `char *` C gets of short, long, sliced and appended Strings | saved valgrind C |
| `Test122LiftOrigin` | lambda lifting records where each lifted definition came from: parent, lambda or `Lazy`/`Inf` delay (`doc/lambda-lifting.md`) | refc valgrind check.sh |

## Numbers

| test | what it covers | checked |
|---|---|---|
| `Test112Numeric/NativeInts` | native inference for every signed/unsigned 8-64-bit type | refc valgrind |
| `Test112Numeric/ImmediateInts` | `Int`/`Int64`/`Bits64` immediates at their 63-bit boundaries (`doc/immediate-ints.md`) | refc valgrind |
| `Test112Numeric/ShiftWidth` | shifts by the full width or more give 0 or -1, as on Chez | refc valgrind |
| `Test112Numeric/ImmediateInteger` | `Integer` moving between immediates and GMP around the immediate range | refc valgrind |
| `Test112Numeric/SmallIntPromotion` | `Int8`/`Int16`/`Bits8`/`Bits16` arithmetic narrows again after C's promotion to `int` | refc valgrind |
| `Test112Numeric/SignedOverflowWrap` | `+ - *` and `negate` on signed fixed-width integers wrap (computed unsigned), native and boxed | refc valgrind |
| `Test112Numeric/BoxedCompare` | `case` on an `Integer`/`String`/`Nat` comparison fused into one `cmp` branch over Boxed operands (`doc/native-type-inference.md`); `check.sh` asserts the `cmp` nodes and `_raw` C conditions | refc valgrind |
| `Test151IntModDivNative` | folding keeps native division and modulo, including negative exact multiples | saved check.sh |
| `Test168NumericEdge/CastMatrix` | the `Cast` matrix for `Double` and `Char` that refc-suite's `integers` leaves out | saved |
| `Test168NumericEdge/EuclidModNegative` | `div`/`mod` are Euclidean for every signed type, native and boxed | saved valgrind |
| `Test168NumericEdge/IntMinDivMinusOne` | `minBound `div` (-1)` wraps instead of trapping; a `minBound` divisor | saved valgrind |
| `Test168NumericEdge/DoubleNonFiniteToInteger` | a NaN or infinite `Double` cast to `Integer` gives 0, not SIGFPE | saved valgrind |
| `Test168NumericEdge/DoubleToIntWrap` | `Double` to a fixed-width integer truncates and wraps; NaN and infinity give 0 | saved valgrind |
| `Test49IntegerOpReuse` | boxed `Integer` ops reusing a unique operand's `mpz_t` (`doc/rop-reuse.md`) | saved valgrind |
| `Test168NumericEdge/DoubleString` | locale-independent `Double` <-> `String`; `show` gives the type checker's answer, stated as proofs (digits, exponents, infinities, NaN, subnormals) | saved |
| `Test168NumericEdge/DoubleEq` | `==` on `Double` is exact for every pair of 14 values (neighbours, signed zeros, infinities, NaN): at run time, through a field, a `Maybe` and a closure, against a literal, in a constant `case` and folded | saved valgrind |
| `Test168NumericEdge/SubnormalLiteral` | a `Double` literal below the smallest normal number keeps its value: boxed, in arithmetic, on either side of a comparison, through a top-level constant and in a constant `case` | saved valgrind |
| `Test168NumericEdge/StringToNumber` | a cast from `String` to every number type gives what the type checker computes: numbers, strings that are none, Scheme's other number syntax | saved valgrind |
| `Test168NumericEdge/ShiftCount` | shifts by a count past 64 bits and by a negative one give what the type checker computes, for `Integer` and the signed types (`doc/shifts.md`) | saved valgrind |
| `Test91IntConstFold` | `Int` folded like `Int64`, large `Integer` literals read at compile time | refc valgrind check.sh |
| `Test210StaticInteger` | an `Integer` literal outside the immediate range is a read-only GMP static (one, two and three limbs, negative), no operation writes into it, and a list of them is a constant constructor; `check.sh` asserts the commented statics, the constructors and no run-time parse | refc valgrind check.sh |
| `Test211IntegerLiteralAlts` | wide `Integer` alternatives compare against GMP statics and comparisons inside wide and small alternatives fold (`doc/const-caf-fold.md`) | saved valgrind check.sh |
| `Test212CompileFailStatus` | `idris2-rc2` exits nonzero when code generation fails: `check.sh` compiles a program with an `%export` of an unsupported type (rc2 throws) and one calling an undeclared C function (the C compiler fails) | refc check.sh |
| `Test233IROnly` | `ironly` produces the final whole-program IR and skips C generation | refc check.sh |

## Native representation and the dual ABI

| test | what it covers | checked |
|---|---|---|
| `Test174OwnershipLeaks/DualABILeak` | a wrapper reading a boxed parameter natively leaked it (`doc/dual-abi.md`) | saved valgrind |
| `Test13NativeArgChain` | a parameter reached through a chain of native lets still gets a native worker | refc valgrind check.sh |
| `Test117ConAltNative/ConAltNative` | native shadows of destructured fields (`doc/con-alt-native.md`) | refc valgrind |
| `Test117ConAltNative/ConAltNativeLeadingDup` | a shadowed field whose first read had a `dup` right after the reuse offer | refc valgrind |
| `Test117ConAltNative/ConAltNativeConstCase` | a field read natively and also the scrutinee of a constant `case` keeps its boxed reference owned by every alt (heap-sized `Int`s, leak under valgrind) | refc valgrind |
| `Test184DependentParam` | a parameter whose type depends on another argument is not promoted at one branch's native type (a constant-argument call made a `uint8_t` worker the run-time calls reused) | refc |
| `Test185DependentFold` | a fold accumulator whose type depends on an argument is not made a native loop variable from one branch's reads (`doc/native-type-inference.md`'s "Types that depend on a value") | refc |
| `Test186DependentPtr` | a value that is a pointer for one key and a String for another is not made a `void *` parameter (`doc/native-type-inference.md`'s "Types that depend on a value") | refc |
| `Test187StrictNative` | under `strictnative`, a value whose type depends on another argument stays boxed when one branch only passes it on, behind a newtype, and as a pointer or a String (`doc/native-type-inference.md`'s "The strict mode") | refc |
| `Test188DependentEveryPath` | in the default build, a value whose type depends on another value stays boxed and reference-counted when one branch only passes it on, when it is a lambda's argument, and when one branch reads it with a constant `case` or a primitive op and another duplicates it (`doc/native-type-inference.md`'s "The default: a use on every path"). The incremental worker takes the key natively and keeps its dependent argument boxed | refc valgrind check.sh |
| `Test90StructReturn` | small constructors returned by value (`doc/struct-return.md`) | refc valgrind check.sh |
| `Test218StructReturnAnywhere` | return a struct across a branch or let and keep stored values boxed (`doc/struct-return.md`) | refc valgrind check.sh |

## Loops and deep recursion

| test | what it covers | checked |
|---|---|---|
| `Test110Loop/SelfTailLoop` | self-tail calls to `goto`: parameter swaps, several recursive branches, passthrough arguments; the three mutually tail-recursive groups (`isEvenM`/`isOddM`, `stepA`/`stepB`, `cycleA`..`cycleC`); `check.sh` asserts each group became one `{rc2_mutualLoop:N}` loop function with its members reduced to stubs | refc valgrind check.sh |
| `Test110Loop/LoopContinuePostDrop` | a boxed continue argument read natively is dropped (`RLoopContinue.postDrop`) | refc valgrind |
| `Test110Loop/LoopInvariantParam` | invariant loop parameters elided | refc valgrind |
| `Test110Loop/LoopCallArgNativeShadow` | a parameter used only as a call argument gets a native shadow | refc valgrind |
| `Test110Loop/LoopConstClosureParam` | a loop parameter starting as a constant closure | refc valgrind |
| `Test110Loop/EndlessLoopLet` | a loop with no exit under a `let` still declares its result variable | refc valgrind |
| `Test110Loop/LeafTail` | direct tail calls to leaf functions; a cycle is not a leaf (`doc/leaf-tail-calls.md`) | refc valgrind |
| `Test113DeepRecursion/Trmc` | tail recursion modulo constructor, a million deep (`doc/trmc.md`) | saved valgrind |
| `Test113DeepRecursion/TrmcHoles` | TRMC with holes at different fields and several recursive fields | saved valgrind |
| `Test113DeepRecursion/TrmcMutual` | TRMC through another function | saved valgrind |
| `Test113DeepRecursion/TrmcNested` | TRMC with the hole in a cell the tail constructor holds, and with pure calls after the recursive one | saved valgrind |
| `Test113DeepRecursion/TrmcWrapped` | TRMC through a `Right`, a `Just`, a pair and a type of its own; what a failure skips is not run | saved valgrind |
| `Test113DeepRecursion/ClosureCtx` | difference lists as chains of cells (`doc/closure-accumulator.md`) | saved valgrind |
| `Test113DeepRecursion/TeardownDeep` | dropping a million-long structure without recursing per cell | saved valgrind |
| `Test230Powers` | One walk for `allFins` and user definitions, repeated effects and the first failing step (`doc/powers.md`) | refc valgrind check.sh |
| `Test213FoldrLoop` | `for_`, `traverse_` and `sequence_` in `IO` over 300,000 elements, a `List` and a `Vect`, direct and in a `HasIO` function; the order and number of effects; `Maybe`, `Either`, `List`, `State` and `StateT` unchanged (`doc/foldr-loop.md`); `check.sh` asserts the loops, none under `nofoldrloop`, and an `exitWith` in the middle | saved valgrind check.sh |
| `Test189JoinPoints` | tail subtrees written twice become jumps to one join point, in a loop and outside one, with a native parameter (`doc/join-points.md`); two join points at one place whose bodies come from copies of one `let` bind different locals; `check.sh` asserts all of it in the dump | refc valgrind check.sh |
| `Test214BorrowParams` | workers that only read their arguments take them borrowed (`doc/borrow-params.md`): a structural `==`, a loop, two that call each other, arguments that are shared, dying, passed twice, built in the frame or boxed literals; `check.sh` asserts the twins, that their bodies have no refcount operation, and the same output under `noborrowparams` | saved valgrind check.sh |
| `Test194LoopParamAlias` | a loop slot that later receives the world preserves the incoming list and its IORef writes | refc valgrind |
| `Test195DependentWorld` | a closure takes a string on one branch and the FFI world on the other | refc valgrind |
| `Test196GetLineOwnership` | `getLine` redirected to rc2's own `idris2rc2_getStrFixed`: no leaked buffer, lines end at the first newline or CR, a NUL inside a line is kept, end of input gives "" (`doc/fastpack-fix.md`) | saved valgrind |
| `Test197DependentShapes` | a value whose type depends on another value, in a constructor field, in a recursion that changes the key every round, and captured by a closure, stays boxed in the default build (`doc/native-type-inference.md`'s "Types that depend on a value"; segfaults under `--directive loosenative`) | refc valgrind |

## Closures

| test | what it covers | checked |
|---|---|---|
| `Test172Closures/ClosureInPlaceGrow` | a unique closure grows in place as it is applied | refc valgrind |
| `Test172Closures/ClosureCtxSkip` | a difference-list extension used by only some arms: the cell built for the others is freed (`doc/closure-accumulator.md`) | refc valgrind |
| `Test68ClosureFastPathStackSafety` | a tail-position apply stays undispatched (bounded C stack); leaks by design, through a self-referential `IORef` | refc |
| `Test66ClosureFastPath` | the fast path for a shared closure receiving its last argument | saved valgrind |
| `Test92ArityRaise` | world arity raising (`doc/world-arity-raising.md`) | refc valgrind check.sh |
| `Test239SharedPrefix` | reusing a closure shares the loop before its lambda, even when a second lambda captures it (`doc/world-arity-raising.md`) | refc valgrind check.sh |
| `Test129NullParams` | workers and loops omit world and erased parameters (`doc/null-params.md`) | saved check.sh |
| `Test171ArityRaiseCases/ArityRaiseWorldParam` | a function that already takes the world and returns an IO action is not raised | refc |
| `Test171ArityRaiseCases/ArityRaiseCancelWorld` | an `Async`-style starter hands its cancel action back without running it | refc |
| `Test171ArityRaiseCases/ArityRaiseUnplannedTail` | a tail callee is called raised only when the callee is raised itself | refc |
| `Test171ArityRaiseCases/ArityRaiseResultWorld` | registration runs once even if the returned action runs twice or is discarded | refc |
| `Test93ApplyFold` | a closure built and applied at once folds to a call | refc valgrind check.sh |

## Optimization passes

| test | what it covers | checked |
|---|---|---|
| `Test231CafSharing` | repeated CAF reads, a refused dependency and a delayed cycle (`doc/static-eval.md`) | refc check.sh |
| `Test114Inline/SmallFunctionInline` | a small call-free helper spliced into its callers (`doc/inlining.md`) | refc valgrind |
| `Test114Inline/CompareFusionThroughCall` | a comparison behind a call fuses into `RCmpCase` | refc valgrind |
| `Test114Inline/DeadCodeInline` | a definition left with no caller is removed (`doc/dead-code-elim.md`) | refc valgrind |
| `Test224BuiltArguments` | inline a small function at a known constructor argument, preserve field evaluation and stored values (`doc/inlining.md`) | refc valgrind check.sh |
| `Test114Inline/InlineCalleeFirst` | Criterion A judged on the callee's rewritten body, callees first: a call chain and compare-based `<=` vanish, recursion and an over-threshold sum of small pieces stay calls (`doc/inlining.md`) | refc valgrind check.sh |
| `Test114Inline/FunDedup` | functions with equal bodies become one (`doc/fun-dedup.md`): two equal loops, a second round; a loop with another constant stays | refc valgrind check.sh |
| `Test114Inline/incremental` | Two exported names keep separate entry points and share one private worker. Compare the module dumps with `nofundedup`. | check.sh |
| `Test190ConstAltFold` | comparisons in `Int` and `Double` alternatives fold while preserving signed zero and NaN (`doc/const-caf-fold.md`) | refc valgrind check.sh |
| `Test17ConstFold` | constant folding of ops, cases, comparisons and casts | saved valgrind |
| `Test115ConstFoldClosure/ConstFoldClosure` | folding of closures, CAFs and case scrutinees | refc valgrind |
| `Test115ConstFoldClosure/ConstFoldClosureCallthrough` | dispatch through a folded interface dictionary | refc valgrind |
| `Test88KnownConFold` | a constructor built and only matched in one function is never built | refc valgrind check.sh |
| `Test221TakenFields` | Read fields of an `orderBy` call directly. Check argument order and shared lazy fields against saved output. Compare the dump and output with `noinline`. | valgrind check.sh |
| `Test87SpecConstCon` | specialization on a constant dictionary argument | refc valgrind check.sh |
| `Test87SpecConstCon/ConstConForwarding` | the same specialization carried through pure forwarders (also a recursive one); a dictionary that is also stored stays generic | refc valgrind check.sh |
| `Test106TransitiveSpec` | closure specialization along a chain of forwarding calls | refc valgrind check.sh |
| `Test106TransitiveSpec/SpecIterate` | the specialization passes iterate: a closure key that only exists inside a constant-dictionary clone is specialised in a second round | refc valgrind check.sh |
| `Test106TransitiveSpec/MultiApplySpec` | closure specialization of callees applying the closure 2-3 times; over the size threshold or with a capturing closure stays generic | refc valgrind check.sh |
| `Test106TransitiveSpec/LazyFuncSpec` | closure specialization of `maybe`/`either`, whose function arguments are `Lazy` and reach the body through a `force` | refc valgrind check.sh |
| `Test106TransitiveSpec/DelaySpec` | a `delay` that captures a constant closure (a stream tail, Prelude's `[n ..]`) is redirected to a clone that holds only the other fields; a capturing closure stays generic | refc valgrind check.sh |
| `Test178ListDivert` | list operations at depth 100,000 with and without `listdivert` | saved check.sh |
| `Test179PassThrough` | inline `errno` without a redundant return and `SIGCONT` without its wrapper, keeping `signal.h` | saved check.sh |
| `Test99DeadArgs` | unused `where` arguments removed (`doc/dead-args.md`) | saved valgrind |
| `Test22BranchSinking` | a let moved into the one branch that reads it (`doc/branch-sinking.md`) | refc valgrind |
| `Test217LateCells` | Allocate a pair, closure or delay only on paths that use it. Check field evaluation order and compare the dump with `nosink`. | refc valgrind check.sh |
| `Test226SinkCalls` | a call whose result one branch reads moves into it when the callee can do nothing but return it, and stays in front when it is an action, may trap or applies an unknown function (`doc/branch-sinking.md`, "Calls"); `check.sh` asserts the place of every call | refc valgrind check.sh |
| `Test79DupMerge` | adjacent `dup`s merged, `dup`/`drop` and `dup`/`postDrop` pairs cancelled (not against a consuming Integer op), alias `let x = w; drop [x]` renamed, unused constructor fields blanked by `DeadVars` (Section 7) | refc valgrind check.sh |
| `Test36ReuseOfferUniqueLeak` | reuse offer dropping an unreferenced field on the unique path | refc valgrind |
| `Test174OwnershipLeaks/IORefExtPrimLeak` | `RExtPrim` arguments annotated (IORef leak) | saved valgrind |
| `Test174OwnershipLeaks/ExtPrimLiteral` | a native operand of an external primitive is boxed and dropped without a leak per call | saved valgrind |
| `Test174OwnershipLeaks/ReuseOpInlineOperand` | a boxed operand read inline and then consumed by a boxed op does not leak (`doc/rop-reuse.md`) | saved valgrind |
| `Test86CafMemoization` | one shared top-level counter, separate per-call allocations and reads (`doc/caf-memoization.md`) | saved valgrind |
| `Test239CseActions` | equal actions written as nested `case`, which upstream's CSE gives one definition, run every time; two top-level cells with equal definitions stay two; terms without an effect are still shared; the same with `--inc rc2` (`doc/caf-memoization.md`) | refc valgrind check.sh |
| `Test225KnownForces` | a known literal needs no force and a shared delay runs once (`doc/lazy-memoization.md`) | saved valgrind check.sh |
| `Test89CafDualABI` | a memoized CAF's body still gets DualABI, FFI inlining and Sink | refc valgrind check.sh |

## FFI and C interop

| test | what it covers | checked |
|---|---|---|
| `Test118FFI/FFIStrings` | direct FFI and `fastPack`/`fastConcat`/`fastUnpack` | refc valgrind C |
| `Test118FFI/WideDualABIWorker` | a dual-ABI worker with more parameters than the closure calling convention allows | refc valgrind C |
| `Test118FFI/FFIMalloc` | `System.FFI` `malloc`/`free` | refc valgrind C |
| `Test118FFI/FFICExpr` | `CExpr:` constants, placeholders, `$$`, nested commas and quotes, pointers and the generic wrapper (`doc/ffi-cexpr.md`). RefC calls the C twins. The script checks that rc2 uses the expressions, parenthesises arguments and rejects the inputs in `CExprErrors/`. | refc valgrind check.sh C |
| `Test118FFI/ForeignErrors` | programs that must fail to compile with the message in their `.err` file, never imported by the test: a `%foreign` with no implementation (`CExpr`/`RC2`/`RefC`/`C`), one returning a function, `getField` on a struct no `%foreign` signature names, `%export` of a `List` argument and of a `GCPtr` result. `check.sh` runs them with `CExprErrors/` and also fails on an `INTERNAL ERROR` or a compiled executable | check.sh |
| `Test119FFINoRefc/GCPtrAliasString` | a `String` aliasing its `GCAnyPtr` argument is packed before the drop | saved valgrind C |
| `Test119FFINoRefc/ConstCFStringReturn` | a `const char *` return compiles under `-Werror` | saved valgrind C |
| `Test119FFINoRefc/CExprPriority` | `CExpr:` outranks `C:`/`RefC:` whatever the string order | saved valgrind C |
| `Test119FFINoRefc/FFIInteger` | `Integer` arguments and results of `%foreign`, including GMP calls with `$r`, heap integers and closures. Check the inline and wrapper calls and reject use of the C twins. | saved valgrind check.sh C |
| `Test27FFIDualABI` | FFI calls inlined with native arguments; no constant argument dropped | saved valgrind check.sh C |
| `Test46FastPackUnconditional` | `fastPack`/`fastConcat` redirected to rc2's leak-free versions (`doc/fastpack-fix.md`) | refc valgrind |
| `Test24CStructSupport` | `getField`/`setField` on a struct rc2 declares (`doc/c-struct-support.md`) | saved valgrind C |
| `Test120CStruct/CgExternStruct` | structs declared by a header, `%cg rc2 externStruct=`, several names and modules | saved valgrind C |
| `Test120CStruct/CgExternStructPtrField` | `String`/`Ptr` fields of an extern struct | saved valgrind C |
| `Test120CStruct/CgSpacedStructName` | a struct known only by its tag, `Struct "struct tm"` with `externStruct=struct tm` (a space in the name) | saved valgrind C |
| `Test59Export` | `%export` wrappers, one section per `CFType` shape (`doc/export-support.md`) | saved valgrind C |
| `Test28Utf8Strings` | `String` primitives by codepoint, not byte | saved valgrind C |

## Directives

| test | what it covers | checked |
|---|---|---|
| `Test30CgPragma` | `%cg rc2 <directive>` in source takes effect | refc check.sh |
| `Test121CgRuntime/CgExtraRuntime` | `%cg rc2 extraRuntime=<path>` | saved |
| `Test121CgRuntime/CgInlineRuntime` | `%cg rc2 inlineRuntime=<code>` | saved |
| `Test103MultiThreadedDirective` | `%cg rc2 multithreaded` makes refcounts atomic from the start | saved |

## Runtime and system libraries

| test | what it covers | checked |
|---|---|---|
| `Test82RuntimeLocale` | `rtInit` adopts the environment locale (`doc/runtime-lifecycle.md`) | saved C |
| `Test35NetworkLoopback` | rc2's `idrnet_*` port behind the `network` package | saved valgrind |
| `Test37SystemMisc` | `System.Directory`, signals, terminal, processes, extra `System.File` calls | refc valgrind |
| `Test42SupportMisc` | environment variables, PID, sleep, `System.Info` | saved valgrind |
| `Test102MultiThreadSwitch` | refcounts switch to atomic when the first thread starts (`doc/hybrid-refcount.md`) | saved valgrind tsan |
| `Test104ThreadStress` | values crossing eight threads | saved valgrind tsan |
| `Test234RefcountSaturation` | one value referenced more than 65,535 times from four threads stays alive (`doc/concurrency.md`) | saved tsan |
| `Test235ExitWhileThreadRuns` | `main` ends while a `fork`ed thread still reads a top-level value (`doc/runtime-lifecycle.md`) | saved |
| `Test236StructReadOrder` | a field read sinks into one branch but stays before a C call, an unknown action or a finalizer that can change the struct (`doc/branch-sinking.md`) | saved valgrind check.sh C |
| `Test237StructAccess` | the C compiler keeps `setField` in front of a header's inline function that reads the field, and reads a field again in a loop that waits for another thread (`doc/c-struct-support.md`) | saved valgrind C |
| `Test238CNames` | names that used to become one C name (`f'` and `f_tick`, a lambda in `f` and `f_0`, `P_Q.g` and `P.Q.g`, `あ` and `u3042`), called from another module; the same with `--inc rc2` (`doc/c-names.md`) | saved check.sh |
| `Test193ThreadStack` | the stack of a `fork` and of a `forkJoin` thread: the stack limit, 16 MB when it is unlimited, `IDRIS2RC2_THREAD_STACK` (`doc/concurrency.md`) | saved valgrind check.sh C |
| `Test209LazyForceFrames` | a lazy cell forcing itself is found at any nesting depth: chains of 1 to 10,000 cells evaluate each thunk once; cells that lead into a cycle, directly or through a new cell at each step, stop the program before one is entered twice (cells built in C, `doc/lazy-memoization.md`) | saved |

## Benchmarks

`bench/Bench*.idr` are not tests: `bench.sh` times them against real RefC
(see `rc2/BENCHMARKS.md`). `BenchBoxedCompare.idr` is the one with `Integer` (immediate and heap) and `String` comparisons as conditions.
