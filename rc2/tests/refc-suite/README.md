# RefC regression-suite port

The tests in this directory are ported from upstream Idris2's own RefC
regression suite (`idris2-src/tests/refc/*`), so that rc2 gets checked
against the same real-world programs RefC is checked against, not just
rc2's own hand-written smoke tests (`rc2/tests/*.idr`).

Run with:

```
source ../../../env.sh
nix-shell -p gcc gmp pkg-config --run './run.sh'
```

## Ported (20)

Each subdirectory holds the original `.idr` source (unmodified unless
noted below) plus an `expected` file. Most `expected` files are the
upstream RefC ones, verbatim -- rc2 is expected to produce byte-identical
output to RefC for ordinary programs, and `run.sh` diffs against it.

- `args`, `basicpatternmatch`, `buffer`, `ccompilerArgs`, `clock`,
  `doubles`, `garbageCollect`, `integers`, `issue1778`, `issue2424`,
  `issue2452`, `piTypecase001`, `prims`, `refc001`, `refc002`,
  `refc003`, `reg001`, `strings`, `wasm32cmp001`, `reuse`.

`buffer` additionally has a `postrun.sh` (a new mechanism added to
`run.sh` for this test): upstream's own `run` script doesn't just diff
stdout, it also base64-encodes a file (`testWrite.buf`) the program wrote
and appends that to the expected output, then deletes the file. `run.sh`
now runs `postrun.sh` (if present) after the program exits and appends its
stdout to what gets diffed against `expected`, mirroring that.

`ccompilerArgs` needed two more new `run.sh` mechanisms of its own,
since it's the first ported test needing anything beyond compile+run+
diff: an optional `prebuild.sh` (executed before anything else -- builds
this test's own companion `library/libexternalc.so`, the same
`library/` C project upstream's own version builds) and an optional
`envsetup.sh` (sourced right after -- exports the *bare* `CFLAGS`/
`LDFLAGS`/`LDLIBS`/`LD_LIBRARY_PATH` env vars this test exists to
exercise, scoped to its own subshell so nothing leaks to sibling
tests). Confirmed the test genuinely depends on them, not just
coincidentally passing: temporarily removing `envsetup.sh` reproduces
a real compile failure (`fatal error: externalc.h: No such file or
directory` -- `CFLAGS`'s own `-I./library` never reaching the generated
C file's own compile step). `Main.idr`'s `%foreign` declarations
already use a plain `"C:...,libexternalc,externalc.h"` tag, identical
to what upstream's own RefC-targeted version uses -- no rc2-specific
tag needed, so the `.idr` source ported completely unmodified, unlike
every other case in this list needing something adjusted.

Several of these needed their `expected` adjusted for reasons that
aren't rc2 bugs:

- **`prims`**: `printLn codegen` prints the backend name (`"refc"` vs.
  `"rc2"`) -- adjusted accordingly.
- **`doubles`** and **`buffer`** (its one `getDouble` line): RefC's
  `Double -> String` is `snprintf("%f")` -- always six fractional
  digits (`2.718282`, `1.414214`). rc2 deliberately prints the shortest
  decimal that round-trips instead (`2.718281828459045`,
  `1.4142135623730951`), and does its own locale-independent conversion
  -- see the top-level `README.md`'s "Deliberate differences from
  upstream RefC" and `rc2/doc/runtime-lifecycle.md`. Same numeric
  values, adjusted formatting.
- **`basicpatternmatch`**: three of upstream's expected lines
  (`Bits32 0x80000000`, `Int64` min/max literal matches) encode a *known
  RefC bug*, explicitly flagged in the test source itself with `-- FIXME:
  wont work` comments -- RefC fails to match these boundary-value
  constant-case literals and falls through to the catch-all branch. rc2
  does not have this bug (verified by direct C-code inspection: the fix
  was making `RConstCase`'s "integer switch" fast path use a
  type-specific signed/unsigned extraction instead of a single ambiguous
  one -- see `Emit.idr`'s `extractIntExpr`), so its `expected` reflects
  the *correct* result instead of reproducing RefC's bug.

- **`clock`**: upstream's expected (`[True, False, True, True]`) bakes in
  a real quirk of RefC's own `clockTimeMonotonic`, which isn't a true
  monotonic clock at all -- it just reuses RefC's second-granularity UTC
  clock (`time()`), so `monotonicStart < monotonicEnd` reads `False` for
  an ordinary test run completing within the same wall-clock second. rc2
  implements `clockTimeMonotonic`/`clockTimeUtc`/`clockTimeProcess`/
  `clockTimeThread` with `clock_gettime` instead (see bug/note 8 below),
  giving real nanosecond resolution, so the comparison reliably reads
  `True` -- `expected` reflects that.

- **`reuse`**: only the functional part (the two `treePrint` traversals)
  is ported. Upstream's `expected` also greps the *generated RefC C
  source* for the shape of RefC's specific constructor-reuse-in-place
  codegen (`awk -v RS= '/Value \*Main_insert/'`) -- meaningless for rc2,
  whose generated C has an entirely different shape even though it
  implements the same optimization (see `Emit.idr`'s
  `addReuseConstructor`/reuse-map machinery). Dropped rather than adapted.

## rc2-native additions (not ports) (1)

- **`callingConvention`**: upstream's own version `awk`-inspects the
  *shape* of RefC's own generated C (specific function names/argument-
  passing patterns RefC's own borrow/ownership algorithm produces) --
  not meaningful for rc2, whose codegen (own ANF-normalisation, explicit
  RDup/RDrop/RFree primitives, native-type inference) produces
  structurally different C by design, so it was skipped rather than
  ported. Replaced with a from-scratch rc2-specific test: `Main.idr` is
  original (not upstream's), and `postrun.sh` extracts three shapes
  from this test's own generated `build/exec/test.c` -- `Compiler.
  RC2.DualABI`'s worker/wrapper split, its FFI inline splicing at a
  non-tail call site, and `Compiler.RC2.Opts.Loop`'s goto conversion (see
  `rc2/doc/dual-abi.md` and `rc2/doc/loop-conversion.md`) -- and prints
  the actual matched C **verbatim** (source-location comments stripped,
  everything else byte-exact) rather than a self-graded PASS/FAIL, so
  `expected` is a real golden snapshot of the generated code: any
  future change to these shapes shows up as an ordinary `diff`, the
  same way every other test in this suite already pins its own output.

## Bugs found and fixed while porting

Porting real (not hand-written) programs surfaced several bugs no prior
test in `rc2/tests/` happened to exercise:

1. **Missing `idris2rc2_constr_<PrimType>` declarations.** Idris2's
   "typecase" feature (pattern-matching a `Type` value against `Int`,
   `Bits16`, `(_ -> _)`, etc. -- see `piTypecase001`,
   `basicpatternmatch`) compiles to an untagged constructor
   match/build with *no backing top-level definition anywhere in the
   program* (`Compiler.CompileExpr.toCExpTm`'s `Ref fc (TyCon arity) fn`
   and `Bind fc x (Pi ...) sc` cases synthesize a bare `CCon` on the
   fly). RefC itself special-cases this by predeclaring the fixed set of
   primitive-type name strings directly in its runtime
   (`support/refc/prim.c`), not by discovering them via the usual
   per-program definition pass. rc2 didn't -- fixed by adding the
   equivalent fixed set of `idris2rc2_constr_*` strings to
   `support/rc2/runtime.c`/`.h`.
2. **`refc_fork` unimplemented.** `Prelude.IO.prim__fork` is declared
   with a bare `%foreign "C:refc_fork"` (not gated behind the
   `RC2`/`RefC`/`C` tag-reuse mechanism at all -- every C backend is
   expected to just provide a matching symbol). RefC's own
   implementation is itself an unimplemented stub (prints a message,
   exits) -- true OS-thread support was never added there either. Added
   a matching stub to `support/rc2/ioprims.c`/`.h` for parity.
3. **`stringIteratorToString`'s 4th parameter had the wrong pointer
   type** (`IDRIS2RC2_Value *` instead of `IDRIS2RC2_Closure *`,
   mismatching what Emit.idr's FFI codegen actually casts a `CFFun`
   argument to) -- a strict-pointer-type compile error under
   `-Wincompatible-pointer-types`. Fixed the declared type in
   `idris2rc2_strings.h`/`.c`.
4. **Sign confusion in `RConstCase`'s "integer switch" fast path.**
   `idris2rc2_extractInt`'s generic unboxed-value extraction always
   zero-extends (correct for `Bits8`/`16`/`32`/`Char`, but wrong for
   negative `Int8`/`Int16`/`Int32` literals -- e.g. `-128` extracted as
   `128`, so `case x of -128 => ...` never matched). Fixed by dispatching
   to the already-existing type-specific signed accessors
   (`idris2rc2_to_i8`/`i16`/`i32`) for those three types specifically
   (`Emit.idr`'s new `extractIntExpr`), matching what the native-unboxing
   path already did correctly.
5. **`escapeChar`'s C-literal rendering for non-printable/non-alphanumeric
   chars routed through an intermediate `(char)` cast** (`"(char)" ++
   show (ord c)`). `char` is signed on this platform, so any codepoint
   above 127 (e.g. `'\x9f'` = 159) got reinterpreted as negative by that
   cast, then sign-extended again at the call site -- 159 became
   4294967199 end-to-end. Fixed by dropping the cast entirely (a bare
   decimal literal is valid, unambiguous C in every context this is used
   from).
6. **`Bits64` (and `Bits8`/`16`/`32`) → `Integer` cast used `mpz_set_si`
   (signed)** on the unsigned C value, so `Bits64` values `>= 2^63`
   (e.g. `UINT64_MAX`) got reinterpreted as negative before GMP ever saw
   them (`18446744073709551615` became `-1`). Fixed by splitting
   `numeric.c`'s `IDRIS2RC2_CAST_TO_INTEGER` macro into signed
   (`mpz_set_si`) and unsigned (`mpz_set_ui`) variants, applied to the
   right types.

7. **`Data.Buffer` support added, plus a lang-dependent `CFBuffer`
   extraction bug found while adding it.** rc2 previously had no
   `IDRIS2RC2_Buffer` heap value at all -- `Buffer`-typed FFI args/returns
   fell through to the generic `CFPtr` path (`idris2rc2_mkPointer`), which
   never frees the wrapped allocation. Added a proper refcounted
   `IDRIS2RC2_Buffer` wrapper (`datatypes.h`/`memory.c`/`.h`, tag
   `IDRIS2RC2_TAG_BUFFER`, freed via `free()` when its wrapper's refcount
   hits zero) and ported RefC's `support/refc/buffer.c` (the raw
   size+data allocation and its accessors) to `support/rc2/buffer.c`/`.h`
   nearly verbatim. This surfaced a real bug: `Data.Buffer.idr` reuses two
   *different* FFI tags for buffer operations -- `"RefC:..."` for the
   arithmetic accessors (`setBufferUInt8`, `getBufferInt32LE`, etc., which
   go to our own `buffer.c` and expect the *whole* raw allocation,
   `int size` header included, since they read that header themselves) and
   `supportC "..."` (i.e. plain `"C:...", libidris2_support` for
   `readBufferData`/`writeBufferData`, which are generic byte-buffer
   functions in the shared `libidris2_support` library with no notion of
   that header at all -- they expect a flat pointer straight to the byte
   data). rc2's `extractValue` unwrapped `CFBuffer` the same way
   regardless of which tag was in play, so file-buffer I/O silently wrote
   starting 4 bytes into the *wrong* location (clobbering the struct's own
   `size` field), corrupting every subsequent read of that buffer. RefC
   itself avoids this via a `CLang`/`CLangC`/`CLangRefC` split in its own
   `extractValue` (`src/Compiler/RefC/RefC.idr`) -- rc2's `Emit.idr` now
   has the equivalent split, dispatching on the FFI tag actually used at
   each call site rather than a single blanket unwrapping.

8. **`System.Clock` support added, with a deliberate improvement over
   RefC's own clock resolution.** `OSClock` is a plain `[external]` opaque
   Idris type with no constructors, which the compiler's `nfToCFType`
   classifies as `CFUser` -- rc2 already had a generic, no-wrapper-needed
   path for that (`extractValue`/`packCFType`'s `CFUser` cases just pass
   the bare `IDRIS2RC2_Value*` through unchanged), so this needed no new
   heap-value type, unlike `Data.Buffer` above. `support/rc2/clock.c`/`.h`
   box a nanosecond count as `IDRIS2RC2_Value*` via the existing
   `idris2rc2_mkBits64`; the two GC-time clocks are optional
   (`System.Clock.isClockMandatory`) and unimplemented in both RefC and
   rc2, returning `NULL` so `clockTime GCCPU`/`GCReal` come back as
   `Nothing`. Unlike RefC's own `clock.c` -- which gets UTC/monotonic time
   from `time()` (1-second resolution, and `clockTimeMonotonic` isn't
   even a distinct clock, it just calls the UTC one) and process/thread
   time from `clock()` -- rc2 uses POSIX `clock_gettime` throughout
   (`CLOCK_REALTIME`, `CLOCK_MONOTONIC`, `CLOCK_PROCESS_CPUTIME_ID`,
   `CLOCK_THREAD_CPUTIME_ID`), giving real nanosecond resolution and an
   actually-monotonic monotonic clock. This is an intentional divergence
   from RefC's behavior (all four clock ids are POSIX-guaranteed present
   on Linux since 2.6.28, so no portability loss), not a parity bug --
   see the `clock` test note above for how its `expected` reflects this.

All fixes verified against upstream RefC's actual output (not just
against what the code "should" do in the abstract) by compiling and
running each test with both backends and diffing.
