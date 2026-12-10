#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

ir="$TMP/${name}_rc2.rcexpr"
[ -f "$ir" ] || { fail "no IR dump $ir"; exit 0; }

# `eqT`'s tails are bare Integer and String comparisons.
if grep -qE "^def \{idris2rc2_worker_Main_eqT[:_].* ret= Native Bits8 " "$ir"; then
    pass "a function returning bare comparisons is a Bool worker"
else
    fail "no ret= Native Bits8 worker for Main.eqT in $ir"
fi

# No comparison is bound Boxed.
boxed="$(awk '
    /^ *let v[0-9]+ : Boxed =$/ { pending = 1; next }
    pending && /^ *op (<|<=|==|>=|>)[A-Za-z0-9]+ / { n++ }
    { pending = 0 }
    END { print n + 0 }
' "$ir")"
if [ "$boxed" = "0" ]; then
    pass "no comparison bound Boxed"
else
    fail "$boxed comparison(s) bound Boxed in $ir"
fi
