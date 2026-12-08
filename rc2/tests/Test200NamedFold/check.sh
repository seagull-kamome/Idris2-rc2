#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
# NamedFold (rc2/doc/named-fold.md): in the named dump, the CAFs the inlining makes constant are
# a literal, the ones past a bound or with a Double stay an operation, a string is folded up to
# 4,096 characters, and with `noconstfold` the codegen comparison stays and the output is the same.
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
tests="$here/.."
on="$TMP/${name}_named"
off="$TMP/${name}_noconstfold"

# The body of a CAF in a named dump: `Main.<n> = []: <body>`.
body() { grep -E "^Main\.$2 = \[\]: " "$1.named" | sed -E "s/^Main\.$2 = \[\]: //"; }

if ! ( cd "$tests" && "$rc2" --cg rc2 --directive dumpnamed "$name/$name.idr" -o "$on" ) > "$on.log" 2>&1 || [ ! -f "$on.named" ]; then
    fail "dumpnamed build failed, see $on.log"
    exit 0
fi

notLit=""
for n in backend arith twice known twoCopies; do
    if ! grep -qE '^("[^"]*"|-?[0-9]+)$' <<< "$(body "$on" "$n")"; then notLit="$notLit $n"; fi
done
if [ -z "$notLit" ]; then pass "constants the inlining exposes are literals"; else fail "not a literal:$notLit (see $on.named)"; fi

folded=""
grep -q '^(\*Double ' <<< "$(body "$on" half)" || folded="$folded half"
grep -q '^(\*Integer ' <<< "$(body "$on" bigInt)" || folded="$folded bigInt"
grep -q '(++ ' <<< "$(body "$on" longStr)" || folded="$folded longStr"
if [ -z "$folded" ]; then pass "a Double operation and the ones past a bound stay"; else fail "folded though they must not be:$folded (see $on.named)"; fi

longest="$(body "$on" longStr | grep -oE '"x+"' | awk '{ if (length($0) - 2 > m) m = length($0) - 2 } END { print m + 0 }')"
if [ "$longest" = 4096 ]; then pass "a string is folded up to 4,096 characters"; else fail "longest folded string: $longest characters, want 4096 (see $on.named)"; fi

if ! ( cd "$tests" && "$rc2" --cg rc2 --directive dumpnamed --directive noconstfold "$name/$name.idr" -o "$off" ) > "$off.log" 2>&1 || [ ! -f "$off.named" ]; then
    fail "noconstfold build failed, see $off.log"
elif ! grep -q '==String' <<< "$(body "$off" backend)"; then
    fail "noconstfold: the codegen comparison was folded (see $off.named)"
elif [ "$("$off")" = "$(cat "$here/$name.expected")" ]; then
    pass "noconstfold: the comparison stays, the output is the same"
else
    fail "noconstfold: the output differs"
fi
