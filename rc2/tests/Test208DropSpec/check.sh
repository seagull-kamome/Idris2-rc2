#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# The output alone cannot tell whether a unique cell's shell was freed on
# its own, so count the offers in Main.countChars (or its worker) in the dump: the `::`
# and the pair are taken apart and build nothing, so each gets an offer
# released at once (rc2/doc/reuse-analysis.md, "Unpacking a unique
# scrutinee"), and none with `--directive nodropspec`.
offers() {  # dump -> number of reuseOffer lines in Main.countChars
    awk '/^def / { f = ($2 ~ /Main[._]countChars/) } f && /reuseOffer/ { n++ } END { print n + 0 }' "$1"
}

dump="$TMP/${name}_rc2.rcexpr"
on="$(offers "$dump")"
if [ "$on" -ge 2 ]; then
    pass "Main.countChars offers both the :: and the pair ($on offers)"
else
    fail "Main.countChars has $on offers, expected at least 2, in $dump"
fi

rc2="$(cd "$(dirname "$0")/../.." && pwd)/build/exec/idris2-rc2"
src="$(cd "$(dirname "$0")" && pwd)/$name.idr"
off="$TMP/${name}_nodropspec"
if "$rc2" --cg rc2 --directive dumprcexpr --directive nodropspec "$src" -o "$off" \
        > "$off.log" 2>&1 && [ -f "$off.rcexpr" ]; then
    n="$(offers "$off.rcexpr")"
    if [ "$n" = "0" ]; then
        pass "nodropspec -- no offer left in Main.countChars"
    else
        fail "nodropspec still leaves $n offers in Main.countChars"
    fi
else
    fail "nodropspec compile failed, see $off.log"
fi
