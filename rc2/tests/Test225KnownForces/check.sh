#!/usr/bin/env bash
set -u
tmp=$1
name=$2
ir="$tmp/${name}_rc2.rcexpr"
if [[ ! -s $ir ]] || grep -Eq '^[[:space:]]*force Lazy #7( |$)' "$ir"; then
    echo "FAIL  $name (expected a dump without a force of the literal 7)"
else
    echo "PASS  $name (no force of the literal 7)"
fi
if grep -Eq '^[[:space:]]*force Lazy v[0-9]+' "$ir"; then
    echo "PASS  $name (a delayed computation is still forced)"
else
    echo "FAIL  $name (missing delayed computation)"
fi
