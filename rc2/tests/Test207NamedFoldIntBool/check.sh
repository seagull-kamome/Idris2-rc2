#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
# NamedFold (rc2/doc/named-fold.md, "An `Int` 0/1 as a `Bool`"): no `case` on an `Int` 0/1
# literal with `Bool` alternatives is left in the named dump.
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
tests="$here/.."
on="$TMP/${name}_named"

if ! ( cd "$tests" && "$rc2" --cg rc2 --directive dumpnamed "$name/$name.idr" -o "$on" ) > "$on.log" 2>&1 || [ ! -f "$on.named" ]; then
    fail "dumpnamed build failed, see $on.log"
    exit 0
fi

if ! grep -qE '%constcase [01]:B8 ' "$on.named"; then
    fail "no Bool case at all in $on.named"
elif grep -qE '%case [01] \[\(%constcase [01]:B8 ' "$on.named"; then
    fail "a Bool case on an Int 0/1 is left in $on.named"
else
    pass "a Bool case on an Int 0/1 is folded"
fi
