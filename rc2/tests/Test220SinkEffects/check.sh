#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# doc/branch-sinking.md, "Deciding whether `value` is even a candidate": a
# `let` of a call in front of a branch that reads only one arm keeps the call
# in front, because the call may have an effect or trap, and the arm that does
# not read its result would lose both. `traced` is the effect, `crashy` the
# trap, `divided` the division by zero.
dump="$TMP/${name}_rc2.rcexpr"
bin="$TMP/${name}_rc2"

# The two traces, on the path that reads neither of them. Before the fix both
# `call Debug.Trace.trace`s sank into the arm that added them, so the other
# path printed only the second call's pair.
traced="$(awk '/^def \{idris2rc2_worker_Main_traced/ { inw = 1; next }
               /^def / { inw = 0 } inw' "$dump")"
if [ -z "$traced" ]; then
    fail "no worker for traced in $dump"
else
    tr="$(printf '%s\n' "$traced" | grep -n 'call Debug.Trace.trace' | cut -d: -f1 | tr '\n' ' ')"
    cp="$(printf '%s\n' "$traced" | grep -n 'cmp >Int' | cut -d: -f1 | head -1)"
    if [ "$(printf '%s\n' $tr | grep -c .)" = 2 ] && [ -n "$cp" ] &&
       [ "$(printf '%s\n' $tr | sort -n | tail -1)" -lt "$cp" ]; then
        pass "traced's two trace calls stay in front of its branch (lines $tr before $cp)"
    else
        fail "traced's traces are at [$tr] and its branch at [$cp], want both before it, in $dump"
    fi
fi

# The dump says where the calls are; these three say what the run reaches. A
# trap ends the process, so each gets its own run.
out="$("$bin" 2>&1)"
n="$(printf '%s\n' "$out" | grep -c '^[ab]$')"
if [ "$n" = 4 ]; then
    pass "both paths trace ($n trace lines)"
else
    fail "$n trace lines, want 4, got: $(printf '%s\n' "$out" | tr '\n' ' ')"
fi

check_trap() {
    local mode="$1" needle="$2" out status
    out="$("$bin" "$mode" 2>&1)"
    status=$?
    if [ "$status" -ne 0 ] && [[ "$out" == *"$needle"* ]]; then
        pass "$mode still traps when the branch ignores the result"
    else
        fail "$mode expected a nonzero exit and '$needle', got exit $status and '$out'"
    fi
}
check_trap div "in div"
check_trap crash "boom"
