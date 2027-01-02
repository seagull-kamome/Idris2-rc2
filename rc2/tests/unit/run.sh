#!/usr/bin/env bash
# Tests of the compiler package itself (src/Main.idr), built with the self-built `idris2` against the
# installed `rc2` package and run; the output is compared with unit.expected. Prints PASS/FAIL lines,
# like pool/run.sh and library/run.sh. It tests `RCExp` built by hand: shapes of a `case` that no program
# of the suite produces (`mkConCase`/`mkConstCase`, `DualABI.structCase`, `structSites`, `CmpMerge.mergeCmp` on a case, constant alternatives made one).
# It builds against the INSTALLED rc2 (`idris2 --install rc2.ipkg` in rc2/; verify.sh does it in its Build
# step, but not with --skip-build): after a change to the compiler, install first, or this tests the old one.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC2_DIR="$(cd "$HERE/../.." && pwd)"
REPO="$(cd "$RC2_DIR/.." && pwd)"
OUT="${UNIT_TEST_OUT:-$RC2_DIR/tests/build/unit}"
source "$REPO/env.sh"
rm -rf "$OUT" && mkdir -p "$OUT"
status=0
cp -r "$HERE/src" "$HERE/unit.ipkg" "$OUT/"
if ( cd "$OUT" && idris2 --build unit.ipkg > build.log 2>&1 ); then
  echo "PASS  unit (built against the installed rc2)"
else
  echo "FAIL  unit (build, see $OUT/build.log)"; tail -n 5 "$OUT/build.log"; exit 1
fi
"$OUT/build/exec/rc2-unit" > "$OUT/unit.out" 2>&1 || echo "exited $?" >> "$OUT/unit.out"
if diff -u "$HERE/unit.expected" "$OUT/unit.out" > "$OUT/diff.txt"; then
  echo "PASS  unit (mkConCase, mkConstCase, structCase, mergeCmp, namedFold)"
else
  echo "FAIL  unit (output, see $OUT/diff.txt)"; head -n 12 "$OUT/diff.txt"; status=1
fi
exit $status
