#!/usr/bin/env bash
# check.sh COMPILER OUTPUT_DIRECTORY
set -eu
compiler=$(realpath "$1")
mkdir -p "$2"
out=$(realpath "$2")
root=$(cd "$(dirname "$0")" && pwd)
cd "$root"
for mode in fixed dynamic unfolded; do
    case "$mode" in
        fixed) flags=(--directive target-os=Linux) ;;
        dynamic) flags=(--directive target-os=dynamic) ;;
        unfolded) flags=(--directive target-os=Linux --directive noconstfold) ;;
    esac
    mkdir "$out/$mode"
    "$compiler" --cg rc2 --inc rc2 --no-prelude --directive dumprcexpr \
        "${flags[@]}" --build-dir "$out/$mode" --check System/Info.idr >"$out/$mode.log" 2>&1
    dump=("$out/$mode"/ttc/*/System/Info.rcexpr)
    test -s "${dump[0]}" && test -s "${dump[0]%.rcexpr}.o" || { cat "$out/$mode.log" >&2; exit 1; }
    for fn in backend platform; do
        body=$(sed -n "/^def System.Info.$fn /,/^$/p" "${dump[0]}")
        case "$body" in
            *'extprim System.Info.prim__os []'*) value=prim__os ;;
            *'extprim System.Info.prim__codegen []'*) value=prim__codegen ;;
            *'"Linux"'*) value=Linux ;;
            *'"rc2"'*) value=rc2 ;;
            *) echo "Unexpected $fn body in ${dump[0]}" >&2; exit 1 ;;
        esac
        echo "$mode $fn $value"
    done
done
