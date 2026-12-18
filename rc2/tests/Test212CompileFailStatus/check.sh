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
# The error each one wants in its log shows the compile got as far as code
# generation; a frontend error would exit nonzero without the fix.
rc2dir="$(cd "$(dirname "$0")/../.." && pwd)"
IDRIS2RC2="${IDRIS2RC2:-$rc2dir/build/exec/idris2-rc2}"
for case in "UnsupportedExport|own type isn't a type %export supports" \
            "MissingCFunction|idris2rc2_test_no_such_function"; do
    prog="${case%%|*}"; want="${case#*|}"
    log="$TMP/${name}_${prog}.log"
    (cd "$rc2dir/tests" && "$IDRIS2RC2" --cg rc2 "$name/$prog.idr" \
        -o "${name}_${prog}" > "$log" 2>&1)
    status=$?
    if ! grep -qF "$want" "$log"; then
        fail "$prog: no \"$want\" in the log, the compile did not reach code generation, see $log"
    elif [ "$status" -ne 0 ] && [ ! -e "$TMP/${name}_${prog}" ] && [ ! -e "$rc2dir/tests/build/exec/${name}_${prog}" ]; then
        pass "$prog: exit status $status, no executable"
    else
        fail "$prog: exit status $status (want nonzero, no executable), see $log"
    fi
done
