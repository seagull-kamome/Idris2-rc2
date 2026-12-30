#!/usr/bin/env bash
# Builds libs/sdl3 and the libs/opengl it depends on, installs both into the
# shared install/ prefix, checks that the misuse in Rejected.idr does not
# compile, builds TestSDL3 with rc2, runs it on SDL's `dummy` video driver (no
# display needed) and compares its output with TestSDL3.expected. Then runs it
# again under valgrind, which must find no invalid access and nothing
# definitely lost.
#
# Usage: ./verify.sh [--no-valgrind]
#
# Needs SDL3 with its headers, pkg-config, gcc and gmp, and a built
# rc2/build/exec/idris2-rc2. See libs/notcurses/tests/verify.sh for why it
# installs into the shared prefix.
set -euo pipefail

tests="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
package="$(dirname "$tests")"
repo="$(dirname "$(dirname "$package")")"
idris2rc2="$repo/rc2/build/exec/idris2-rc2"

fail() { echo "FAIL  $1"; exit 1; }

[[ -x "$idris2rc2" ]] || fail "rc2/build/exec/idris2-rc2 not found: build it first"
# shellcheck source=/dev/null
source "$repo/env.sh"

make -C "$package/support/c" clean
(cd "$repo/libs/opengl" && idris2 --install opengl.ipkg)
(cd "$package" && idris2 --install sdl3.ipkg)

cd "$tests"
rm -f build/ttc/*/Rejected.tt*
idris2 -p rc2base -p opengl -p sdl3 --check Rejected.idr || fail "Rejected.idr"
echo "PASS  Rejected"

IDRIS2_CFLAGS="$(pkg-config --cflags sdl3) ${IDRIS2_CFLAGS:-}" \
IDRIS2_LDFLAGS="$(pkg-config --libs-only-L sdl3) ${IDRIS2_LDFLAGS:-}" \
    "$idris2rc2" --cg rc2 -p rc2base -p opengl -p sdl3 -o TestSDL3 TestSDL3.idr

export SDL_VIDEO_DRIVER=dummy
timeout 60 build/exec/TestSDL3 > build/TestSDL3.out || fail "TestSDL3 exited with $?"
diff TestSDL3.expected build/TestSDL3.out || fail "TestSDL3: unexpected output"
echo "PASS  TestSDL3"

[[ "${1:-}" != --no-valgrind ]] || exit 0
# With the cell pool on, valgrind would not see a lost cell.
IDRIS2RC2_POOL=0 timeout 300 valgrind --error-exitcode=9 --leak-check=full --errors-for-leak-kinds=definite \
    build/exec/TestSDL3 > build/TestSDL3.out 2> build/TestSDL3.valgrind \
    || fail "TestSDL3 under valgrind: see $tests/build/TestSDL3.valgrind"
diff TestSDL3.expected build/TestSDL3.out || fail "TestSDL3 under valgrind: unexpected output"
echo "PASS  TestSDL3 (valgrind)"
