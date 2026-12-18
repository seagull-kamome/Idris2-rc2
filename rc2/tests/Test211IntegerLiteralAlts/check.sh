#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# Each wide alternative compares with its literal's static.
c="$TMP/${name}_rc2.c"
alts="$(grep -cE 'idris2rc2_eq_Integer_raw\([a-z_0-9]+, \(\(IDRIS2RC2_Value\*\)&idris2rc2_constant_Integer_' "$c" || true)"
if [ "$alts" -ge 3 ]; then
    pass "$alts wide alternative(s) compared with a static"
else
    fail "$alts wide alternative(s) compared with a static (want at least 3) in $c"
fi
