#!/usr/bin/env bash
# Post-compile check run by verify.sh. See rc2/doc/branch-sinking.md.
set -u
tmp="$1"
name="$2"
here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
dump="$tmp/${name}_rc2.rcexpr"
off="$tmp/${name}_nosink"
obj="$tmp/${name}_companion.o"
fail() { echo "FAIL  $name ($1)"; }

if ! ( cd "$here/.." && IDRIS2_CFLAGS="-I$here" IDRIS2_LDFLAGS="$obj" \
        "$rc2" --cg rc2 --directive nosink --directive dumprcexpr \
        "$name/$name.idr" -o "$off" ) > "$off.log" 2>&1; then
    fail "nosink build failed, see $off.log"
    exit 0
fi

# Look in the function or its worker, excluding lifted lambdas. Require
# both nodes so a missing definition or a folded allocation cannot pass.
order() {
    awk -v f="$1" -v branch="$2" -v cell="$3" '
        /^def / { inside = ($2 == "Main." f || $2 ~ ("_Main_" f ":")) }
        inside && $1 == branch && !b { b = NR }
        inside && $1 == cell && (cell != "con" || $2 == "_builtin.CONS") && !c { c = NR }
        END { print (!b || !c) ? "missing" : (b < c ? "branch" : "cell") }
    ' "$4"
}

check() {
    local on disabled
    on="$(order "$1" "$2" "$3" "$dump")"
    disabled="$(order "$1" "$2" "$3" "$off.rcexpr")"
    if [ "$on" = "$4" ] && [ "$disabled" = cell ]; then
        echo "PASS  $name ($1 first sees $on, nosink first sees $disabled)"
    else
        fail "$1 expected $4 first and cell first with nosink, got $on and $disabled"
    fi
}

check worked  cmp  con     branch
check inner   case con     branch
check found   cmp  con     branch
check chosen  cmp  partial branch
check delayed case delay   branch
# Both arms read the pair.
check both    cmp  con     cell
