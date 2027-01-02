#!/usr/bin/env bash
# ThreadSanitizer pass over the tests that run Idris code on several
# threads (rc2/doc/hybrid-refcount.md, "Tests"). Called by verify.sh as
# its last phase; also runs on its own:
#
#   cd rc2/tests
#   source ../../env.sh && ./tsan.sh
#
# It builds its own copies of the rc2 runtime (rc2/support/rc2) and of
# rc2base's C support with -fsanitize=thread under build/tsan/, compiles
# each program below with rc2/build/exec/idris2-rc2, links them
# together, and runs each TSAN_RUNS times (default 3). Thread
# interleavings differ from run to run, so a race may show up in only
# some of them. A run fails on any "WARNING: ThreadSanitizer", when it does
# not exit 0 or when its output is not the test's saved one. The reports are
# kept in build/tsan/<name>.<run>.log, with the reason as the last line.
#
# Prints PASS/FAIL lines like verify.sh; exits non-zero on any FAIL.
# Expects idris2-rc2 already built and rc2base and control-async installed
# (verify.sh's own prerequisites).

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC2_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$RC2_DIR/.." && pwd)"
IDRIS2RC2="$RC2_DIR/build/exec/idris2-rc2"
RUNS="${TSAN_RUNS:-3}"

# shellcheck source=/dev/null
source "$REPO_DIR/env.sh"

PREFIX="$(idris2 --prefix)/idris2-0.8.0"
OUT="$SCRIPT_DIR/build/tsan"
TSAN_CFLAGS="-O1 -g -fsanitize=thread -D_GNU_SOURCE"

# name|source file
PROGRAMS=(
    "Test102MultiThreadSwitch|$SCRIPT_DIR/Test102MultiThreadSwitch/Test102MultiThreadSwitch.idr"
    "Test104ThreadStress|$SCRIPT_DIR/Test104ThreadStress/Test104ThreadStress.idr"
    "Test234RefcountSaturation|$SCRIPT_DIR/Test234RefcountSaturation/Test234RefcountSaturation.idr"
    "TestConcurrency|$REPO_DIR/libs/rc2base/tests/TestConcurrency/TestConcurrency.idr"
    "TestMVar|$REPO_DIR/libs/rc2base/tests/TestMVar/TestMVar.idr"
    "TestMultiThreadRC2|$REPO_DIR/libs/rc2base/tests/TestMultiThreadRC2/TestMultiThreadRC2.idr"
    "TestTask|$REPO_DIR/libs/control-async/tests/TestTask/TestTask.idr"
)

fails=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1${2:+ ($2)}"; fails=$((fails + 1)); }

rm -rf "$OUT"
mkdir -p "$OUT/rt" "$OUT/base"

cp "$RC2_DIR"/support/rc2/*.[ch] "$RC2_DIR"/support/rc2/Makefile "$OUT/rt/"
# The programs below are built with gcc, so the runtime is too: the batched
# refcount calls take another convention under clang (doc/batched-drops.md).
if ! make -C "$OUT/rt" CC=gcc CFLAGS="$TSAN_CFLAGS -Wall -Wno-unused-function" > "$OUT/rt.log" 2>&1; then
    fail "tsan runtime build" "see $OUT/rt.log"
    exit 1
fi

# rc2base's own Makefile, with CFLAGS replaced so it picks up the TSan
# runtime's headers.
cp "$REPO_DIR"/libs/rc2base/support/c/* "$OUT/base/"
if ! make -C "$OUT/base" CC=gcc libidris2rc2base.a \
        CFLAGS="$TSAN_CFLAGS -fPIC -w -I$OUT/rt -I$PREFIX/support/c -I." > "$OUT/base.log" 2>&1; then
    fail "tsan rc2base build" "see $OUT/base.log"
    exit 1
fi

for p in "${PROGRAMS[@]}"; do
    name="${p%%|*}"; src="${p#*|}"
    work="$OUT/$name"
    mkdir -p "$work"
    cp "$src" "$work/"
    # rc2's own C build of the program: TestTask reaches `pipe2`, declared only
    # under _GNU_SOURCE (rc2base's System.Linux.Pipe).
    if ! (cd "$work" && IDRIS2_CFLAGS="${IDRIS2_CFLAGS:-} -D_GNU_SOURCE" "$IDRIS2RC2" --cg rc2 -p control-async -p rc2base -p contrib "$(basename "$src")" -o "$name") > "$work/rc2.log" 2>&1; then
        fail "$name (tsan)" "rc2 build failed, see $work/rc2.log"
        continue
    fi
    if ! { gcc $TSAN_CFLAGS -w -c "$work/build/exec/$name.c" -o "$work/$name.o" \
               -I"$OUT/rt" -I"$PREFIX/support/c" -I"$REPO_DIR/libs/rc2base/support/c" &&
           gcc -fsanitize=thread "$work/$name.o" "$OUT/base/libidris2rc2base.a" -o "$work/$name" \
               -L"$OUT/rt" -lidris2rc2 "$PREFIX/lib/libidris2_support.a" -lgmp -lm -lpthread; } \
            > "$work/cc.log" 2>&1; then
        fail "$name (tsan)" "C build failed, see $work/cc.log"
        continue
    fi
    failed_runs=0
    for run in $(seq 1 "$RUNS"); do
        log="$OUT/$name.$run.log"
        out="$OUT/$name.$run.out"
        # TSan's shadow memory needs a fixed address layout; newer kernels
        # randomise too much of it otherwise.
        # Ten times verify.sh's TEST_TIMEOUT: TSan slows a program down a lot.
        timeout --kill-after=5 "$((${TEST_TIMEOUT:-60} * 10))" \
            setarch -R "$work/$name" > "$out" 2> "$log"
        status=$?
        # TSan makes a run with warnings exit 66.
        warnings="$(grep -c 'WARNING: ThreadSanitizer' "$log")"
        if [ "$warnings" -ne 0 ]; then
            reason="$warnings warning(s)"
        elif [ "$status" -eq 124 ] || [ "$status" -eq 137 ]; then
            reason="timed out after $((${TEST_TIMEOUT:-60} * 10))s (TEST_TIMEOUT)"
        elif [ "$status" -ne 0 ]; then
            reason="exited $status"
        elif ! cmp -s "${src%.idr}.expected" "$out"; then
            reason="output other than $name.expected"
        else
            continue
        fi
        failed_runs=$((failed_runs + 1))
        echo "$reason" >> "$log"
    done
    if [ "$failed_runs" -eq 0 ]; then
        pass "$name (tsan, $RUNS runs)"
    else
        fail "$name (tsan)" "$failed_runs of $RUNS runs failed, the last one: $reason; see $OUT/$name.*"
    fi
done

[ "$fails" -eq 0 ]
