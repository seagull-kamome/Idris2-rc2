#!/usr/bin/env bash
# One-shot correctness check for libs/sqlite: type-checks the package against
# the plain Chez backend, installs it into the shared install/ prefix rc2 itself
# uses, then builds every test under tests/<TestName>/ with rc2, runs it and diffs
# its stdout against <TestName>.expected, once plainly and once under valgrind
# (no byte definitely lost, no invalid access; see LEAKS_ELSEWHERE). Sibling of
# libs/web/tests/verify.sh -- see that script's header for the fuller rationale.
#
# Usage: ./verify.sh [--no-valgrind]
#
# Requires gcc and libsqlite3 with its header on the compiler's search path,
# rc2base and control-async installed (their tests/verify.sh install them), and
# rc2/build/exec/idris2-rc2 built (see rc2/tests/verify.sh). Without valgrind on
# PATH its step is skipped, loudly.

set -euo pipefail

# rc2's runtime follows the locale of the shell (rc2/doc/runtime-lifecycle.md).
export LC_ALL=C.UTF-8

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$(dirname "$TESTS_DIR")"
REPO_ROOT="$(dirname "$(dirname "$PKG_DIR")")"
IDRIS2RC2="$REPO_ROOT/rc2/build/exec/idris2-rc2"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL  $1"; exit 1; }

VALGRIND=1
[[ "${1:-}" == "--no-valgrind" ]] && VALGRIND=0
if [[ $VALGRIND -eq 1 ]] && ! command -v valgrind > /dev/null; then
    echo "SKIP  valgrind is not on PATH -- leaks are not checked"
    VALGRIND=0
fi

if [[ ! -x "$IDRIS2RC2" ]]; then
    fail "rc2/build/exec/idris2-rc2 not found -- build it first (see rc2/tests/verify.sh)"
fi

# shellcheck source=/dev/null
source "$REPO_ROOT/env.sh"

echo '#include <sqlite3.h>' | gcc -E -x c - > /dev/null 2>&1 \
    || fail "sqlite3.h not found by gcc (install SQLite's development files)"

# name|extra -p packages (sqlite and rc2base are always passed)|what the test covers
TESTS=(
    "TestSQLite||values, parameters, rows, errors, prepared statements, transactions, closing, files"
    "TestSQLiteTypes||what the types refuse, checked while it is built"
    "TestSQLiteThreads||one database for all threads, one for each, a shared statement, closing while in use"
    "TestSQLiteTask|control-async|Control.Task: queries on workers, transactions of many tasks, one that is given up"
)

# Tests whose lost memory may come from another package: Control.Task's `runTask`
# keeps about 1.3 KB of its own scheduler each time it runs. Only what libsqlite3
# allocated counts for them.
LEAKS_ELSEWHERE=" TestSQLiteTask "

echo "=== Check TESTS against the tests/*/ directories ==="
listed=" "
for entry in "${TESTS[@]}"; do listed+="${entry%%|*} "; done
for d in "$TESTS_DIR"/*/; do
    t="$(basename "$d")"
    [[ "$t" == build || "$listed" == *" $t "* ]] || fail "tests/$t/ is not in the TESTS list"
done

echo "=== Chez backend: type-check ==="
(cd "$PKG_DIR" && idris2 --build sqlite.ipkg)

echo "=== Install into the shared install/ prefix ==="
(cd "$PKG_DIR" && idris2 --install sqlite.ipkg)

for entry in "${TESTS[@]}"; do
    IFS='|' read -r t extra desc <<< "$entry"
    pflags=(-p sqlite -p rc2base)
    for p in $extra; do pflags+=(-p "$p"); done
    exe="$TESTS_DIR/$t/build/exec/${t}_verify"

    echo "=== rc2 backend: build $t ($desc) ==="
    # idris2-rc2 exits 0 when only the generated C fails to compile; drop
    # the previous binary so that a failed build cannot pass on its output.
    rm -f "$exe"
    (cd "$TESTS_DIR/$t" && timeout 600 "$IDRIS2RC2" --cg rc2 "${pflags[@]}" -o "${t}_verify" "$t.idr")

    echo "=== Run and diff against $t.expected ==="
    rc=0
    (cd "$TMP" && timeout 60 "$exe" < /dev/null) > "$TMP/actual.out" 2>&1 || rc=$?
    [[ $rc -eq 0 ]] || { cat "$TMP/actual.out"; fail "$t -- exited with status $rc (124 = 60s timeout)"; }
    diff -u "$TESTS_DIR/$t/$t.expected" "$TMP/actual.out" || fail "$t -- output mismatch (see diff above)"
    echo "PASS  $t"

    [[ $VALGRIND -eq 1 ]] || continue
    echo "=== The same under valgrind ==="
    # The pool would hide a leaked or freed cell from valgrind (rc2/tests/verify.sh).
    kinds=definite
    [[ "$LEAKS_ELSEWHERE" == *" $t "* ]] && kinds=none
    (cd "$TMP" && IDRIS2RC2_POOL=0 timeout 900 valgrind --leak-check=full --show-leak-kinds=definite,indirect \
        --errors-for-leak-kinds=$kinds --error-exitcode=99 --log-file="$TMP/valgrind.log" "$exe" < /dev/null) > "$TMP/actual.out" 2>&1 || rc=$?
    [[ $rc -eq 0 ]] || { tail -50 "$TMP/valgrind.log"; fail "$t (valgrind) -- exited with status $rc (99 = errors or leaks, 124 = timeout)"; }
    lost="$(grep -A40 "lost in loss record" "$TMP/valgrind.log" || true)"
    [[ "$lost" != *libsqlite3* ]] || fail "$t (valgrind) -- memory of libsqlite3 was lost"
    diff -u "$TESTS_DIR/$t/$t.expected" "$TMP/actual.out" || fail "$t (valgrind) -- output mismatch (see diff above)"
    echo "PASS  $t (valgrind)"
done
