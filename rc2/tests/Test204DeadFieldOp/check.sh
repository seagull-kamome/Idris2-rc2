#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# The field of the folded `Yes (x + 1)` is not computed: no `+Integer` result
# is bound only to be dropped (ConstFold's `dropUnreadOps`).
[ -f "$TMP/${name}_rc2.rcexpr" ] || { fail "no IR dump $TMP/${name}_rc2.rcexpr"; exit 0; }
dead="$(awk '
    /^ *let v[0-9]+ / { cur = $2; next }
    cur != "" && /^ *dup / { next }
    cur != "" && /^ *op \+Integer / { opv[cur] = 1 }
    { cur = "" }
    /^ *drop \[v[0-9]+\]$/ { v = $2; gsub(/[][]/, "", v); if (v in opv) n++ }
    END { print n + 0 }
' "$TMP/${name}_rc2.rcexpr")"
if [ "$dead" = "0" ]; then
    pass "no +Integer computed only to be dropped"
else
    fail "$dead +Integer result(s) computed only to be dropped in $TMP/${name}_rc2.rcexpr"
fi
