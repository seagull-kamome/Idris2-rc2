#!/usr/bin/env bash
# verify.sh calls this with the build directory and test name.
set -u
dump="$1/${2}_rc2.rcexpr"
if awk '
  /^def / { move = ($2 == "Main.move") }
  move && / con .* reuse= / { reused = 1 }
  /call Main\.move / { calls++ }
  END { exit !(reused && calls == 3) }
' "$dump"; then
    echo "PASS  $2 (move reuses its cell for three boxed calls)"
else
    echo "FAIL  $2 (expected three boxed calls and a reused result in move)"
fi
if grep -qE 'callRep .*worker_Main_shift:.* -> Ret2' "$dump"; then
    echo "PASS  $2 (shift still returns a struct at the halfway point)"
else
    echo "FAIL  $2 (missing struct call to shift)"
fi
