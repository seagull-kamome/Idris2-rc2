#!/usr/bin/env bash
# Makes src/ again from the current sources, or checks that the compiler built
# from src/ gives src/ back (the fixed point of rc2/doc/self-hosting.md).
#
# The C of rc2-norepl.ipkg is written without compiling it (--directive nocc)
# and cut by tools/c-split into a header and parts, with names that only change
# when what they name does, and no comments, so that a new version adds little
# to git (README.md, "Size in git"). The Makefile here does not come from
# c-split's: that one holds the paths of the machine it ran on.
#
# Usage: ./update.sh           the Chez-built rc2/build/exec/idris2-rc2 writes
#                              the C; src/ is replaced
#        ./update.sh --check   build/exec/idris2-rc2-norepl (make) writes it;
#                              the result must equal src/

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC2_DIR="$(dirname "$HERE")"
REPO="$(dirname "$RC2_DIR")"
CSPLIT="$REPO/tools/c-split/build/exec/c-split"
NAME=idris2-rc2-norepl

source "$REPO/env.sh"

fail() { echo "update.sh: $1" >&2; exit 1; }

[[ -x "$CSPLIT" ]] || (cd "$REPO/tools/c-split" && idris2 --build c-split.ipkg)

# The C of rc2-norepl.ipkg as cut for src/, from the C file $1 into $2.
postprocess() {
  local c="$1" out="$2"
  local whole="$out.whole/$NAME.c"
  rm -rf "$out" "$out.whole"
  mkdir -p "$out.whole"
  cp "$c" "$whole"

  # The compiler's default prefix (upstream's IdrisPaths.yprefix) is a path of
  # this machine. It becomes the macro IDRIS2RC2_BOOT_PREFIX, which the
  # Makefile defines from its own PREFIX, so src/ names nobody's directories.
  # The value is read here, never written down. It is replaced before the
  # split, since --stable-names names a constant after its text.
  local prefix literal pattern
  prefix="$(sed -n 's/^export yprefix : String; yprefix="\(.*\)"$/\1/p' "$REPO/idris2-src/src/IdrisPaths.idr" 2>/dev/null || true)"
  [[ -n "$prefix" ]] || prefix="$(idris2 --prefix)"
  literal="\"$prefix\""
  pattern="$(printf '%s' "$literal" | sed 's/[][\.*^$|]/\\&/g')"
  grep -q -F -- "$literal" "$whole" || fail "the default prefix is not in the C; see README.md"
  sed -i "s|$pattern|IDRIS2RC2_BOOT_PREFIX|g" "$whole"

  # Comments go (most are source positions, which move with every edit);
  # the locals and the numbered names get names that do not move either.
  "$CSPLIT" --renumber-locals --stable-names --drop-comments "$whole" "$out" > /dev/null
  rm -rf "$out.whole"

  if grep -q -r -F -- "$prefix" "$out"; then
    grep -l -r -F -- "$prefix" "$out" >&2
    fail "the prefix is still in the files above in another form"
  fi
}

case "${1:-}" in
  "")
    [[ -x "$RC2_DIR/build/exec/idris2-rc2" ]] || fail "build rc2 first (cd rc2 && idris2 --build rc2.ipkg)"
    # rc2-norepl.ipkg takes rc2 itself from the installed package
    # (`depends = rc2`); built in rc2/ it would find rc2/build/ttc first, and
    # --check, built elsewhere, the installed one. Install it, and build in a
    # directory of its own as --check does, so both read the same rc2.
    (cd "$RC2_DIR" && idris2 --install rc2.ipkg) > "$HERE/build/install.log" 2>&1 \
      || { tail -20 "$HERE/build/install.log"; fail "could not install rc2.ipkg"; }
    work="$HERE/build/update"
    rm -rf "$work"
    mkdir -p "$work"
    cp -r "$RC2_DIR/src_norepl" "$RC2_DIR/rc2-norepl.ipkg" "$work/"
    (cd "$work" && "$RC2_DIR/build/exec/idris2-rc2" --cg rc2 --directive nocc --build rc2-norepl.ipkg) > "$work/build.log" 2>&1 \
      || { tail -20 "$work/build.log"; fail "rc2 could not build rc2-norepl.ipkg"; }
    postprocess "$work/build/exec/$NAME.c" "$HERE/src.new"
    rm -rf "$HERE/src"
    mv "$HERE/src.new" "$HERE/src"
    echo "update.sh: $(ls "$HERE/src" | wc -l) files in src/"
    ;;
  --check)
    [[ -x "$HERE/build/exec/$NAME" ]] || fail "build it first (make -C rc2/bootstrap)"
    work="$HERE/build/check"
    rm -rf "$work"
    mkdir -p "$work"
    cp -r "$RC2_DIR/src_norepl" "$RC2_DIR/rc2-norepl.ipkg" "$work/"
    (cd "$work" && "$HERE/build/exec/$NAME" --cg rc2 --directive nocc --build rc2-norepl.ipkg) > "$work/build.log" 2>&1 \
      || { tail -20 "$work/build.log"; fail "the compiler from src/ could not build rc2-norepl.ipkg"; }
    postprocess "$work/build/exec/$NAME.c" "$work/src"
    diff -r -q "$HERE/src" "$work/src" || fail "the compiler from src/ does not give src/ back"
    echo "update.sh: the compiler from src/ gives src/ back"
    ;;
  *)
    fail "usage: update.sh [--check]"
    ;;
esac
