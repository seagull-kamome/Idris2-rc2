#!/usr/bin/env bash
# Post-compile check run by verify.sh.
set -u
name="$2"
here="$(cd "$(dirname "$0")" && pwd)"
rc2="${IDRIS2RC2:-$here/../../build/exec/idris2-rc2}"
fail() { echo "FAIL  $name ($1)"; exit 0; }
work=$(mktemp -d "$1/${name}.XXXXXX") || fail "mktemp"
cd "$work" || fail "work directory"
cp "$here/$name.idr" Main.idr || fail "copy source"
compile() { "$rc2" --cg rc2 "$@" Main.idr -o sample > log 2>&1; }

compile --directive dumprcexpr --directive nocc || fail "control, see $work/log"
out=build/exec/sample
[ -s "$out.c" ] && [ -s "$out.rcexpr" ] || fail "missing control outputs"
# The first line records the directives of each invocation.
tail -n +2 "$out.rcexpr" > control
[ -s control ] || fail "empty control"
mv build reference || fail "move control"
compile --directive ironly || fail "ironly, see $work/log"
tail -n +2 "$out.rcexpr" | cmp -s control - || fail "different final IR"
for f in "$out" "$out.c" "$out.o" "$out.cmd"; do
    [ ! -e "$f" ] || fail "unexpected $f"
done
echo "PASS  $name (same final IR without C)"

for flag in writecc staticlib sharedlib; do
    if compile --directive ironly --directive "$flag" || ! grep -q ironly log; then
        fail "ironly with $flag, see $work/log"
    fi
done
rm "$out.rcexpr" && mkdir "$out.rcexpr" || fail "block dump"
if compile --directive ironly || ! grep -Fq sample.rcexpr log; then
    fail "unwritable dump, see $work/log"
fi
echo "PASS  $name (incompatible options and unwritable dump rejected)"
