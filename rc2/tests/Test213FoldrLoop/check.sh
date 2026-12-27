#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
# Compiler.RC2.Opts.FoldrLoop (rc2/doc/foldr-loop.md): the overflow it prevents
# needs an 8 MB stack to show, so this looks at the loops too.
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
tests="$here/.."
on="$TMP/${name}_rc2.rcexpr"

# `polymorphic` and the direct uses alike: the loop a function takes is
# either its own or inlined where it is called.
made="$(grep -c '^def .*rc2_foldrLoop' "$on" || true)"
if [ "$made" -ge 1 ]; then
    pass "$made function(s) made for folds"
else
    fail "no rc2_foldrLoop in $on"
fi

off="$TMP/${name}_off"
if ( cd "$tests" && "$rc2" --cg rc2 --directive dumprcexpr --directive nofoldrloop "$name/$name.idr" -o "$off" ) \
        > "$off.log" 2>&1 && [ -f "$off.rcexpr" ]; then
    left="$(grep -c 'foldrLoop_' "$off.rcexpr" || true)"
    if [ "$left" = "0" ]; then pass "nofoldrloop: none"; else fail "nofoldrloop: $left mention(s) in $off.rcexpr"; fi
else
    fail "nofoldrloop build failed, see $off.log"
fi

stop="$TMP/${name}_stop"
if ( cd "$tests" && "$rc2" --cg rc2 "$name/Stop.idr" -o "$stop" ) > "$stop.log" 2>&1; then
    out="$("$stop")"
    status=$?
    if [ "$status" = "7" ] && [ "$out" = $'1\n2' ]; then
        pass "exitWith in the middle of a for_ stops it"
    else
        fail "exitWith in the middle: status $status, output '$out'"
    fi
else
    fail "Stop.idr failed to compile, see $stop.log"
fi
