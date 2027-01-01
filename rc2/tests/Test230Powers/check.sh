#!/usr/bin/env bash
# Called by verify.sh. Compile both ways so the dump checks the named pass itself.
set -u
tmp="$1"
name="$2"
here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
on="$tmp/$name.on"
off="$tmp/$name.off"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

compile() {
    local out=$1
    shift
    (cd "$here/.." && "$rc2" --cg rc2 --directive dumpnamed "$@" "$name/$name.idr" -o "$out") \
        > "$out.log" 2>&1 && test -s "$out.named"
}
if ! compile "$on" || ! compile "$off" --directive nopowers; then
    fail "could not build both variants, see $on.log and $off.log"
    exit 0
fi

ready=1
for f in Main.upTo Main.upInt Main.guarded Main.loudArg Main.loudTest \
         Main.from Main.doubles Main.weights Main.inRow Main.steps \
         Data.Fin.List.allFins Data.Fin.List1.allFins Data.Vect.allFins; do
    if grep -Fq "{rc2_powers_$f:0} =" "$on.named"; then
        pass "one walk for $f"
    else
        fail "missing worker for $f"
        ready=0
    fi
done
for f in odd swinging other extra seed noisy unchecked loudSteps; do
    if grep -Fq "Main.$f =" "$on.named" && ! grep -Fq "rc2_powers_Main.$f:" "$on.named"; then
        pass "left Main.$f alone"
    else
        fail "expected original Main.$f"
    fi
done
if grep -q 'rc2_powers_' "$off.named"; then fail "nopowers still made a worker"
else pass "nopowers made no workers"; fi

for n in 0 4; do
    if "$off" "$n" > "$off.out" && "$on" "$n" > "$on.out" && cmp -s "$off.out" "$on.out"; then
        pass "identical output for $n"
    else
        fail "output for $n"
    fi
done

# Both builds must finish [0,1,2,3] before the next list fails on its fifth element.
crashes() {
    timeout 60 "$1" "$2" > "$1.out" 2> "$1.err"
    [ "$?" -eq 1 ] && grep -Fxq 'ERROR: the step from 3' "$1.err" &&
        [ "$(tail -n 1 "$1.out")" = '[0, 1, 2, 3]' ]
}
if crashes "$off" 5 && crashes "$on" 5 && cmp -s "$off.out" "$on.out"; then
    pass "first failure at element five"
else
    fail "failure moved or disappeared"
fi

# The tests of all six elements print before the step fails.
late() { "$1" 6 2> /dev/null | tail -n 7 | tr '\n' ' '; }
if [ "$(late "$off")" = "[0, 1, 2, 3] test test test test test test " ] && [ "$(late "$on")" = "$(late "$off")" ]; then
    pass "the step fails after every test"
else
    fail "the step fails before a test"
fi

# Avoid the quadratic run when testing a compiler without the pass.
if [ "$ready" -eq 1 ]; then
    if crashes "$on" 300000 &&
       [ "$(head -n 6 "$on.out")" = "$(printf '%s\n' 44999850000 44999850000 44999850000 300001 224999550000 44999850000)" ]; then
        pass "300000 elements"
    else
        fail "large input"
    fi
fi

# A change to an ordinary export's body need not rebuild Series. A public
# export includes the body in its interface hash, so Powers can use it.
checkMap() (
    set -u
    mode=$1
    cd "$(mktemp -d "$tmp/powers.XXXXXX")" || exit 1
    cp "$here"/incremental/*.idr . || exit 1
    if [ "$mode" = public ]; then
        sed 's/^export %noinline/public export %noinline/' "$here/incremental/Provider.idr" > Provider.idr || exit 1
    fi
    "$rc2" --cg rc2 --inc rc2 --no-prelude --directive dumprcexpr --check Series.idr || exit 1
    cd build/ttc/* || exit 1
    test -s Provider.o && test -s Series.o || exit 1
    grep -q '^def Series.series ' Series.rcexpr || exit 1
    if [ "$mode" = public ]; then
        grep -q 'loop ' Series.rcexpr || exit 1
        if grep -q 'call Provider.transform ' Series.rcexpr; then exit 1; fi
    else
        grep -q 'call Provider.transform ' Series.rcexpr || exit 1
    fi
)
for mode in export public; do
    if checkMap "$mode" > "$on.$mode.log" 2>&1; then
        pass "imported map ($mode)"
    else
        fail "imported map ($mode), see $on.$mode.log"
    fi
done
