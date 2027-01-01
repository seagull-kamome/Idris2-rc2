#!/usr/bin/env bash
# One-shot correctness verification for tools/rcexpr-lint: builds
# the CLI against rc2base+contrib (plain Chez backend -- this tool
# never needs to run *through* rc2 itself, it only reads text files),
# then runs it over the hand-written `.rcexpr` fixtures and checks
# both the exit code and the exact report (anomalies and metrics)
# against the fixture's own `.expected` file. `clean.rcexpr`/`anomalies.rcexpr` cover the
# ownership check itself (Lint.idr's own module note has the full rule list);
# `dupcount.rcexpr` is a narrow regression test for a real bug this
# tool's own parser had (`dup vN xM`'s count glued onto `x` as one
# token, silently undercounted if read as two separate ones) -- see
# `Language.RCExpr.Parser.dupG`'s own doc comment.
# `metrics.rcexpr` holds every node kind `Metrics.idr` counts, so each
# figure is checked against a hand count at least once.
# `stackcon.rcexpr`: a `stackcon` owns nothing (its fields are released by their
# own drops), and a case on it takes only the alt of its tag, so the NIL arm that
# drops one field only is dead and reports nothing.
# `leakclean.rcexpr` holds the balanced shapes the leak check has to
# accept (erased alts, always-unboxed locals, immortal lets, padded loop
# params, struct fields, reuse, FFI/callRep consumption, a join point whose
# jumps hand its params their references); `leak.rcexpr`
# one definition per leak-check finding (a join point whose body leaks a
# param among them). `borrow.rcexpr` is run with
# `--borrow-stats`; every figure in its `.expected` was counted by hand.
# `borrowed.rcexpr`: a `Borrowed` parameter, let, loop or join parameter owns nothing, so
# dropping it or passing it to a consumer is reported; the caller that lent it still has to drop it.
# `borrowdirect.rcexpr` is run with `--borrow-stats-direct`: a parameter passed on by a
# `callRep` in tail position is borrowable there, the same one passed by `call` is not.
# `borrowtail.rcexpr` is run with `--borrow-tail-stats`: one parameter that
# nets positive over tail and non-tail call sites, one that nets negative,
# one blocked by a tail call and another reason; hand-counted too.
# `flowunbox.rcexpr`, `flowrc.rcexpr` and `flowclean.rcexpr` are run with `--flow`:
# dumps of two small programs (rc2 #343's dependent-parameter shapes) where a pointer
# reaches a slot held as a scalar, or a run-time string a local held without a count;
# the clean one is the first program compiled with that parameter boxed.
# `pushdown.rcexpr` is run with `--pushdown-stats`; each definition is one
# pattern (or a negative case next to it) and every figure was counted by
# hand: the A/B/C1/C2/D/D0 events, the E census and the dup/drop totals.
# `emptycase.rcexpr`: a case with no alternative (no default, or only a default: rc2 builds neither,
# `RConCase`/`RConstCase` carry a proof of an alternative; a dump holding one means a pass left it or
# the dump is an older rc2's) is reported, a case with an alt and a crash in its place are not.
# `joinedge.rcexpr`: a jump passing too few or too many arguments, one of another type than its
# parameter, one outside its join's scope (also back to its own join from the join's body) and a
# join inside one with the same label are anomalies; a jump passing an `InlineNative` let or a
# constant to a native parameter is not.
# `retwidth.rcexpr`: a case on a `RetN` struct has no alt with more than N fields (a struct worker's case is cut down to the struct's width, `DualABI.fitsStruct`); `Ret2:1=Int,Boxed` is read as width 2.
# `fieldborrow.rcexpr` covers a case-alt field borrowing its
# scrutinee's reference, including the exact shape of a real
# use-after-free (a field read after its scrutinee was dropped).

#
# Usage: ./verify.sh
#
# Requires gcc/gmp/pkg-config on PATH (no nix-shell) and rc2base already built+installed
# (tools/rcexpr-lint depends on it -- see libs/rc2base/tests/
# verify.sh or libs/rc2base/README.md).

set -euo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL_DIR="$(dirname "$TESTS_DIR")"
REPO_ROOT="$(cd "$TOOL_DIR/../.." && pwd)"

fail() { echo "FAIL  $1"; exit 1; }

source "$REPO_ROOT/env.sh"

echo "=== Build rcexpr-lint ==="
(cd "$TOOL_DIR" && idris2 --build rcexpr-lint.ipkg)

RCEXPR_LINT="$TOOL_DIR/build/exec/rcexpr-lint"
[[ -x "$RCEXPR_LINT" ]] || fail "build did not produce $RCEXPR_LINT"

check() {
    local name="$1" file="$2" want_exit="$3" flag="${4:-}"
    local want_out got_out got_exit
    want_out="$(cat "${file%.rcexpr}.expected")"
    got_out="$("$RCEXPR_LINT" ${flag:+"$flag"} "$file" 2>&1)" && got_exit=0 || got_exit=$?
    # Strip the fixture's own absolute path so expected output doesn't
    # have to hardcode this checkout's own location.
    got_out="${got_out//$file/$(basename "$file")}"
    if [[ "$got_exit" != "$want_exit" ]]; then
        echo "$got_out"
        fail "$name -- exit code $got_exit, expected $want_exit"
    fi
    if [[ "$got_out" != "$want_out" ]]; then
        echo "--- got ---"
        echo "$got_out"
        echo "--- want ---"
        echo "$want_out"
        fail "$name -- output mismatch (see diff above)"
    fi
    echo "PASS  $name"
}

check "clean.rcexpr (no anomalies)" "$TESTS_DIR/clean.rcexpr" 0
check "anomalies.rcexpr (every use-after-free/double-drop check fires)" "$TESTS_DIR/anomalies.rcexpr" 1
check "dupcount.rcexpr (dup vN xM count regression)" "$TESTS_DIR/dupcount.rcexpr" 1
check "metrics.rcexpr (every counted node kind)" "$TESTS_DIR/metrics.rcexpr" 0
check "fieldborrow.rcexpr (fields borrow from their scrutinee)" "$TESTS_DIR/fieldborrow.rcexpr" 1
check "foreigntypes.rcexpr (struct and function types in %foreign signatures)" "$TESTS_DIR/foreigntypes.rcexpr" 0
check "leakclean.rcexpr (balanced shapes the leak check must accept)" "$TESTS_DIR/leakclean.rcexpr" 0
check "immortalcase.rcexpr (erased arms own nothing, a heap result in any arm is still tracked)" "$TESTS_DIR/immortalcase.rcexpr" 1
check "stackcon.rcexpr (a constructor in the frame: fields borrowed, the alt of its tag taken)" "$TESTS_DIR/stackcon.rcexpr" 0
check "typedcase.rcexpr (typed-constant case scrutinees are refcount-free)" "$TESTS_DIR/typedcase.rcexpr" 0
check "orconst.rcexpr (an alternative for several constants, `1 | 2 ->`, is read; typed ones keep their refcount-free scrutinee)" "$TESTS_DIR/orconst.rcexpr" 0
check "immcast.rcexpr (a Boxed local bound to a cast to a small type is an immediate: its drops and its unconsumed end are no finding)" "$TESTS_DIR/immcast.rcexpr" 0
check "emptycase.rcexpr (a case with no alternative, with or without a default, is an anomaly; the other shapes are not)" "$TESTS_DIR/emptycase.rcexpr" 1
check "joinedge.rcexpr (a jump whose arguments do not match its join's parameters, or outside its scope, and a shadowing join are anomalies)" "$TESTS_DIR/joinedge.rcexpr" 1
check "memos.rcexpr (one memoize per CAF, including moved and nested sites)" "$TESTS_DIR/memos.rcexpr" 1
check "retwidth.rcexpr (check RetN widths and reject dup and drop of native fields by tag and position)" "$TESTS_DIR/retwidth.rcexpr" 1
check "leak.rcexpr (every leak-check finding fires)" "$TESTS_DIR/leak.rcexpr" 1
check "borrowed.rcexpr (a Borrowed local is never dropped or handed over, and its lender still drops it)" "$TESTS_DIR/borrowed.rcexpr" 1
check "borrow.rcexpr (borrow statistics, hand-counted)" "$TESTS_DIR/borrow.rcexpr" 0 --borrow-stats
check "borrowtail.rcexpr (tail-blocked parameters, hand-counted)" "$TESTS_DIR/borrowtail.rcexpr" 0 --borrow-tail-stats
check "borrowdirect.rcexpr (direct tail calls not counted as tail calls, hand-counted)" "$TESTS_DIR/borrowdirect.rcexpr" 0 --borrow-stats-direct
check "pushdown.rcexpr (push-down statistics, hand-counted)" "$TESTS_DIR/pushdown.rcexpr" 0 --pushdown-stats
check "flowunbox.rcexpr (a string literal reaches a Native Bits8 parameter: rc2 #343)" "$TESTS_DIR/flowunbox.rcexpr" 1 --flow
check "flowrc.rcexpr (a run-time string reaches a local held without a count)" "$TESTS_DIR/flowrc.rcexpr" 1 --flow
check "flowclean.rcexpr (the program of flowunbox, its parameter boxed: no conflict)" "$TESTS_DIR/flowclean.rcexpr" 0 --flow

echo "=== All rcexpr-lint checks passed ==="
