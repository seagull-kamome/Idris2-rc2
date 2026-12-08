#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh "$PWD/build" TestN
# StaticEval on the CAFs, by default (rc2/doc/static-eval.md): in the named dump, the CAFs with a
# constant value are that value and the ones with an effect stay; a call inside a function is
# only evaluated with `staticeval`; `nocafeval` and `target-os=dynamic` keep `onWindows`. Every
# build prints the same.
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
tests="$here/.."

# Builds into $TMP/${name}_$1 with the directives after it; prints nothing on success.
build() {
    local out="$TMP/${name}_$1"; shift
    if ! ( cd "$tests" && "$rc2" --cg rc2 --directive dumpnamed "$@" "$name/$name.idr" -o "$out" ) > "$out.log" 2>&1 || [ ! -f "$out.named" ]; then
        echo "build failed, see $out.log"
    elif [ "$("$out")" != "$(cat "$here/$name.expected")" ]; then
        echo "the output differs ($out)"
    fi
}

# The body of a CAF in a named dump, and whether it is a value: only `(%con ...)` parentheses,
# so no call or operation, and no case or let.
body() { grep -E "^Main\.$2 = \[\]: " "$TMP/${name}_$1.named" | sed -E "s/^Main\.$2 = \[\]: //"; }
isValue() { local b; b="$(body "$1" "$2")"; [ -n "$b" ] && ! grep -qE '\([^%]|%case|%let' <<< "$b"; }
mainHas() { grep '^__mainExpression' "$TMP/${name}_$1.named" | grep -qF "$2"; }

for v in "plain" "calls --directive staticeval" "nocafeval --directive nocafeval" "dynamic --directive target-os=dynamic"; do
    set -- $v
    err="$(build "$@")"
    if [ -n "$err" ]; then fail "$1: $err"; exit 0; fi
done
pass "built as it is, with staticeval, nocafeval and target-os=dynamic: the same output"

bad=""
for n in onWindows table; do isValue plain "$n" || bad="$bad $n"; done
if [ -z "$bad" ]; then pass "constant CAFs are values"; else fail "not evaluated:$bad (see $TMP/${name}_plain.named)"; fi

bad=""
for n in viaIO counter pid noisy; do isValue plain "$n" && bad="$bad $n"; done
if [ -z "$bad" ]; then pass "unsafePerformIO, an IORef, a foreign function and an effect stay"; else fail "evaluated though they must not be:$bad (see $TMP/${name}_plain.named)"; fi

if mainHas plain 'Main.sumTo [10]' && ! mainHas calls 'Main.sumTo [10]'; then
    pass "a call inside a function is evaluated only with staticeval"
else
    fail "sumTo 10: expected kept by default, evaluated with staticeval (see $TMP/${name}_plain.named, ${name}_calls.named)"
fi

bad=""
isValue nocafeval onWindows && bad="$bad nocafeval"
isValue dynamic onWindows && bad="$bad target-os=dynamic"
if [ -z "$bad" ]; then pass "nocafeval and target-os=dynamic keep onWindows"; else fail "onWindows evaluated with:$bad"; fi
