#!/usr/bin/env bash
# verify.sh calls this with the build directory and test name.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
name="$2"
work="$1/${name}_roots"
status=0
fail() { echo "FAIL  $name ($1, see $work)"; status=1; }
stop() { fail "$1"; exit 1; }
rm -rf "$work" && mkdir -p "$work/inc" "$work/lib" || stop "setup"
cp "$here/Root.idr" "$work/inc/"
cp "$here"/{Root,MemoLib}.idr "$work/lib/"

# A failed per-module compile can silently fall back. Require the module's object and dump.
(cd "$work/inc" && "$rc2" --cg rc2 --inc rc2 --no-prelude --directive dumprcexpr --check Root.idr) \
    > "$work/inc.log" 2>&1 || stop "incremental build"
obj=$(find "$work/inc/build" -name Root.o -print -quit)
if [[ -f "$obj" && $(grep -Fc 'memoize Root.answer ' "${obj%.o}.rcexpr") == 1 ]]; then
    echo "PASS  $name (one memo for the module root)"
else
    fail "expected Root.o and one memo for Root.answer"
fi

# Leave the call to via in twice for the late run. Its first splice moves
# Root.answer into via, so checking via at the start of the round is too early.
(cd "$work/lib" && "$rc2" --cg rc2 --directive staticlib --directive dumprcexpr \
    --directive noinline --directive noearlyinline MemoLib.idr -o memo) \
    > "$work/lib.log" 2>&1 || stop "static library build"
out="$work/lib/build/exec"
gcc -I"$(idris2 --libdir)/support/rc2" -I"$out" "$here/host.c" "$out/libmemo.a" \
    $(cat "$out/memo.link") -o "$work/host" > "$work/host.log" 2>&1 || stop "host link"
if printf AX | "$work/host"; then
    echo "PASS  $name (the C export and its caller share the first byte)"
else
    fail "the C host expected A and B"
fi
if [[ $(grep -Fc 'memoize Root.answer ' "$out/memo.rcexpr") == 1 ]] &&
   ! grep -Fq 'def Root.answer ' "$out/memo.rcexpr"; then
    echo "PASS  $name (the private memo moves once and stays in the exported function)"
else
    fail "expected one moved memo for Root.answer"
fi
exit "$status"
