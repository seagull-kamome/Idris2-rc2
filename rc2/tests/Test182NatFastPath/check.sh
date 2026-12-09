#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
# Upstream's `%transform "isLTENat"` and "lteNat" (Data.Nat) leave no call of the recursive
# Data.Nat.isLTE and lte, the ones passed as functions included.
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

ir="$TMP/${name}_rc2.rcexpr"

[ -f "$ir" ] || { fail "no IR dump $ir"; exit 0; }
calls="$(grep -cE "Data\.Nat\.(isLTE|lte)[ \]]" "$ir")"
if [ "$calls" = "0" ]; then
    pass "no reference to the recursive isLTE and lte"
else
    fail "$calls reference(s) to the recursive Data.Nat.isLTE/lte in $ir"
fi
