#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# Count distinct statics. Inlining can duplicate classify's comparisons.
c="$TMP/${name}_rc2.c"
alts="$(grep -oE 'idris2rc2_eq_Integer_raw\([a-z_0-9]+, \(\(IDRIS2RC2_Value\*\)&idris2rc2_constant_Integer_[0-9_]+' "$c" |
    cut -d'&' -f2 | sort -u | wc -l)"
if [ "$alts" -ge 4 ]; then
    pass "$alts distinct wide alternatives compared with statics"
else
    fail "$alts distinct wide alternatives compared with statics (want at least 4) in $c"
fi

# Find the definition containing isig's alternatives, even after inlining.
# Ignore any comparisons in unrelated definitions.
dump="$TMP/${name}_rc2.rcexpr"
if awk -v RS='' '
    / 100000000000000000000:BI ->/ && / 7:BI ->/ {
        found = 1
        if (/ (cmp|op) (==|<|<=|>|>=)Integer /) bad = 1
    }
    END { exit !(found && !bad) }
' "$dump"; then
    pass "comparisons in both Integer alternatives folded"
else
    fail "missing Integer alternative or unfolded comparison in $dump"
fi
