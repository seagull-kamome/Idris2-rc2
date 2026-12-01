#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# A worker takes no NULL-typed parameter (doc/null-params.md, "Out of the
# worker's signature"): none in the dump's worker definitions, none in a
# worker's C signature (a wrapper keeps its arity, its world now a native
# `IDRIS2RC2_World *`). The world and the erased length index of this test
# are all NULL-typed,
# so with `--directive nodropnullparams` both counts are above zero.
inDump="$(grep '^def .*worker=True' "$TMP/${name}_rc2.rcexpr" | grep -c 'Native %World\|Native Erased' || true)"
inC="$(awk '/^[A-Za-z]/ { w = ($0 ~ / \*?idris2rc2_worker_/); next } /^\{/ { w = 0 } w && /^[,(] *IDRIS2RC2_World \* var_/ { n++ } END { print n + 0 }' "$TMP/${name}_rc2.c")"
workers="$(grep -c '^def .*worker=True' "$TMP/${name}_rc2.rcexpr" || true)"
if [ "$workers" -ge 1 ] && [ "$inDump" = "0" ] && [ "$inC" = "0" ]; then
    pass "Drop NULL parameters -- $workers worker(s), none takes the world or an erased value"
else
    fail "$inDump worker(s) in the dump and $inC C parameter(s) still take a NULL-typed value in $TMP/${name}_rc2.rcexpr"
fi
