#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# Each of the three wide literals is one static, the shared one used by two
# functions included, with its value in a comment; none is parsed at run time.
c="$TMP/${name}_rc2.c"
statics="$(grep -c '^static IDRIS2RC2_Integer const ' "$c" || true)"
comments="$(grep -cE '^// Integer (18446744073709551616|-9223372036854775809|340282366920938463463374607431768211457)$' "$c" || true)"
parses="$(grep -c 'idris2rc2_mkIntegerLiteral' "$c" || true)"
if [ "$statics" = "3" ] && [ "$comments" = "3" ] && [ "$parses" = "0" ]; then
    pass "three wide literals, three commented statics, no idris2rc2_mkIntegerLiteral"
else
    fail "$statics static Integer(s), $comments value comment(s) (want 3 each), $parses idris2rc2_mkIntegerLiteral call(s) (want 0) in $c"
fi

# The list of wide literals is a chain of constant constructors whose
# fields point at the literals' statics.
cons="$(grep 'IDRIS2RC2_STOCKVAL(IDRIS2RC2_TAG_CONSTRUCTOR)' "$c" | grep -c '&idris2rc2_constant_Integer_' || true)"
if [ "$cons" -ge 3 ]; then
    pass "$cons constant constructor(s) holding a wide literal"
else
    fail "$cons constant constructor(s) holding a wide literal (want at least 3) in $c"
fi
