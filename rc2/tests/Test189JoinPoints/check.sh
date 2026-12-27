#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# rc2/doc/join-points.md: in `walk`, inlined into `main`'s memoized body,
# the copies end in `continue loop`, and the join point is inside the loop.
# `finish` has no loop. Each join point takes at least two jumps.
dump="$TMP/${name}_rc2.rcexpr"
counts="$(awk '
    /^def / { name = $2; loop[name] = 0 }
    /^ *loop \[/ { loop[name] = 1 }
    /^ *join j[0-9]+ / { if (loop[name]) inLoop++; else outside++ }
    /^ *jump j[0-9]+ / { jumps++ }
    END { printf "%d %d %d", inLoop, outside, jumps }' "$dump")"
read -r inLoop outside jumps <<< "$counts"
if [ "$inLoop" -ge 1 ] && [ "$outside" -ge 1 ] && [ "$jumps" -ge $((2 * (inLoop + outside))) ]; then
    pass "$inLoop join point(s) in a loop, $outside outside one, $jumps jumps"
else
    fail "$inLoop join point(s) in a loop, $outside outside one, $jumps jumps (want >= 1 each, two jumps per join point) in $dump"
fi
# A native free local is passed as a native parameter.
if grep -qE '^ *join j[0-9]+ .*Native Int' "$dump"; then
    pass "a Native Int free local is a native parameter"
else
    fail "no join point takes a Native Int parameter in $dump"
fi
# `pick`: two join points at one place, whose bodies share a C block, so no two of
# their `let`s may bind the same local (the second would redefine it).
shared="$(awk '
    /^def / { split("", seen); bodies = 0; afterJoin = 0 }
    /^ *join j[0-9]+ / { if (afterJoin) pairs++; afterJoin = 1; next }
    { afterJoin = 0 }
    /^ *at j[0-9]+ ->/ { bodies = 1 }
    bodies && /^ *let v[0-9]+ / { if ($2 in seen) twice++; seen[$2] = 1 }
    END { printf "%d %d", pairs, twice }' "$dump")"
read -r pairs twice <<< "$shared"
if [ "$pairs" -ge 1 ] && [ "$twice" -eq 0 ]; then
    pass "join points at one place bind different locals"
else
    fail "$pairs pair(s) of join points at one place (want >= 1), $twice local(s) bound again in a join point's body (want 0) in $dump"
fi
