# Plain reference counting until the program goes multi-threaded

Status: implemented (2026-09-27). The escape analysis at the end was
measured and not pursued. The original motivation is in `TODO.md`
("thread-local-awareなdup/dop").

## Problem

Every `dup`/`drop` is an atomic read-modify-write (`concurrency.md`,
"atomic refcount"), even in a program that never starts a thread. With
every refcount operation plain instead, refcount-heavy code runs 25-30%
faster:
- `idris2-missing-containers`: 8.07s to 6.16s;
- `sort`: 3.19s to 2.37s.

## Design

### One process-wide flag

`bool idris2rc2_threaded`, false at start, says that the program may
run Idris code on more than one thread.

- **While it is false,** every refcount operation is plain.
- **Once it is true,** they are atomic, exactly as today.
- **It is set, never cleared.**

It is set in exactly these places:
1. **The runtime's own thread starts:** `refc_fork`, and rc2base's
   `forkJoin` and anything built on them (`TaskWorker`). Each sets it
   before `pthread_create`.
2. **By hand, for threads the runtime never sees.** For example, a C
   library that starts a thread and applies an Idris closure. The
   program calls `System.GC.RC2.enableMultiThreading` once, or
   `idris2rc2_enableMultiThreading()` from C, before such a thread can
   touch an Idris value.
3. **From startup,** with `%cg rc2 multithreaded` / `--directive
   multithreaded`. This is for a program whose foreign libraries start
   threads during initialisation, or that would rather not think about
   it at all.

No per-object marking and no per-function annotations. There is one
switch, and the only obligation it puts on a program is 2: say it once,
before the first thread the runtime cannot see.

### Why switching at run time is sound

Before the flag is set, only one thread runs Idris code, so plain
operations are race-free. The flag is set on that thread, before the
second thread starts. `pthread_create`, and any hand-off a C library
uses to start its own thread, synchronises the two threads, so the new
thread sees the flag already set. So does every count written before
it. From then on every operation is atomic.

The flag is a plain `bool`. It is written once, before any other thread
exists, and only read afterwards, so reading it needs no atomics.

### The spin locks follow the same flag

`IORef`, `IOArray` and `Lazy` guard their slot with `idris2rc2_spin_lock`
(`idris2rc2_util.h`). While the flag is false, lock and unlock return at
once: no second thread exists to race, and the runtime's own `fork` sets
the flag outside every locked section. A section only loads, stores and
`dup`s; the `drop` of the old value stays after the unlock, so that a
teardown never runs under the lock. Before this, every `readIORef` and
`writeIORef` of a single-threaded program paid a lock-prefixed `xchg` (x86).

The obligation of case 2 above covers the locks too: set the flag by hand
only before the foreign thread can run Idris code. If the flag came up while
the main thread was inside a locked section, that section would have skipped
its lock but its unlock would release a lock held by the other thread.

### Header: a union

The count stays one 16-bit field, reachable two ways:

```c
typedef struct {
  union {
    _Atomic uint16_t refCount; // once idris2rc2_threaded
    uint16_t rc;               // before: plain loads and stores
  };
  uint8_t tag;
  uint8_t reserved;
} IDRIS2RC2_Header;
```

Every plain access goes through `rc`, including the `REFCOUNT_MAX`
checks and `isUnique` before the switch. That matters. A first
prototype kept the field `_Atomic` and used relaxed loads and stores
for the plain path. It got only half the gain: `missing-containers`
went from 8.07s to 7.08s, where fully plain is 6.16s. GCC does not
combine or reorder accesses to an `_Atomic` object, even relaxed ones.

### Runtime operations

Two helpers in `idris2rc2_memory.h` carry the check. Each tests the
flag once, then does the whole update, `REFCOUNT_MAX` check included,
either plainly or atomically:

| Helper | Once the flag is up |
|---|---|
| `idris2rc2_dup(v)` | relaxed load, relaxed compare-and-swap |
| `idris2rc2_rc_release(h)` | relaxed load, release compare-and-swap, acquire load at zero; true if it was the last reference |

Why a compare-and-swap and not an add or a subtract: `concurrency.md`, "The
count at REFCOUNT_MAX".

Every refcount update in the runtime goes through them, including
`rt.c`'s:
- `dup`, `drop`, `releaseLast`;
- the closure `trampoline` and `tailcallApplyClosure`.

A first version had four helpers: load, add, subtract, acquire. `dup`
and `drop` then tested the flag twice, once for the `REFCOUNT_MAX` check
and once for the update. That cost `missing-containers` 1.5 points
(-14.9% instead of -16.4%).

Apart from `dup_n`'s own flag-down path, only three places touch `rc`
directly, each on an object no other thread can reach:
- a fresh allocation;
- the small-integer cache's one-time initialisation;
- the `VERIFY`s on a value already proven unique.

The CAS loops run only when the flag is up. `isUnique` does an
acquire load when the flag is up, and a plain load otherwise.

**The acquire before a teardown is a load, not a fence.** It used to be
`atomic_thread_fence(memory_order_acquire)`. ThreadSanitizer does not
model fences, so it reported every teardown that followed another
thread's release-decrement as a race: 6 of 45 runs of the
pre-existing runtime, 186 warnings over 50 runs of this one. An acquire
load of the same count is equivalent, costs one load of a line already
in cache, and TSan understands it: 0 warnings over 50 runs.

**The `REFCOUNT_MAX` checks are part of the helpers.** A first version
read `rc` directly there. Once other threads were running,
those plain reads raced with the atomic updates: TSan reported 1,289
races in one run of rc2base's `TestMVar`.

**What the compare-and-swap costs (2027-01-01).** Against `fetch_add` and
`fetch_sub` after a load, nothing that stands out of the noise (4 cores,
gcc 13, medians or means of pairs run side by side):
- the self-built compiler building `rc2.ipkg` without the C compiler, flag
  down: 188.7 s before, 188.9 s after (3 pairs, each within 3.4%);
- the same with the flag up from the start: 281.5 s and 281.5 s (3 pairs, each
  within 2.1%);
- a `dup` and a `drop` of one string: 19.5 ns and 19.5 ns on one thread, 478 ns
  and 502 ns with four threads on the same string (runs spread from 296 to 534).

With several threads on one value, both versions spend their time moving its
cache line between cores; both already loaded the count before the update. The
text of the compiler grows by 1.4%.

## Measurements (2026-09-27)

Each program's generated C was linked against:
- the runtime before this change (atomic);
- a runtime with every refcount operation plain;
- the runtime as implemented.

Each figure is the best of 3 runs.

| | atomic (before) | all plain | implemented |
|---|---|---|---|
| `idris2-missing-containers` | 8.11s | 6.18s (-24%) | 6.78s (-16%) |
| `sort`, 1M `Int`s | 3.17s | 2.38s (-25%) | 2.45s (-23%) |
| closures, 1M x 20 | 3.66s | 2.60s (-29%) | 2.69s (-27%) |
| map/filter, 300k x 50 | 7.31s | 6.69s (-8%) | 6.71s (-8%) |
| BenchKnownCon | 0.76s | 0.57s | 0.57s |
| BenchClosureChain | 0.17s | 0.10s | 0.10s |
| BenchPushCon | 0.31s | 0.22s | 0.24s |

- The micro-benchmarks keep almost all of the gain.
- On `missing-containers`, the flag costs 7% more instructions and 8%
  more cycles than all-plain. That is one load and test per refcount
  operation, in a program with a large generated body.
- Map/filter is bound by the input list's cache misses and `malloc`,
  not by counting.

Two variants did not help:
- gating only the updates, and leaving the fences and `dup_n`
  unconditional;
- moving the atomic path out of line (`noinline, cold`), which was
  slightly slower on the micro-benchmarks.

## Escape analysis: fixed plain operations (later)

The remaining cost is the check itself. A value that provably never
becomes reachable from another thread can take a plain `dup`/`drop`
with no check at all, whatever the flag says. Such a value is:
- a cell this function builds (`RCon`, a closure);
- used only within the function, by field reads and `case`;
- never passed to a call, stored into another object, or returned.

Such an object is only ever reached by one thread. It stays correct
even if the flag is raised meanwhile, since that thread is the only
one updating its count. Emit writes `idris2rc2_dup_local` /
`idris2rc2_drop_local` for it.

`TODO.md` already notes the catch: most such values are unboxed or
eliminated by the existing constructor escape analysis
(`constructor-escape-analysis.md`). The ceiling is the gap between the
last two columns above: 8 points on `missing-containers`. Measure how
much of it the analysis reaches before building it.

**Measured (2026-09-27): an intra-procedural analysis is not worth
building.** Counted on the final RCExp, over every `dup`, `drop` and
`postDrop`:

| | sites | on a cell built in the same function | of which never leaves it |
|---|---|---|---|
| idris2-lsp | 297,911 | 4,063 | 57 |
| `missing-containers` | 806 | 10 | 0 |

"Leaves" means passed to a call, stored in a field, returned,
loop-carried or aliased. Such cells are already gone: unboxed, or
folded by the constructor escape analysis. Almost every `dup`/`drop`
acts on a value the function received as a parameter or read out of
one, a list cell that `map` drops, for example. Fixing those to plain
operations would need:
- a whole-program analysis of which values can reach one of the
  runtime's escape points (`fork`, `Channel`, a shared `IORef`, FFI, a
  CAF);
- a clone of each callee for callers whose arguments are known to be
  thread-local.

**Measured (2026-09-27): chaining through parameters is not worth it
either.** A rough whole-program estimate:
- values that may alias or contain each other are joined: aliases,
  constructor fields, `case` binders, arguments and parameters,
  results, loop parameters;
- a group touching FFI, closure application, a CAF, a primitive, or a
  function also used as a closure may be shared;
- no cloning.

It finds 15,768 of idris2-lsp's 297,911 sites (5.3%). 7,737 of its
17,870 functions are also partially applied, so their parameters have
unknown callers. On `missing-containers` it finds 283 of 806 sites. The
236 of them that could be located in the generated C were made plain by
hand:

| `missing-containers` | time |
|---|---|
| as implemented | 6.48s |
| those sites plain | 6.37s (-1.7%) |
| every refcount operation plain | 5.95s |

That recovers a fifth of the gap, before whatever a sound
implementation would have to give up. Not pursued; the allocator is
the larger remaining cost.

## API

rc2base, `System.GC.RC2`, next to `unsafeGCDup`/`unsafeGCDrop`:

```idris
||| Switches rc2's reference counting to atomic operations, for good.
||| Call it once before starting a thread the runtime does not know
||| about, one that will touch Idris values (a C library's thread
||| running an Idris callback). `fork`/`forkJoin` already do it.
export enableMultiThreading : IO ()

||| Whether reference counting is atomic yet.
export isMultiThreaded : IO Bool
```

C code gets `idris2rc2_enableMultiThreading()` and `idris2rc2_threaded`
in `idris2rc2_memory.h`.

## Tests

- `Test102MultiThreadSwitch`: the flag is down at start, and up after
  `fork`. Also under valgrind.
- `Test103MultiThreadedDirective`: it is up at start under `%cg rc2
  multithreaded`.
- rc2base `TestMultiThreadRC2`: it is up after `enableMultiThreading`,
  and a `forkJoin` afterwards still works.
- `Test104ThreadStress`: eight `forkJoin` threads map over one shared
  2,000-element list and return new lists, dropped on the main thread.

**ThreadSanitizer: `tests/tsan.sh`**, run as `verify.sh`'s last phase
(`--no-tsan` skips it). It builds the runtime and rc2base's C with
`-fsanitize=thread`, links them with the generated C of these programs,
and fails on any TSan warning, a wrong output or a status other than 0:
- `Test102`, `Test104` and `Test234`;
- rc2base's `TestConcurrency`, `TestMVar` and `TestMultiThreadRC2`;
- control-async's `TestTask`.

Each runs `TSAN_RUNS` times (default 3), since a race may show up in
only some interleavings. Over 10 runs each they produced no warnings;
the pre-existing runtime had fence false positives in 6 of 45 runs (see
"Runtime operations").

## Measurements of the atomic cost (2026-09-27)

Moved from `TODO.md`. (Japanese: `ja/hybrid-refcount.md`.)

The same generated C was linked against several runtimes (minimum of three runs):

| Benchmark | atomic (as it was) | all non-atomic | global flag + union |
|---|---|---|---|
| idris2-missing-containers | 8.06s | 6.20s (-23%) | 6.68s (-17%) |
| `sort`, 1M elements | 3.17s | 2.37s (-25%) | 2.44s (-23%) |
| 1M closures x 20 | 3.67s | 2.61s (-29%) | 2.72s (-26%) |
| map/filter, 300k elements x 50 | 7.31s | 6.70s (-8%) | 6.71s (-8%) |

- The outputs all match. Code that does a lot of reference counting gets 25-30% faster, nearly across the board.
- A per-object shared flag cannot be set reliably in practice, so it was not taken. A process-wide
  "multi-threaded" flag, raised once, switches instead.
- A prototype that kept `refCount` `_Atomic` and read and wrote it relaxed gave only half the gain. Making it a
  union with a plain `uint16_t`, and sending every non-atomic access through that, improves it a lot.
- Implemented (2026-09-27): the process-wide flag, as described above. missing-containers -16%, `sort` -23%.
- Left: an escape analysis that pins variables known not to escape to the non-atomic operations. The upper
  bound is 8 points on missing-containers (the gap to all-non-atomic). An analysis closed within one function
  pins only 57 of 297,911 sites in idris2-lsp, which is pointless (measured in the section above). A useful
  one would need a whole-program analysis that follows values that can escape to a thread across functions,
  and copies of functions for callers whose arguments stay on their thread.
- A coarse whole-program analysis chained through function arguments (no copying) was also estimated: 5.3% of
  sites in idris2-lsp, and pinning those on missing-containers goes from 6.48s to 6.37s (-1.7%), closing only a
  fifth of the gap to all-non-atomic (5.95s). Abandoned.
