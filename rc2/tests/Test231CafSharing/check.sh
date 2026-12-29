#!/usr/bin/env bash
# Called by verify.sh. Inspect named trees before RC lowering can hide the difference.
set -u
tmp="$1"
name="$2"
here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

for mode in default nocafeval staticeval; do
    out="$tmp/$name.$mode"
    flags=()
    if [ "$mode" != default ]; then flags=(--directive "$mode"); fi
    if ! (cd "$here/.." && "$rc2" --cg rc2 --directive dumpnamed "${flags[@]}" "$name/$name.idr" -o "$out") \
            > "$out.log" 2>&1 || [ ! -s "$out.named" ]; then
        fail "could not build $mode, see $out.log"
        exit 0
    fi
    if "$out" > "$out.stdout" && cmp -s "$out.stdout" "$here/$name.expected"; then
        pass "same values with $mode"
    else
        fail "wrong result with $mode"
    fi
done

body() { sed -n "s/^Main\\.$1 = \\[\\]: //p" "$tmp/$name.$2.named"; }

if [ "$(body level5 default)" = 252000 ] && body level5 nocafeval | grep -q 'Main.walk'; then
    pass "each level uses the value of the preceding CAF"
else
    fail "expected level5 to fold only with CAF evaluation"
fi
if body twice default | grep -q 'Main.viaIO' && body viaIO default | grep -q 'unsafePerformIO' &&
   body evens default | grep -q 'Main.odds' && body odds default | grep -q 'Main.evens'; then
    pass "refused dependency and delayed cycle stay at run time"
else
    fail "missing dependency or stream edge"
fi
