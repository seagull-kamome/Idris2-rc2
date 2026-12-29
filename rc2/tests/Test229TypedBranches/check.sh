#!/usr/bin/env bash
# The result is the same when the comparison returns a boxed value.
set -eu
ir="$1/${2}_rc2.rcexpr"
if grep -Eq '^def \{idris2rc2_worker_Main_order(_borrowed)?:[0-9]+\} .*ret= Native Bits8 ' "$ir" &&
   grep -Eq 'callRep \{idris2rc2_worker_Main_order(_borrowed)?:[0-9]+\} .*-> Native Bits8 ' "$ir"; then
    echo "PASS  $2 (order returns a native byte to its caller)"
else
    echo "FAIL  $2 (expected a native Bits8 worker and a direct call for order)"
fi
