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
for f in eq_eq__Eq__Ty allBig evens odds; do
    grep -qE "^def \{idris2rc2_worker_.*${f}.*_borrowed:" "$on" || missing="$missing $f"
done
if [ -z "$missing" ]; then
    pass "borrowed twins"
else
    fail "no borrowed twin for:$missing"
fi

# main compares t with itself and keeps it for later calls. The two
# references lent to (==) should both cancel against their postDrops.
self=$(grep -E 'callRep .*_eq_eq__Eq__Ty_borrowed:.* \[(v[0-9]+), \1\]$' "$on")
if [ -z "$self" ]; then
    fail "missing borrowed comparison of a value with itself"
elif grep -qE 'postDrop= \[(v[0-9]+), \1\] \[\1, \1\]$' <<<"$self"; then
    fail "two drops left on a borrowed comparison of a value with itself"
else
    pass "no redundant pair of drops on a borrowed comparison of a value with itself"
fi

# Inlining samePair at a freshly built MkP removes the call in probe.
# Keep the call for this check and inspect that particular constructor.
tiny="$TMP/${name}_notiny"
if ! "$rc2" --cg rc2 --directive dumprcexpr --directive notinyinline "$here/$name.idr" -o "$tiny" \
        > "$tiny.log" 2>&1 || ! "$tiny" | cmp -s - "$here/$name.expected"; then
    fail "notinyinline build or output differs, see $tiny.log"
elif ! grep -qE "^def \{idris2rc2_worker_.*samePair.*_borrowed:" "$tiny.rcexpr"; then
    fail "no borrowed twin for samePair with notinyinline"
elif ! awk '/^def / { probe = ($2 ~ /_worker_Main_probe[:_]/) }
            probe && /^ *stackcon / { stack = 1 }
            probe && /callRep .*samePair.*_borrowed:/ { lent = 1 }
            END { exit !(stack && lent) }' "$tiny.rcexpr"; then
    fail "probe does not lend a stack constructor to samePair"
else
    pass "probe lends its constructor to the borrowed twin of samePair"
fi

# A borrowed body owns nothing.
owned="$(awk '/^def /{b = ($0 ~ /_borrowed:/ && $0 ~ /^def [^ ]*_borrowed:/)} b && /^ *(dup|drop|free|reuseOffer|releaseReuse) /' "$on" "$tiny.rcexpr")"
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
