#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./Test238CNames/check.sh build Test238CNames
#
# The same modules built with `--inc rc2` (rc2/doc/incremental-compile.md): a module is compiled
# without seeing which names another one has, and both must give a function the same C name. The link
# takes each module's object, of `Builtin` and `PrimIO` too (`inc/`): with one missing it would fall
# back to a whole-program build, which would hide a difference.
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
work="$TMP/${name}_inc"
rm -rf "$work" && mkdir -p "$work/$name"
cp "$here"/Names.idr "$here"/Report.idr "$work/$name/"
cp "$here"/IncMain.idr "$here"/inc/*.idr "$work/"
if ! ( cd "$work" && "$rc2" --cg rc2 --inc rc2 --no-prelude IncMain.idr -o inc ) > "$work/inc.log" 2>&1; then
    fail "incremental build failed, see $work/inc.log"
elif grep -q 'error:' "$work/inc.log" || [ "$(find "$work/build/ttc" -name '*.o' | wc -l)" -ne 5 ]; then
    fail "a module did not compile incrementally, see $work/inc.log"
elif "$work/build/exec/inc" | diff - "$here/$name.expected" > "$work/inc.diff"; then
    pass "incremental build: modules compiled apart agree on the C names"
else
    fail "incremental build: the output differs, see $work/inc.diff"
fi
