#!/usr/bin/env bash
# Builds libs/opengl, and libs/sdl3 for a window to draw in, installs both into
# the shared install/ prefix, checks that the misuse in Rejected.idr does not
# compile, builds TestGL with rc2 and runs it on SDL's `offscreen` video driver,
# which makes an OpenGL context through EGL with no display. TestGL draws and
# reads the pixels back; its output must equal TestGL.expected.
#
# Usage: ./verify.sh [--no-valgrind]
#
#   SDL_VIDEO_DRIVER      another driver, e.g. x11 (default: offscreen)
#   LIBGL_ALWAYS_SOFTWARE 0 to test the real GPU (default: 1, Mesa's llvmpipe)
#
# Needs an OpenGL 4.1 driver, besides what ../../sdl3/tests/verify.sh needs.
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
(cd "$package" && idris2 --install opengl.ipkg)
(cd "$repo/libs/sdl3" && idris2 --install sdl3.ipkg)

cd "$tests"
rm -f build/ttc/*/Rejected.tt*
idris2 -p rc2base -p opengl -p sdl3 --check Rejected.idr || fail "Rejected.idr"
echo "PASS  Rejected"

export IDRIS2_CFLAGS="$(pkg-config --cflags sdl3) ${IDRIS2_CFLAGS:-}"
export IDRIS2_LDFLAGS="$(pkg-config --libs-only-L sdl3) ${IDRIS2_LDFLAGS:-}"
"$idris2rc2" --cg rc2 -p rc2base -p opengl -p sdl3 -o TestGL TestGL.idr
(cd ../examples && "$idris2rc2" --cg rc2 -p rc2base -p opengl -p sdl3 -o Triangle Triangle.idr)
echo "PASS  Triangle builds"

export SDL_VIDEO_DRIVER="${SDL_VIDEO_DRIVER:-offscreen}"
export LIBGL_ALWAYS_SOFTWARE="${LIBGL_ALWAYS_SOFTWARE:-1}"
timeout 60 build/exec/TestGL > build/TestGL.out || fail "TestGL exited with $?"
diff TestGL.expected build/TestGL.out || fail "TestGL: unexpected output"
echo "PASS  TestGL"

if build/exec/TestGL before > /dev/null 2> build/TestGL.before; then
    fail "calling OpenGL before load did not stop the program"
fi
grep -q "opengl: glClear: called before Graphics.GL.Context.load" build/TestGL.before \
    || fail "calling OpenGL before load: no message"
echo "PASS  TestGL before load"

[[ "${1:-}" != --no-valgrind ]] || exit 0
IDRIS2RC2_POOL=0 timeout 600 valgrind --error-exitcode=9 --errors-for-leak-kinds=none \
    --leak-check=full --show-leak-kinds=definite --keep-debuginfo=yes \
    build/exec/TestGL > build/TestGL.out 2> build/TestGL.valgrind \
    || fail "TestGL under valgrind: see $tests/build/TestGL.valgrind"
diff TestGL.expected build/TestGL.out || fail "TestGL under valgrind: unexpected output"
# rc2's cell pool is off (IDRIS2RC2_POOL=0), as valgrind does not see into it.
# Mesa loses a few blocks of its own (a plain C program that makes a context
# shows the same), so only a block that the program itself allocated counts:
# one whose first caller above the allocator is in TestGL.
if awk '/are definitely lost/ { left = 2 }
        left && /( at | by )0x/ { if (--left == 0 && /exec\/TestGL\)/) lost = 1 }
        END { exit !lost }' build/TestGL.valgrind; then
    fail "TestGL loses memory: see $tests/build/TestGL.valgrind"
fi
echo "PASS  TestGL (valgrind)"
