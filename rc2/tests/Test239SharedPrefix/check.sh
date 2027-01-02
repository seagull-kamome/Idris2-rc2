#!/usr/bin/env bash
set -u
tmp="$1"
name="$2"
tests="$(cd "$(dirname "$0")/.." && pwd)"

# The loop belongs to the function that builds the closure. A loop in
# the lifted lambda runs again for each element of useMany.
check() {
    if awk '
        /^def / { loop = 0; work = 0 }
        /^ *loop / { loop = 1 }
        /op %Int .*#1000003/ { seen++; work = loop }
        /partial Main\.\{outer:/ && work { built = 1 }
        END { exit !(seen == 1 && built) }
    ' "$1"; then
        echo "PASS  $name ($2 computes the shared value before building the closure)"
    else
        echo "FAIL  $name (expected the loop before the closure in $1)"
    fi
}

check "$tmp/${name}_rc2.rcexpr" default

# Keep the call bound to h visible to the case-tree rewrite.
out="$tmp/${name}_noinline"
if (cd "$tests" && ../build/exec/idris2-rc2 --cg rc2 --directive noinline \
        --directive dumprcexpr "$name/$name.idr" -o "$out") > "$out.log" 2>&1; then
    check "$out.rcexpr" noinline
else
    echo "FAIL  $name (noinline build failed, see $out.log)"
fi
