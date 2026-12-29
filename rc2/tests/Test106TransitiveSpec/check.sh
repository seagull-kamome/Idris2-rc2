#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

dump="$TMP/${name}_rc2.rcexpr"

# SpecIterate: iteration of the specialization passes to a fixpoint
# (doc/speculative-closure-specialization.md, "Iteration"). The closure
# key `applyAll incr` only appears inside the clone the constant-
# constructor half builds for `run`, i.e. it needs a second round. Asserts
# the `run` clone uses a closure clone of `applyAll` and no longer the
# generic one, so a cap of one round, `--directive nospecclosure` and
# `--directive nospecconstcon` all make it FAIL by design. The clone is
# either called or, being `applyAll`'s TRMC twin with `run` as its one
# caller, spliced into `run` by LateInline: then `incr`'s `+ 3` is in the
# loop itself (doc/trmc.md, "Entries").
it="Test106TransitiveSpec_SpecIterate"
inRun() { PAT="$1" awk -v r="rc2_specConst_${it}_run" '/^def /{ins = index($0, r) > 0} ins && $0 ~ ENVIRON["PAT"]' "$dump" | wc -l; }
viaClone="$(inRun 'call .*rc2_specClosure_Test106TransitiveSpec_SpecIterate_applyAll')"
spliced="$(inRun 'op \+Int \[v[0-9]+, #3\]')"
generic="$(inRun 'call (Test106TransitiveSpec\.SpecIterate\.applyAll|\{rc2_trmc_Test106TransitiveSpec_SpecIterate_applyAll)')"
if [ $((viaClone + spliced)) -ge 1 ] && [ "$generic" = "0" ]; then
    pass "second-round closure clone of applyAll: the run clone calls one ($viaClone site(s)) or has it spliced ($spliced), no generic call left"
else
    fail "expected the run clone to call an applyAll closure clone ($viaClone) or have it spliced ($spliced), and not the generic one ($generic) in $dump"
fi

# SpecIterate needs a second round. Both halves should reuse some
# unchanged functions and skip some redirects. Never compare durations.
for stage in SpecClosure SpecConstCon; do
    if grep -Eq "^TIMING rc2: $stage: reused [1-9][0-9]* site lists, skipped [1-9][0-9]* redirects$" "$TMP/${name}_compile.log"; then
        pass "$stage reuses call sites and skips unrelated functions"
    else
        fail "$stage did not report reusing call sites and skipping redirects"
    fi
done

# MultiApplySpec: closure specialisation of callees that apply the
# closure parameter more than once (doc/speculative-closure-
# specialization.md, "Multiple apply chains"): callees applying the
# closure parameter 2-3 times get closure clones with no generic apply
# left (`twice`, `thrice`: 2-3 chains and `map f` forwarding;
# `fwd`: two chains and a self passthrough); `medium` and `big` (above
# SpecClosure.multiApplyMaxSize) get none, and neither does `twice` with
# a capturing closure (multi-apply is for constant closures only).
# A `twice` clone is a TRMC twin (doc/trmc.md) with one caller, so LateInline
# may splice it there: then only the capturing calls still name `twice`.
ma="Test106TransitiveSpec_MultiApplySpec"
twiceCalls="$(grep -cE 'call(Rep)? .*MultiApplySpec[._]twice' "$dump" || true)"
for fn in twice thrice fwd; do
    clones="$(grep -cE "^def .*rc2_specClosure_${ma}_$fn" "$dump" || true)"
    generic="$(awk -v f="rc2_specClosure_${ma}_$fn" '/^def /{ins = index($0, f) > 0} ins && (/^ *apply|[^_]apply /)' "$dump" | wc -l)"
    if [ "$clones" -ge 1 ] && [ "$generic" = "0" ]; then
        pass "$fn: $clones closure clone(s), no generic apply inside"
    elif [ "$fn" = "twice" ] && [ "$clones" = "0" ] && [ "$twiceCalls" = "2" ]; then
        pass "twice: every closure clone is spliced into its caller, only the 2 calls with a capturing closure left"
    else
        fail "$fn: expected >=1 closure clone ($clones) without apply ($generic) in $dump"
    fi
done
bigClones="$(grep -cE "^def .*rc2_specClosure_${ma}_(big|medium)" "$dump" || true)"
if [ "$bigClones" = "0" ]; then
    pass "big, medium: over the size threshold, no closure clone"
else
    fail "big, medium: $bigClones closure clone(s), expected 0 in $dump"
fi

# LazyFuncSpec: `Prelude.Types.maybe`/`either` take their function
# arguments as `Lazy`, so the body reaches them through a `force`
# (doc/speculative-closure-specialization.md, "Forcing a closure
# parameter"). With the clones (and the inlining they enable) no call to
# either remains; `--directive nospecclosure` makes this FAIL by design.
lazyCalls="$(grep -cE "call Prelude\.Types\.(maybe|either) " "$dump" || true)"
if [ "$lazyCalls" = "0" ]; then
    pass "LazyFuncSpec: no call to maybe/either left"
else
    fail "LazyFuncSpec: $lazyCalls call(s) to maybe/either left in $dump"
fi

# DelaySpec: a top-level function that a `delay` captures
# (doc/speculative-closure-specialization.md, "A delayed cell"). The stream tail of `walk step n`
# and Prelude's `countFrom` (the ranges `[k ..]`) are redirected to a clone specialised for the
# constant step, whose cell holds only `n`; no `delay` is left that takes a constant closure at all.
# A step that captures (`\x => x + k`, `[k, k + 2 ..]`) keeps the generic thunk.
# `--directive nospecclosure` makes this FAIL by design.
ds="Test106TransitiveSpec\\.DelaySpec"
cloneDelays="$(grep -cE "delay Inf \{rc2_specClosure_Test106TransitiveSpec_DelaySpec_walk_[0-9]+:[0-9]+\} \[v[0-9]+\]" "$dump" || true)"
constLeft="$(grep -cE "delay [A-Za-z]+ (${ds}\.\{walk:0\}|Prelude\.Types\.\{countFrom:0\}) \[[^]]*#[^],]*/1~closure(,|\])" "$dump" || true)"
if [ "$cloneDelays" -ge 1 ] && [ "$constLeft" = "0" ]; then
    pass "DelaySpec: $cloneDelays delay(s) of a walk clone holding only n, no delay of a constant closure left"
else
    fail "DelaySpec: clone delays $cloneDelays (expected >=1), delays with a constant closure left $constLeft (expected 0) in $dump"
fi
capturingLeft="$(grep -cE "delay [A-Za-z]+ ${ds}\.\{walk:0\} \[" "$dump" || true)"
if [ "$capturingLeft" -ge 1 ]; then
    pass "DelaySpec: the capturing step keeps the generic walk thunk ($capturingLeft delay(s))"
else
    fail "DelaySpec: expected the delay with a capturing closure to stay on the generic walk ($capturingLeft) in $dump"
fi
