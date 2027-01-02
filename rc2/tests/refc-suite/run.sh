#!/usr/bin/env bash
# Runs every ported RefC regression test (originally from
# idris2-src/tests/refc/*) against the rc2 backend and diffs the output
# against the (mostly unmodified) upstream `expected` files. See
# rc2/tests/refc-suite/README.md for what was ported, skipped, and why.
#
# Per-test optional hooks (both run inside that test's own subshell, so
# nothing leaks to sibling tests): `prebuild.sh` (executed, before
# anything else -- builds a companion C project the test's own .idr
# links against) and `envsetup.sh` (sourced, right after -- for env
# vars the idris2-rc2 invocation and the compiled binary's own run both
# need, e.g. ccompilerArgs's CFLAGS/LDFLAGS/LDLIBS/LD_LIBRARY_PATH).
#
# Usage: source ../../../env.sh first, then run this from inside a
# nix-shell providing gcc/gmp/pkg-config (or wrap the whole thing, as the
# examples in README.md do).
set -u

SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDRIS2RC2="${IDRIS2RC2:-$SUITE_DIR/../../build/exec/idris2-rc2}"

pass=0
fail=0
failed_names=()

for dir in "$SUITE_DIR"/*/; do
    name="$(basename "$dir")"
    [ -f "$dir/expected" ] || continue

    idr_file="$(find "$dir" -maxdepth 1 -name '*.idr' | head -n1)"
    if [ -z "$idr_file" ]; then
        echo "SKIP  $name (no .idr file)"
        continue
    fi

    exename="test"
    [ -f "$dir/exename" ] && exename="$(cat "$dir/exename")"

    pkg_flags=()
    if [ -f "$dir/pkgs" ]; then
        while read -r p; do
            [ -n "$p" ] && pkg_flags+=(-p "$p")
        done < "$dir/pkgs"
    fi

    (
        cd "$dir" || exit 1
        # Optional pre-build hook: builds a companion C project a test's
        # own .idr links against (e.g. ccompilerArgs's library/) before
        # idris2-rc2 ever runs.
        if [ -f prebuild.sh ]; then
            if ! bash prebuild.sh > prebuild.log 2>&1; then
                echo "FAIL  $name (prebuild failed, see $dir/prebuild.log)"
                exit 1
            fi
        fi
        # Optional env-setup hook: sourced (not executed) so its own
        # `export`s reach the idris2-rc2 invocation and the compiled
        # binary's own run below, scoped to this one test's subshell.
        if [ -f envsetup.sh ]; then
            source envsetup.sh
        fi
        rm -rf build
        idr_basename="$(basename "$idr_file")"
        if ! "$IDRIS2RC2" --cg rc2 --directive dumprcexpr "${pkg_flags[@]}" "$idr_basename" -o "$exename" > compile.log 2>&1; then
            echo "FAIL  $name (compile error, see $dir/compile.log)"
            exit 1
        fi

        # TEST_TIMEOUT (verify.sh's, default 60s) bounds every run; 124 is
        # `timeout` stopping it, 137 having to kill it as well. Any other
        # status than 0 becomes a line of the output, which `expected` lacks.
        limit="${TEST_TIMEOUT:-60}"
        timed_out=0
        actual_out=""
        run_once() { # run_once <the program's arguments...>
            local out status
            out="$(timeout --kill-after=5 "$limit" ./build/exec/"$exename" "$@" 2>&1)"
            status=$?
            actual_out="${actual_out}${out}
"
            case $status in
                0) ;;
                124|137) timed_out=1 ;;
                *) actual_out="${actual_out}exited $status
" ;;
            esac
        }
        if [ -f runs ]; then
            while read -r run_args; do
                # shellcheck disable=SC2086
                run_once $run_args
            done < runs
        else
            run_once
        fi
        if [ "$timed_out" -eq 1 ]; then
            echo "FAIL  $name (timed out after ${limit}s, TEST_TIMEOUT)"
            exit 1
        fi
        # Optional post-run hook: some upstream tests inspect a file the
        # program wrote (e.g. buffer's `base64 testWrite.buf`) rather than
        # just diffing stdout. If present, its stdout is appended to the
        # captured output before diffing against `expected`.
        if [ -f postrun.sh ]; then
            post_out="$(bash postrun.sh 2>&1)"
            actual_out="${actual_out}${post_out}
"
        fi
        printf '%s' "$actual_out" > actual.out

        if diff -u expected actual.out > diff.log 2>&1; then
            echo "PASS  $name"
            rm -f compile.log diff.log actual.out prebuild.log
            exit 0
        else
            echo "FAIL  $name (output mismatch, see $dir/diff.log)"
            exit 1
        fi
    )
    if [ $? -eq 0 ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        failed_names+=("$name")
    fi
done

echo
echo "== $pass passed, $fail failed =="
if [ "$fail" -gt 0 ]; then
    echo "Failed: ${failed_names[*]}"
    exit 1
fi
