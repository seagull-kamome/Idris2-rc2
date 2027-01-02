#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./Test239CseActions/check.sh build Test239CseActions
#
# Of the definitions CSE made, only the two without an effect are shared. Then the same kind of
# program with `--inc rc2` (rc2/doc/incremental-compile.md), where rc2 runs CSE itself for one module.
# The module's object and those of `Builtin` and `PrimIO` must be there: with one missing the link
# would fall back to a whole-program build.
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

shared="$(grep -c 'memoize {csegen:' "$TMP/${name}_rc2.rcexpr")"
if [ "$shared" -eq 2 ]; then
    pass "the two terms without an effect are shared"
else
    fail "expected two shared terms of CSE, found $shared"
fi

here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
work="$TMP/${name}_inc"
rm -rf "$work" && mkdir -p "$work"
cp "$here"/IncMain.idr "$here"/../Test238CNames/inc/*.idr "$work/"
if ! ( cd "$work" && "$rc2" --cg rc2 --inc rc2 --no-prelude IncMain.idr -o inc ) > "$work/inc.log" 2>&1; then
    fail "incremental build failed, see $work/inc.log"
elif grep -q 'error:' "$work/inc.log" || [ "$(find "$work/build/ttc" -name '*.o' | wc -l)" -ne 3 ]; then
    fail "a module did not compile incrementally, see $work/inc.log"
elif [ "$("$work/build/exec/inc" | tr '\n' ' ')" = "x b c y b c two draws " ]; then
    pass "incremental build: every call runs the whole action"
else
    fail "incremental build: wrong output, run $work/build/exec/inc"
fi
