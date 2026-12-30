#!/usr/bin/env bash
# The comparison in hits receives a freshly built Just. Retain the
# comparison as a control with early tiny-callee inlining disabled.
set -u
tmp=$1
name=$2
here="$(cd "$(dirname "$0")" && pwd)"
count_just() {
    awk '/^def / { inside = ($2 ~ /_worker_Main_hits[_:]/); seen += inside }
         inside && /con _builtin[.]JUST / { n++ }
         END { if (seen) print n+0; else print -1 }' "$1"
}
ir="$tmp/${name}_rc2.rcexpr"
off="$tmp/${name}_notiny"
cc="$here/../../build/exec/idris2-rc2"
if ! "$cc" --cg rc2 --directive dumprcexpr --directive notinyinline "$here/$name.idr" -o "$off" >"$off.log" 2>&1 ||
   ! "$off" > "$off.out" 2>&1 || ! cmp -s "$here/$name.expected" "$off.out"; then
    echo "FAIL  $name (notinyinline build or output)"
    exit 0
fi
on_count="$(count_just "$ir")"
off_count="$(count_just "$off.rcexpr")"
if [[ $on_count = 0 && $off_count -gt 0 ]]; then
    echo "PASS  $name (hits builds no Just, notinyinline builds $off_count)"
else
    echo "FAIL  $name (expected no Just in hits and at least one with notinyinline, saw $on_count and $off_count)"
fi
