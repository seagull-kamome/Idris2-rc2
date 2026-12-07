#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
# StaticEval (on here by `%cg rc2 staticeval`): the CAFs with a small constant value are one, the
# ones past a bound or with an effect stay, and the program built without it prints the same.
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
tests="$here/.."
on="$TMP/${name}_named"
off="$TMP/${name}_off"

if ! ( cd "$tests" && "$rc2" --cg rc2 --directive dumpnamed "$name/$name.idr" -o "$on" ) > "$on.log" 2>&1 || [ ! -f "$on.named" ]; then
    fail "dumpnamed build failed, see $on.log"
    exit 0
fi

# The body of a CAF in the named dump: `Main.<n> = []: <body>`.
body() { grep -E "^Main\.$1 = \[\]: " "$on.named" | sed -E "s/^Main\.$1 = \[\]: //"; }

folded=""
for n in smallStr table wordCount onWindows; do
    b="$(body "$n")"
    # A value: only `(%con ...)` parentheses, so no call or operation, and no case or let.
    if [ -n "$b" ] && ! grep -qE '\([^%]|%case|%let' <<< "$b"; then :; else folded="$folded $n"; fi
done
if [ -z "$folded" ]; then pass "small constant CAFs evaluated"; else fail "not evaluated:$folded (see $on.named)"; fi

kept=""
for n in bigStr bigInt shifted longStr noisy; do
    b="$(body "$n")"
    if [ -n "$b" ] && grep -qE '\([^%]|%case|%let' <<< "$b"; then :; else kept="$kept $n"; fi
done
if [ -z "$kept" ]; then pass "past a bound or with an effect: left as they are"; else fail "evaluated though they must not be:$kept (see $on.named)"; fi

# the same program without the directive (the pass is off by default)
src="$TMP/${name}_off_src"
rm -rf "$src"; mkdir -p "$src"
grep -v '^%cg rc2 staticeval$' "$here/$name.idr" > "$src/$name.idr"
if ! ( cd "$src" && "$rc2" --cg rc2 "$name.idr" -o "$off" ) > "$off.log" 2>&1; then
    fail "build without staticeval failed, see $off.log"
elif [ "$("$off")" = "$(cat "$here/$name.expected")" ]; then
    pass "without staticeval: the same output"
else
    fail "without staticeval: the output differs ($off)"
fi
