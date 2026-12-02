#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh build TestN
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

# LateInline splices the non-`%inline` `bind` into `run` after RC
# annotation, leaving closures built and applied at once; the post-RC
# fold (doc/world-arity-raising.md's "Post-RC fold") turns both into
# calls, so nothing in `run` applies a closure.
# `--directive noapplyfold` fails this.
applies="$(awk '/^def /{d=$2} /^ *apply /{if (d ~ /Main_run|Main\.run|Main\.\{run/) n++} END{print n+0}' "$TMP/${name}_rc2.rcexpr")"
if [ "$applies" = "0" ]; then
    pass "post-RC fold -- no apply left in run"
else
    fail "$applies apply(s) left in run in $TMP/${name}_rc2.rcexpr"
fi

# The worker keeps the two native Int arguments. The world can be eliminated
# if proven constant, or carried boxed across the loop in this fixture.
if awk '
    /^def \{idris2rc2_worker_Main_step_[0-9]+:[0-9]+\} / {
        workers++
        if ($0 ~ /args= \["v[0-9]+:Native Int", "v[0-9]+:Native Int"(, "v[0-9]+:Boxed")?\] ret=/) valid++
    }
    END { exit !(workers == 1 && valid == 1) }
' "$TMP/${name}_rc2.rcexpr"; then
    pass "step keeps two native Int arguments, with an optional boxed world"
else
    fail "unexpected step worker arguments in $TMP/${name}_rc2.rcexpr"
fi
