#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# doc/struct-return.md, "Calls whose case is not the next expression":
# `twoCases` cases on the same struct result in two branches, and
# `caseAndDrop` cases on the result in one let while the cell's drop
# follows it -- every such site cases on the struct's fields directly
# (standsFor/structBody), with no boxed re-creation in between.
dump="$TMP/${name}_rc2.rcexpr"

two="$(awk '/^def \{idris2rc2_worker_Main_twoCases:/{p=1;next} /^def /{p=0} p' "$dump")"
var="$(printf '%s\n' "$two" | sed -n 's/^ *let \(v[0-9]*\) : Ret1:1=Int =.*/\1/p')"
cases="$(printf '%s\n' "$two" | grep -c "case $var of" || true)"
boxed="$(printf '%s\n' "$two" | grep -c 'con Prelude\.Types' || true)"
if [ -n "$var" ] && [ "$cases" = "2" ] && [ "$boxed" = "0" ]; then
    pass "twoCases cases on step's struct in both branches"
else
    fail "twoCases has $cases cases on '$var' and $boxed re-boxings, want 2 and 0, in $dump"
fi

drop="$(awk '/^def \{idris2rc2_worker_Main_caseAndDrop:/{p=1;next} /^def /{p=0} p' "$dump")"
dvar="$(printf '%s\n' "$drop" | sed -n 's/^ *let \(v[0-9]*\) : Ret1:1=Int =.*/\1/p')"
dcases="$(printf '%s\n' "$drop" | grep -c "case $dvar of" || true)"
dboxed="$(printf '%s\n' "$drop" | grep -c 'con Prelude\.Types' || true)"
if [ -n "$dvar" ] && [ "$dcases" = "1" ] && [ "$dboxed" = "0" ]; then
    pass "caseAndDrop's dropped cell becomes a case over the struct"
else
    fail "caseAndDrop has $dcases cases on '$dvar' and $dboxed re-boxings, want 1 and 0, in $dump"
fi

# The stored site stays boxed: `keepStored` conses the result, so its
# four call sites in main re-create the constructor around the struct.
main="$(awk '/^def \{__mainExpression:0\}/{p=1;next} /^def /{p=0} p' "$dump")"
lets="$(printf '%s\n' "$main" | grep -c ': Ret1:1=Int =' || true)"
stored="$(printf '%s\n' "$main" | grep -c 'con Prelude\.Types\.Right' || true)"
if [ "$lets" = "4" ] && [ "$stored" = "4" ]; then
    pass "keepStored's four stored sites stay boxed"
else
    fail "main has $lets struct lets and $stored stored re-boxings, want 4 and 4, in $dump"
fi