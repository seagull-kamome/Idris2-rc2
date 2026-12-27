#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# The hole reference (rc2/doc/trmc.md, "The hole is an address"): every
# `fill` stores through a native `Int`, so no hole is `dup`ed or `drop`ped.
# TrmcHoles' `alternate` has holes at field 1 of `A` and field 0 of `B`,
# both reached through the same fill. Inlining moves its loop into `main`,
# so this looks at the whole dump.
dump="$TMP/${name}_rc2.rcexpr"
boxedHoles="$(awk '
    { s = $0; while (match(s, /v[0-9]+:Native Int"/)) { native[substr(s, RSTART, index(substr(s, RSTART), ":") - 1)] = 1; s = substr(s, RSTART + RLENGTH) } }
    /^ *fill v[0-9]+ = / { fills++; hole[fills] = $2 }
    END { for (i = 1; i <= fills; i++) if (!(hole[i] in native)) bad++; print bad + 0 "/" fills + 0 }
' "$dump")"
case "$boxedHoles" in
    0/0) fail "TRMC: no fill in $dump" ;;
    0/*) pass "TRMC: ${boxedHoles#0/} fill(s), every hole a native address" ;;
    *) fail "TRMC: $boxedHoles fill(s) through a Boxed hole in $dump" ;;
esac
if grep -qE '^ *hole v[0-9]+ \. 0$' "$dump" && grep -qE '^ *hole v[0-9]+ \. 1$' "$dump"; then
    pass "TrmcHoles: holes at fields 0 and 1"
else
    fail "TrmcHoles: want holes at both field 0 and field 1 in $dump"
fi

# A fill returns unit, C `NULL`, which annotate does not count
# (RC.alwaysUnboxedBoxedLocalsR): no `let` bound to a fill is dropped.
nullDrops="$(awk '
    /^ *let v[0-9]+ : Boxed =$/ { x = $2; st = 1; next }
    st == 1 { st = ($0 ~ /^ *fill /) ? 2 : 0; next }
    st == 2 { s = $0; sub(/^ */, "", s); if (s == "drop [" x "]") bad++; st = 0 }
    END { print bad + 0 }
' "$dump")"
if [ "$nullDrops" = "0" ]; then
    pass "TRMC: no fill result is dropped"
else
    fail "TRMC: $nullDrops fill result(s) dropped in $dump"
fi
