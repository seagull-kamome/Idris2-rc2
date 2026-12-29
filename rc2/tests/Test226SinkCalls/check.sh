#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

d="$TMP/${name}_rc2.rcexpr"

# How many calls of `callee` the worker of `f` makes before its first branch
# and how many after it.
places() {
    awk -v f="{idris2rc2_worker_Main_$1:" -v callee="$2" '
        /^def / { on = index($0, "def " f) == 1; branch = 0; next }
        !on { next }
        /^ *(case|cmp) / { branch = 1 }
        /^ *(call|callRep) / && $0 ~ "[ ._]" callee "[: ]" { if (branch) after++; else before++ }
        END { printf "%d %d", before, after }' "$d"
}

check() {
    local f="$1" callee="$2" want="$3" what="$4" got
    got="$(places "$f" "$callee")"
    if [ "$got" = "$want" ]; then
        pass "$f calls $callee $what"
    else
        fail "$f: calls of $callee before and after the branch are [$got], want [$want], in $d"
    fi
}

check lazyFib fib "0 1" "only in the arm that reads it"
check lazyText glue "0 1" "only in the arm that reads it"
check report countdown "1 0" "before its branch"
check bumped bump "1 0" "before its branch"
check shared share "1 0" "before its branch"
check mapped applyAll "1 0" "before its branch"
