# Known bugs

Bugs that are still present, in one of two places:

- **the upstream reference toolchain** (the self-built `idris2` from
  `idris2-src/`, kept at upstream `origin/main` by fast-forward merge;
  nixpkgs' `idris2` only bootstraps it -- see `env.sh`/`gen-env.sh`);
- **rc2 itself**, not yet fixed.

Each entry says how rc2 or its tests work around it, so a test run that
hits one doesn't start a fresh investigation. Fixed bugs don't belong
here: their write-ups live in `rc2/doc/` and the git history, and
forward-looking work in `TODO.md`.

If one of these stops reproducing, or a fix lands, remove the entry.

## Upstream reference-toolchain bugs

- **The frontend gives `where` functions unused extra arguments --
  handled in rc2.** Idris2's elaborator lifts a `where` function to the
  top level with every variable of the enclosing clause as an extra
  argument, whether it uses it or not. This is visible in
  `--dumpcases`, before lambda lifting: `Data.List.splitRec` receives
  `sortBy`'s `cmp` and outer `xs` and only passes them to itself.

  Carried through a loop, such an argument holds its value until the
  loop exits. That cost `sort` 23% and 2.36x its allocations.

  rc2 removes these arguments in its own pass,
  `Compiler.RC2.Opts.DeadArgs` (`rc2/doc/dead-args.md`, test
  `Test99DeadArgs`), so this needs no further investigation when it
  shows up in a dump. It is off only under
  `--directive nodeadargs`.
- **`Test168NumericEdge/CastMatrix.idr` can't be diff-checked against real
  `idris2 --cg refc` at all.** Originally because the reference RefC
  support library's `idris2_negate_Double` was typo'd as
  `idris2_nagate_Double`, plus a couple of missing declarations -- **that
  typo is now fixed** in this project's self-built reference toolchain
  (`idris2-src`, confirmed directly: `mathFunctions.h` spells
  `idris2_negate_Double` correctly). But the test still can't be
  compiled by real `idris2 --cg refc`, now for a *different* reason:
  `idris2-src/support/refc/casts.h`'s `idris2_cast_Double_to_Int` is a
  copy-paste of the `Int8` cast (`idris2_mkInt8((int8_t)
  idris2_vp_to_Double(x))` -- wrong helper, wrong width), and there is
  no separate `idris2_cast_Double_to_Int8` defined at all, so a program
  exercising that cast hits an undeclared-function compile error. Net
  effect unchanged: still can't be diff-checked against real refc, just
  a different underlying bug now. Confirmed to be a defect in that
  reference toolchain itself, not rc2 -- `idris2-rc2`'s own build of the
  same file compiles and runs cleanly. Verified instead via a saved
  `.expected` file (manual verification), same as `rc2/tests/
  refc-suite`'s own `Test168NumericEdge/CastMatrix`-equivalent handling. See
  `rc2/doc/dual-abi.md`'s own "Verification methodology" item 5 /
  `rc2/doc/reuse-analysis.md`'s item 4 for the original write-up.
- **`refc-suite`'s `basicpatternmatch` test: real RefC itself fails to
  match `Bits32 0x80000000` and the `Int64` min/max boundary literal
  cases**, falling through to the catch-all (flagged `-- FIXME: wont
  work` in upstream Idris2's own test source). rc2 does not have this
  bug -- its `expected` file reflects the *correct* result, which is
  why it doesn't literally match what a naive read of upstream's own
  `expected` would suggest. See `rc2/tests/refc-suite/README.md`.
  The same test's `"abcde\0fg" => "1st\02nd"` case (flagged
  `-- Issue 3161` in its own source) is the identical story for a
  `String` pattern with an embedded NUL: real RefC's byte-string
  `strcmp`-based case dispatch truncates at the NUL and matches
  `"abcde"` (`"L"`) instead, but rc2's `String` now carries an
  explicit byte length (`IDRIS2RC2_String`'s own `len` field,
  datatypes.h) and compares the full byte content, so it correctly
  falls into the `"abcde\0fg"` arm (`"1st\STXnd"`). `expected`
  reflects this correct result too.
- **`refc-suite`'s `clock` test: real RefC's own `clockTimeMonotonic`
  isn't actually monotonic** -- it just reuses RefC's second-granularity
  UTC clock (`time()`), so `monotonicStart < monotonicEnd` reads
  `False` for a test run completing within the same wall-clock second.
  rc2 implements its own `System.Clock` via `clock_gettime`
  (nanosecond resolution, genuinely monotonic), so its own `expected`
  intentionally differs from what upstream's `expected` would produce
  under real RefC. See `rc2/tests/refc-suite/README.md` and
  `rc2/BENCHMARKS.md`'s own "本家RefCの`System.Clock`は秒精度" note.
- **Upstream's own `idris_support.h` declares no C prototype for
  `idris2_setenv`/`idris2_unsetenv`, even though `idris_support.c`
  defines both and `System.idr`'s `setEnv`/`unsetEnv` target them
  through that same header** -- a real upstream header/implementation
  mismatch. Not just a harmless warning: confirmed that real
  `idris2 --cg refc` cannot even compile a program calling `setEnv`/
  `unsetEnv` in this project's own reference toolchain (gcc's implicit-
  declaration diagnostic is a hard error there, not a warning as
  originally assumed). rc2 works around it for its own builds by
  declaring both prototypes itself in `rc2/support/rc2/
  idris2rc2_runtime.h` (included ahead of upstream's own
  `idris_support.h`, so the mismatch never reaches the compiler; the
  functions themselves are still the shared library's own, unmodified)
  -- see that file's own comment. `Test42SupportMisc.idr` exercises
  this and is listed in `verify.sh`'s `NO_REFC_DIFF_TESTS` since there's
  no real-RefC output to diff against in the first place. Re-verified
  directly against this project's self-built reference toolchain
  (`idris2-src` at its currently pinned commit): unchanged.
- **Upstream RefC's own `cTypeOfCFType CFString = "char *"` (no
  `const`) still collides with `-Werror`/`-Wdiscarded-qualifiers` on
  any `const char *`-returning C function** (e.g.
  `curl_easy_strerror`). Confirmed directly: `rc2/tests/
  Test119FFINoRefc/ConstCFStringReturn.idr` cannot be built by real
  `idris2 --cg refc` at all -- it fails with exactly this
  warning-turned-error. rc2 itself no longer has this limitation:
  `Compiler/RC2/Emit/Util.idr`'s `cTypeOfCFType CFString` was changed to
  `"const char *"` (`idris2rc2_mkString` already took `char const *s`,
  so no other codegen change was needed). `Test119FFINoRefc/ConstCFStringReturn.idr`
  is listed in `verify.sh`'s `NO_REFC_DIFF_TESTS` since there's no
  real-RefC output to diff against for it. Re-verified directly against
  this project's self-built reference toolchain (`idris2-src` at its
  currently pinned commit): unchanged.
- **`Test35NetworkLoopback.idr` can't be diff-checked against real
  `idris2 --cg refc` at all.** Originally because the reference RefC's
  generated code called `idris2_cast_string_to_Integer` (lowercase, via
  `Network.Socket.Data.parseIPv4`'s `Cast String Integer` usage) while
  only `idris2_cast_String_to_Integer` (capital `S`) was actually
  defined -- **that naming mismatch is now fixed** in this project's
  self-built reference toolchain (`idris2-src`, confirmed directly:
  both the generated call site and `support/refc/casts.h`/`casts.c`'s
  own declaration/definition are now consistently lowercase), fixed by
  upstream commit `0781ad1 [refc] Fix casts from String failing to
  compile (#3832)`. But the test still can't be compiled by real
  `idris2 --cg refc`, now for a *different, unrelated* reason: a genuine
  internal inconsistency within `idris2-src` itself, between the
  Idris-level `network` package and its own C runtime implementation --
  `idris2-src/libs/network/Network/FFI.idr`'s own `%foreign` declaration
  of `prim__idrnet_send_bytes` expects a 4-argument C function
  (`idrnet_send_bytes(sockfd, content, nbytes, flags : Bits32)`, i.e. it
  takes a `flags` parameter), but `idris2-src/support/c/idris_net.h`/
  `idris_net.c` still only declare/define the old 3-argument version
  (`int idrnet_send_bytes(int sockfd, void *data, int len)`) with no
  `flags` parameter at all -- confirmed to still be present at
  `idris2-src`'s currently pinned commit, which is current
  `origin/main` HEAD (i.e. not yet fixed upstream as of this writing).
  Entirely an upstream `idris2-src` defect (a same-commit mismatch
  between its own Idris-level API and its own C implementation),
  unrelated to nix packaging and unrelated to rc2. Real
  `idris2 --cg refc` fails to compile any program exercising
  `Network.Socket.sendBytes` (which `Test35NetworkLoopback` does via
  `accept`'s loopback exchange) with an implicit-declaration/argument-
  count error as a result. Verified instead via a saved `.expected` file
  (manual verification), same reasoning as `Test168NumericEdge/CastMatrix` above.
  `Test35NetworkLoopback` is listed in `verify.sh`'s `NO_REFC_DIFF_TESTS`
  since there's no real-RefC output to diff against in the first place.
- **Upstream `System.FFI`'s `getField` elaboration doesn't scale to a
  wide `Struct` -- a genuine OOM crash of the compiler itself, not just
  slow.** Discovered in the sibling `idris2-curl` repo while binding
  `curl_version_info_data` (~25 fields) via `Struct`/`getField` for the
  first time (`%cg rc2 externStruct=curl_version_info_data`, this
  repo's own `rc2/doc/directives.md` section 5). Declaring all ~24
  non-array fields in one `Struct "curl_version_info_data" [...]` list
  and reading each via `getField` crashes `idris2 --build
  package.ipkg` outright: `out of memory`, confirmed directly against
  **this project's own self-built reference toolchain**
  (`idris2-src` at its currently pinned commit, via `env.sh`) with a
  `ulimit -v 6000000` (6GB) cap in place specifically to stop it taking
  down the whole machine, which an earlier uncapped attempt already
  had. Confirmed **not** an rc2 bug and **not** codegen-related at
  all: `idris2 --build` only elaborates/type-checks a library `.ipkg`,
  no codegen backend runs at all -- purely upstream `System.FFI`
  `getField`'s own elaboration-time cost, apparently growing very
  badly with the `Struct`'s own field-list length. A 5-field version of
  the same struct (`version`/`version_num`/`host`/`features`/
  `ssl_version`) compiles fine; the real threshold between 5 and 24 was
  not bisected, and a smaller synthetic repro (24 same-typed `Int`
  fields, no `AnyPtr`/`String` mix, no external struct/header
  involved) did NOT reproduce the crash -- so field *count* alone isn't
  the whole story; something about the real binding's specific shape
  (mixed field types, `ptrToString` on several of them, or the
  surrounding package's own larger elaboration context) also matters,
  not yet isolated further. See `idris2-curl`'s own
  `doc/version-info-struct.md` ("`getField` doesn't scale to a wide
  struct") for the full investigation -- that repo settled for the
  5-field binding rather than chasing this further. Nothing to fix here
  in rc2 itself (this never reaches rc2's own compiler at all), but
  worth knowing before designing any future `Struct` binding with more
  than a handful of fields, rc2-targeted or not.
- **A failed C compile still exits 0, with no "Compilation failed".**
  `idris2-rc2 --cg rc2 -o prog Prog.idr` whose generated C fails in gcc
  (e.g. a `%foreign "C:no_such_function"`) prints gcc's errors, writes
  no executable, and exits 0. Real `idris2 --cg refc` does the same. The
  cause is the frontend, not the backend: rc2's `compileExpr` returns
  `Nothing` (`rc2/src/Compiler/RC2/RC2.idr`, `compileExprWhole`) and
  `compileExp` turns that into `CompilationFailed`
  (`idris2-src/src/Idris/REPL.idr`), but `-o`'s `postOptions` discards
  it with `ignore $ compileExp ...` (`idris2-src/src/Idris/SetOptions.idr`),
  and so does an ipkg build's executable step
  (`idris2-src/src/Idris/Package.idr`). A script driving the compiler
  must therefore check that the executable exists rather than trust the
  exit code -- `rc2/tests/verify.sh` does (`[ -x ... ]`). Found
  2026-09-27 through idris2-curl's `verify.sh`, which checked the exit
  code and so reported an rc2 gcc failure as "no such file" at run
  time.

- **A numeric literal of a type alias from a module that is not imported
  makes type checking run forever.** With `A.idr` holding
  `public export Len : Type; Len = Int32`, `B.idr` importing `A` and
  exporting `mk : Len -> D`, and `C.idr` importing only `B`, the
  expression `mk 1` in `C` never finishes (`idris2 --check C.idr`,
  killed by a timeout after 30 s). With `import A` in `C` it checks at
  once. Found 2026-10-19 with `TermUI.Len`. Workaround: the library
  module that mentions the alias in its signatures imports it
  `public` (`TermUI.Node`, `TermUI.Input`), so users get it without
  asking.

- **Upstream RefC's signed `Int` `mod` is wrong for a negative dividend
  that is a multiple of the divisor.** `(-6) `mod` 3` gives `3` instead
  of `0` (the remainder `n % d` is `0`, but RefC adds `|d|` whenever
  `n < 0`). Chez, the reference semantics, gives `0`. rc2 had the same
  bug and was fixed; `Test168NumericEdge/EuclidModNegative` is in
  `NO_REFC_DIFF_TESTS` for this reason.

- **Upstream RefC traps on `minBound `div` (-1)`.** For `Int` and the
  32- and 64-bit signed types the C division overflows and the process
  dies with SIGFPE; Chez wraps (the quotient is `minBound`, the
  remainder 0), and so does rc2. `Test168NumericEdge/IntMinDivMinusOne` is in
  `NO_REFC_DIFF_TESTS` for this reason.

- **Upstream RefC dies with SIGFPE on `cast` of a NaN or infinite
  `Double` to `Integer`** (GMP's `mpz_set_d`). rc2 returns 0.
  `Test168NumericEdge/DoubleNonFiniteToInteger` is in `NO_REFC_DIFF_TESTS` for
  this reason.


- **Upstream RefC cannot compile a `case` on an `Integer` literal outside
  the `Int64` range.** It writes the alternative as `tmp == 18446744073709551616`,
  a C integer constant no C type holds, and the C compiler rejects it.
  rc2 compares with the literal's static GMP value. `Test211IntegerLiteralAlts`
  is in `NO_REFC_DIFF_TESTS` for this reason.

- **Upstream RefC does not validate UTF-8 when it decodes a string.**
  `unpack` of the bytes `C0 AF` gives `/` (an overlong form), and
  surrogates and code points past U+10FFFF come through as such; Chez
  gives U+FFFD for each. rc2 matches Chez. `Test169Strings/Utf8Invalid` is in
  `NO_REFC_DIFF_TESTS` for this reason.

- **Upstream `network`'s UDP buffer calls (#174).** `sendToBuf` swaps
  the bytes of the caller's own buffer in place (`[1..8]` is
  `[4,3,2,1,8,7,6,5]` after a send), `recvFromBuf` gets no sender
  address (`Invalid:0`: `idrnet_recvfrom_buf` passes `fromlen = 0` to
  `recvfrom`), and it reports one byte too many (`result + 1` in
  `Network/Socket/Raw.idr`). The Chez backend behaves the same, and rc2
  copies the upstream C. Left as is; nothing in rc2 or `libs/` calls
  them (`rc2base` uses plain `send`/`recv`).

- **Upstream `network`'s `sendBuf` and `recvBuf` need the same pieces on
  both ends.** Each call reverses the bytes of every whole 4-byte word it
  handles and leaves a shorter tail as it is. TCP does not keep message
  boundaries, so a read can end inside a word, and the rest of the message
  then comes out in the wrong order: 8 bytes sent at once and read as 6
  and 2 arrive as `[1,2,3,4,8,7,6,5]`. The Chez backend has the same
  problem. rc2 leaves it as is: without the reversal, an rc2 program could
  no longer exchange such messages with one built by another backend. Read
  in pieces that end at a multiple of 4 bytes or where a send ended, or use
  calls that do not reverse bytes: `System.Posix.Socket` of `rc2base`, or
  `sendBytes`/`recvBytes`.

## `Nat` division and remainder are slow

`div` and `mod` on a `Nat` (`Integral Nat` in `Data.Nat` of the base library) subtract
the divisor step by step, testing `lte` at each step, and `lte` is itself a recursion
on the numbers (`Data.Nat.div'`, `mod'`, `lte`; `plus`, `minus`, `mult` and the
comparisons are replaced by `Integer` operations by the compiler, these are not). A
division costs about the quotient times the divisor, so it is far slower than on an
`Int`. Found 2026-10-23: dividing a number of milliseconds by 1000 each time the timer
was armed made the `Task` HTTP server 5 to 10 times slower than the callback server on
small requests (`Control.Task.Scheduler.armTimerFd`, now computed on an `Int`). The
definition is upstream's, the same on every backend. Where a `Nat` is divided on a hot
path, cast to `Int` first, and mind the range.

## rc2: deep non-tail recursion overflows the C stack (Chez doesn't)

rc2 runs Idris code on the C stack: the main thread's, which is the
`ulimit -s` limit (8 MB by default), and for a `fork` or `forkJoin`
thread one of the same size, fixed when the thread starts (16 MB when
the limit is unlimited; `IDRIS2RC2_THREAD_STACK=256M` asks for another
size, see `rc2/doc/concurrency.md`, "Design: thread stacks"). Chez grows its
stack on demand, so the same programs run to completion there. The
crash is a stack overflow, not a miscompile: every size that fits
returns the right result.

TRMC (`rc2/doc/trmc.md`, phases 1-5: self and mutual recursion, a hole
at any field, also in a cell the tail constructor holds) and the difference-list rewrite
(`rc2/doc/closure-accumulator.md`) cover `mergeBy`, `[1 .. n]`,
`sortBy`'s `splitRec` and `Data.List.sort`: all four run at 4M elements
with `ulimit -s` 8192 (measured 2026-09-26). Chez sorts a 1M list in
1.23s; rc2 takes 4.17s.

Freeing takes no stack proportional to a value's size, whatever its
shape: `idris2rc2_teardown` loops on the last field with children and
enters an earlier one without recursing, its parent linked through the
field just released (`Test113DeepRecursion/TeardownDeep.idr`,
`TeardownShapes.idr`: a list of pairs, a `SnocList` of pairs, a list of
lists, an IORef chain, a million each). An array's items are still
dropped by a call each, so only arrays nested inside arrays nest frames.

Any non-tail recursion none of these covers still overflows at a large
enough depth:
- a call whose result is used after it returns (`n + f (n - 1)`,
  `foldr` with an arbitrary function, `traverse` over a list, `for_`
  in the cases `rc2/doc/foldr-loop.md` lists): no TRMC phase covers it,
  measured to break at about 130,000-170,000 levels at 8 MB;
- mutual recursion reached back only through a non-tail call, and
  continuation-passing traversals and other closure chains (`TODO.md`,
  "closure-valued loop parameters, beyond difference lists");
- any of these on a thread, at a depth set by the thread's stack (the
  limit, or 16 MB when it is unlimited; `IDRIS2RC2_THREAD_STACK` asks for
  more, above).

## rc2: the cell pool never gives up a heap that a late thread-exit destructor creates

The cell pool (`rc2/doc/small-object-allocator.md`) gives a thread's heap up (its pages
are passed on or returned, and the heap structure is handed to the next new thread) in
the last round but one of the thread-exit destructors, and a heap created in the round
after that is given up by the next call of the destructor. A heap created after the
last call (a destructor of another key that runs in the last round and allocates a
cell) is never given up: its 448 bytes and the pages it owns stay with it for the
rest of the process. The cell
memory of the other threads is not affected. It needs a thread-exit destructor that
allocates in the last rounds (a `GCPointer`'s `onCollect` that builds data, for one),
so a program has to end many such threads for it to show.

The main thread's heap is not given up either, which is harmless: the process ends.

Workaround: none needed for programs with a fixed set of threads. A program that keeps
starting threads whose destructors allocate can run with `IDRIS2RC2_POOL=0`, which makes
every cell a `malloc` block.

Fix, if it is worth it: let the last destructor round give up whatever heap the thread
holds at that point, and keep the batch of released cells flushing there too. The rounds
of `PTHREAD_DESTRUCTOR_ITERATIONS` cannot be told from inside a destructor, so this
needs a mark of the thread that says the exit has begun.

## rc2: top-level values are not freed at exit while a thread still runs (on purpose)

When `main` ends, `idris2rc2_rtFinish` frees the memoized top-level values (CAFs),
unless a thread started by `fork` or `forkJoin` still runs Idris code. Then nothing frees
them later either, not even the last thread when it ends. This is deliberate
(`rc2/doc/runtime-lifecycle.md`, "When a thread is still running"):
- The thread may be reading the values. Freeing them under it stopped the program with
  SIGSEGV.
- The generated `main` returns right after that step. The process ends, which cuts off
  the remaining threads and gives the memory back, so there is normally no last thread
  that could do it.
- If the last thread freed them, it would race with the end of the process, and an
  `onCollect` could be cut off halfway.
- If `main` waited for the threads, a program with an endless thread would never end.

What shows of it:
- The `onCollect` of a `GCPtr` that only a top-level value holds does not run if a
  thread is still running when `main` ends. On Chez it runs.
- A C host that calls `idris2rc2_rtFinish()` while such a thread runs, and then goes on,
  keeps the memory until its process ends.

Workaround: end the threads first. A program uses `forkJoin` and `join` (rc2base); a host
stops its threads before it calls `idris2rc2_rtFinish()`.

## rc2: a `String` written to a struct field is not kept alive (on purpose)

`setField` on a `String` field of a `Struct` stores the address of the string's bytes and
takes no reference. If nothing else refers to the string, it is freed right after, and
the field points to freed memory: C code or a later `getField` may read the bytes of
another string.

This stays as it is. How long the string lives is up to the program, as in C, because rc2
cannot know how long C uses the field:
- A compile error, which Chez gives for every struct with a `String` field, would take
  the write away from programs that use it safely.
- A copy made by `setField` would leak with every write, since nobody would free it.

Safe ways to write such a field (checked with valgrind, 2027-01-01):
- Write a literal or a top-level value.
- Write a string that the program uses again after the last read of the field. It can be
  kept in an `IORef` that is written afterwards. An `IORef` that is not used again is
  freed early, and the string with it.
- Give C a copy of its own: declare the field as `AnyPtr`, write the result of a C
  `strdup`, and `free` it when C is done with it.

Issue #575, B4.

## rc2: the text of a number follows the type checker, not C (on purpose)

The text of a number had better be as simple as possible: turning a number into a
`String` and back costs time, and C code that exchanges such text with an Idris program
has to understand it. rc2 gives up part of both. It would rather not, but a program that
disagrees with the type checker is a fatal problem, and it weighs more. The type checker
computes these casts on literals itself, on Chez, and accepts the answer as a proof
(`the String (cast 1.0e10) = "1e10"` by `Refl`). If the program comes to another answer,
the proof is false, and a total program can reach a branch that was ruled out. So both
directions follow Chez (`rc2/doc/cast-fold-scope.md`).

What is given up:
- **C doesn't read every number back in full.** `strtod` stops before the `.0` of
  `+inf.0`, `-inf.0` and `+nan.0`, and before the `|1` of `5e-324|1` (a number below the
  normal range carries its precision). None of these is a literal in C or a number in
  JSON. `1e10` and `1e-4` are fine.
- **An Idris program doesn't read all that C writes.** `cast "inf"`, `cast "nan"`,
  `cast " 5"` and `cast "0x10"` are 0.
- **Time.** On the machine used for the measurement, one `Double` takes about 710 ns to
  write (`snprintf` with `%.17g`: 250 ns) and 360 ns to read (`strtod`: 70 ns).

Workaround: hand the number itself to C, not its text. For text that other programs read,
call C's own functions through `%foreign`, or cut the string at the `|`, as
`Network.HTTP.Client.WebAPI.JSON` of `libs/web` does. `Data.Double.Convert` of
`libs/rc2base` gives the same text in about 480 ns and reads it in about 30 ns.

## rc2: a call into another module is still wrapped in a trampoline

`Compiler.RC2.Opts.Pending` (`rc2/doc/trampoline-elision.md`) leaves `idris2rc2_trampoline` off
a non-tail call whose callee never returns a pending closure. It decides that from the
definitions of the compile it runs in. A per-module (incremental) compile sees only its own
definitions, so a callee in another module is unknown and is taken to be pending: every
call across a module boundary keeps the wrapper. A whole-program compile (the compiler's
own build, a program built with `-o`) has all the definitions and drops it for 87% of the
non-tail call sites; the library packages (`prelude`, `base`) are built per module, so
their cross-module calls do not get the gain.

Only speed is affected; the output is correct. It cannot be told apart from a build with
the pass off other than by the generated C or the `.pending` dump.

Workaround: none needed.

Fix, if it is worth it: write each boxed function's one bit ("may return a pending
closure") to the module's own output next to its definitions, and read it back for the
imported ones, taking a callee with no recorded bit as pending. The bit has to be
recomputed when a module is recompiled, and a change of a callee's bit forces its callers
to be compiled again, which the per-module build does not track today.

## rc2: libraries (`staticlib`, `sharedlib`) leave the native part of dependency packages to the host

`--directive sharedlib` (`rc2/doc/library-output.md`) links no runtime and no other
library into the `.so`; the host links what `<name>.link` lists. The runtime has a
shared build (`shared/libidris2rc2.so`), but the native libraries of dependency packages
(`libidris2rc2base.a` of `rc2base`, ...) are plain archives, not built `-fPIC`: a host
links them statically, once, and a `.so` cannot take them in. A package whose native
part keeps state of its own is therefore still one copy per process, which is right, but
nothing builds a shared version of it. A library is also built from the whole program
only; the incremental mode does not make one.

Workaround: link the package's archive in the host. For a library built from a program
that uses the native part of a package, the host must link that package's archive too
(`<name>.link` has its `-L`/`-l`).

Fix, if it is worth it: build the native part of a package as a second, `-fPIC` shared
object next to its archive (as `support/rc2/Makefile` does for the runtime), and let
`<name>.link` name it.

## rc2: a library holds its own copy of the package code it uses, and of its global state

A library built with `staticlib`/`sharedlib` (`rc2/doc/library-output.md`) is generated
from the whole program, so the definitions of the packages it reaches (`prelude`,
`base`, ...) are inside it, as `static` functions, next to the host's own copies. Only
what the exports reach is there, and nothing clashes. But the global state of that code
is copied too: a top-level constant or a global `IORef` (`unsafePerformIO`, a memoized
CAF) exists once in the host and once in each library, and the copies are separate. Two
libraries (or a library and the host) that use the same package-level global do not see
each other's changes. What crosses an `%export` is a scalar, a `String`, a pointer or an
`Integer`, so nothing else is affected.

Workaround: keep such state on the host's side and pass it in through the exports, or
give it to one library only.

Fix, if it is worth it: share the Idris code of the packages between the host and the
libraries. It needs the per-module (incremental) compile to produce a library, and the
same package versions and compile options throughout, because the numbered and specialized
names differ from one compile to another.

## rc2: a value whose type depends on another argument, only passed on in some branch

A parameter whose declared type is computed from another argument (`Value (vt k)`: a `Bool`, a
`Nat` or a `String` by the key) is still made native when one branch reads it natively and the
others only pass it on, return it or store it: nothing in those branches contradicts the read
(`rc2/doc/native-type-inference.md`, "Types that depend on a value"). The other branches then get a
byte. A branch that reads it at another type, or takes it apart, does stop it.

```idris
tally : Nat -> String
tally Z = "."
tally (S k) = "+" ++ tally k

encode : (t : VT) -> Value t -> String
encode AFlag b = if b then "1" else "0"
encode ACount n = tally n          -- `show n` too, when it is not inlined
encode AText s = s

text : (k : Key) -> Value (vt k) -> String
text k = encode (vt k)

main = do
  putStrLn (text Enable False)                                      -- makes a uint8_t worker
  traverse_ (\k => putStrLn (text k (dflt k))) [Enable, Size, Name]  -- segfaults in it
```

(`VT`, `Key`, `vt`, `Value` and `dflt` as in `rc2/tests/Test184DependentParam`.) Issue #343, shape 2.

Workaround: `--directive strictnative` (`%cg rc2 strictnative`) keeps such a value boxed, because a
declared type that is a stuck application or a type variable is not shown to fix the representation
(`rc2/doc/native-type-inference.md`, "The strict mode"; `Test187StrictNative` is these programs).
It is off by default. Since the every-path rule (`rc2/doc/native-type-inference.md`, "The default: a use on every
path"; `Test188DependentEveryPath`) the default build keeps such a value boxed too: this entry stays for
`--directive loosenative`. Rebuild older incremental objects to apply the check. TODO.md keeps the producer
evidence that would let a local, not only a parameter or a result, be judged as well.
