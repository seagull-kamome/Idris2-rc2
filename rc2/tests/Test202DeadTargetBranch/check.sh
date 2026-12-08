#!/usr/bin/env bash
# Post-compile check run by verify.sh (see its "Per-test checks"
# comment); by hand: ./TestN/check.sh "$PWD/build" TestN
# The branch a comparison with `codegen` or `os` does not take is gone: verify.sh's own build of
# the program only succeeds so. Here: with `noconstfold` the branches stay and the build fails,
# and OsBranch.idr's C, for each `target-os` (whatever OS runs the tests), calls the function of
# that OS's branch only and includes that OS's header only.
set -u
TMP="$1"
name="$2"
pass() { echo "PASS  $name ($1)"; }
fail() { echo "FAIL  $name ($1)"; }

here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"

# The compiler exits 0 even when the C compiler fails, so the callers look for the executable.
compile() {
    local src="$1" tag="$2"; shift 2
    ( cd "$here/.." && "$rc2" --cg rc2 "$@" "$name/$src" -o "$TMP/${name}_$tag" ) > "$TMP/${name}_$tag.log" 2>&1
}

compile "$name.idr" kept --directive noconstfold
if [ ! -x "$TMP/${name}_kept" ]; then
    pass "noconstfold: the branches stay and the build fails"
else
    fail "noconstfold: built though the branches call what rc2 cannot build (see $TMP/${name}_kept.log)"
fi

# The functions OsBranch.idr's C calls, sorted, space-separated.
called() { grep -oE 'rc2test_only_[a-z]+\(' "$TMP/${name}_os_$1.c" | tr -d '(' | sort -u | tr '\n' ' ' | sed 's/ $//'; }
# The headers it includes, as the same names.
included() { grep -oE '^#include <rc2test_[a-z]+\.h>' "$TMP/${name}_os_$1.c" | sed -E 's/.*<rc2test_([a-z]+)\.h>/rc2test_only_\1/' | sort -u | tr '\n' ' ' | sed 's/ $//'; }

for want in "windows:rc2test_only_windows" \
            "Linux:rc2test_only_linux rc2test_only_other" \
            "macOS:rc2test_only_other" \
            "dynamic:rc2test_only_linux rc2test_only_other rc2test_only_windows"; do
    t="${want%%:*}"
    compile OsBranch.idr "os_$t" --directive nocc --directive "target-os=$t"
    if [ ! -f "$TMP/${name}_os_$t.c" ]; then
        fail "target-os=$t: no C (see $TMP/${name}_os_$t.log)"
    elif [ "$(called "$t")" = "${want#*:}" ] && [ "$(included "$t")" = "${want#*:}" ]; then
        pass "target-os=$t: calls and includes for ${want#*:}"
    else
        fail "target-os=$t: calls $(called "$t"), includes for $(included "$t"), want ${want#*:} (see $TMP/${name}_os_$t.c)"
    fi
done
