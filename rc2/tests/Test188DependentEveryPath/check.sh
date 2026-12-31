#!/usr/bin/env bash
# A module can still compile incorrectly when a final link falls back to
# whole-program code generation. Check the module's own worker.
set -u
here=$(cd "$(dirname "$0")" && pwd)
rc2="$here/../../build/exec/idris2-rc2"
name=$2

checkModule() (
    work=$(mktemp -d "$1/dep.XXXXXX") || exit 1
    cd "$work" || exit 1
    shift
    cp "$here/Provider.idr" . || exit 1
    "$rc2" --cg rc2 --inc rc2 --no-prelude --directive dumprcexpr "$@" --check Provider.idr || exit 1
    cd build/ttc/* || exit 1
    test -s Provider.o || exit 1
    grep -Eq '^def .*worker_Provider_encode:.*args= \["v[0-9]+:Native Bits8", "v[0-9]+:Boxed"\]' Provider.rcexpr
)

for mode in default strictnative; do
    args=()
    if [ "$mode" = strictnative ]; then args=(--directive strictnative); fi
    if checkModule "$1" "${args[@]}" >"$1/${name}_$mode.log" 2>&1; then
        echo "PASS  $name (incremental $mode keeps the dependent argument boxed)"
    else
        echo "FAIL  $name (incremental $mode, see $1/${name}_$mode.log)"
    fi
done
