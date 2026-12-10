#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

ir="$TMP/${name}_rc2.rcexpr"
[ -f "$ir" ] || { fail "no IR dump $ir"; exit 0; }

# `check` and `checkScaled` pass `inBounds` a constructor: neither calls it nor builds one.
for f in check checkScaled; do
    left="$(awk -v f="$f" '
        /^def / { inside = ($2 ~ ("[._]Main[._]" f "[:}]") || $2 == ("Main." f)); if (inside) found = 1 }
        inside && (/call[^ ]* [^ ]*inBounds/ || /^ *(stack)?con _builtin\.CONS /) { n++ }
        END { print (found ? n + 0 : "missing") }
    ' "$ir")"
    if [ "$left" = "missing" ]; then
        fail "no definition of $f in $ir"
    elif [ "$left" = "0" ]; then
        pass "$f inlines inBounds and builds no Coord"
    else
        fail "$f keeps $left inBounds call(s) or Coord(s) in $ir"
    fi
done
