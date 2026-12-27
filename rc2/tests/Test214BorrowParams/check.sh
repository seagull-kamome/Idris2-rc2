#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
on="$TMP/${name}_rc2.rcexpr"
off="$TMP/${name}_noborrowparams"

if [ ! -f "$on" ]; then
    fail "no IR dump $on"
    exit 0
fi

# Each of these workers has a borrowed twin (rc2/doc/borrow-params.md).
missing=""
for f in eq_eq_Eq_Ty allBig evens odds samePair; do
    grep -qE "^def \{idris2rc2_worker_.*${f}.*_borrowed:" "$on" || missing="$missing $f"
done
if [ -z "$missing" ]; then
    pass "borrowed twins"
else
    fail "no borrowed twin for:$missing"
fi

# A borrowed body owns nothing.
owned="$(awk '/^def /{b = ($0 ~ /_borrowed:/ && $0 ~ /^def [^ ]*_borrowed:/)} b && /^ *(dup|drop|free|reuseOffer|releaseReuse) /' "$on")"
if [ -z "$owned" ]; then
    pass "no refcount operation in a borrowed body"
else
    fail "refcount operations in a borrowed body: $(echo "$owned" | head -1)"
fi

if grep -qE '^ *stackcon ' "$on"; then
    pass "a constructor that is only lent is built in the frame"
else
    fail "probe's MkP is not built in the frame"
fi

if ! "$rc2" --cg rc2 --directive dumprcexpr --directive noborrowparams "$here/$name.idr" -o "$off" \
        > "$off.log" 2>&1 || [ ! -f "$off.rcexpr" ]; then
    fail "noborrowparams build failed, see $off.log"
    exit 0
fi
if grep -q 'Borrowed' "$off.rcexpr"; then
    fail "noborrowparams -- the dump still has a Borrowed value"
elif "$off" | cmp -s - "$here/$name.expected"; then
    pass "noborrowparams -- nothing borrowed, same output"
else
    fail "noborrowparams -- the output differs from $name.expected"
fi
