#!/usr/bin/env bash
# Builds libs/stb-image, installs it into the shared install/ prefix, checks that the
# misuse in Rejected.idr does not compile, builds TestSTBImage with rc2, runs it and
# compares its output with TestSTBImage.expected. Then runs it again under valgrind,
# which must find no invalid access and nothing definitely lost.
#
# Usage: ./verify.sh [--no-valgrind]
#
# Needs gcc, gmp and a built rc2/build/exec/idris2-rc2. See
# libs/notcurses/tests/verify.sh for why it installs into the shared prefix.
set -euo pipefail

# The messages of the system are in the expected output.
export LC_ALL=C.UTF-8

tests="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
package="$(dirname "$tests")"
repo="$(dirname "$(dirname "$package")")"
idris2rc2="$repo/rc2/build/exec/idris2-rc2"

fail() { echo "FAIL  $1"; exit 1; }

[[ -x "$idris2rc2" ]] || fail "rc2/build/exec/idris2-rc2 not found: build it first"
# shellcheck source=/dev/null
source "$repo/env.sh"

make -C "$package/support/c" clean
(cd "$package" && idris2 --install stb-image.ipkg)

cd "$tests"
rm -f build/ttc/*/Rejected.tt* build/exec/TestSTBImage
idris2 -p stb-image --check Rejected.idr || fail "Rejected.idr"
echo "PASS  Rejected"

"$idris2rc2" --cg rc2 -p stb-image -o TestSTBImage TestSTBImage.idr

timeout 60 build/exec/TestSTBImage > build/TestSTBImage.out || fail "TestSTBImage exited with $?"
diff TestSTBImage.expected build/TestSTBImage.out || fail "TestSTBImage: unexpected output"
echo "PASS  TestSTBImage"

[[ "${1:-}" != --no-valgrind ]] || exit 0
# With the cell pool on, valgrind would not see a lost cell.
IDRIS2RC2_POOL=0 timeout 300 valgrind --error-exitcode=9 --leak-check=full --errors-for-leak-kinds=definite \
    build/exec/TestSTBImage > build/TestSTBImage.out 2> build/TestSTBImage.valgrind \
    || fail "TestSTBImage under valgrind: see $tests/build/TestSTBImage.valgrind"
diff TestSTBImage.expected build/TestSTBImage.out || fail "TestSTBImage under valgrind: unexpected output"
echo "PASS  TestSTBImage (valgrind)"
