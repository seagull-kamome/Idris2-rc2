#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# A failed compile exits nonzero, whether rc2 throws an error or the C
# compiler fails; the driver alone would exit 0 (rc2 #503).
rc2dir="$(cd "$(dirname "$0")/../.." && pwd)"
for prog in UnsupportedExport MissingCFunction; do
    log="$TMP/${name}_${prog}.log"
    (cd "$rc2dir/tests" && "$rc2dir/build/exec/idris2-rc2" --cg rc2 "$name/$prog.idr" \
        -o "$TMP/${name}_${prog}" > "$log" 2>&1)
    status=$?
    if [ "$status" -ne 0 ] && [ ! -e "$TMP/${name}_${prog}" ]; then
        pass "$prog: exit status $status, no executable"
    else
        fail "$prog: exit status $status (want nonzero, no executable), see $log"
    fi
done
