#!/usr/bin/env bash
# Builds tools/c-split (plain Chez backend: it only reads and writes text)
# and checks it on hand-written C: sample.c has one of each kind of item the
# tool rewrites (a static prototype and its definition, static constants of a
# named and of an anonymous struct type, a tentative definition, a stray
# `;`, a static inline function, braces and quotes inside literals, a
# preprocessor line inside a body). Cut
# after every function, every part must compile with -Wall -Werror and the
# linked program print what the unsplit one prints. Each refuse-*.c is outside
# what the tool splits and must make it exit with 1.
#
# Usage: ./verify.sh

set -euo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL_DIR="$(dirname "$TESTS_DIR")"
REPO_ROOT="$(cd "$TOOL_DIR/../.." && pwd)"

fail() { echo "FAIL  $1"; exit 1; }

source "$REPO_ROOT/env.sh"

echo "=== Build c-split ==="
(cd "$TOOL_DIR" && idris2 --build c-split.ipkg)

C_SPLIT="$TOOL_DIR/build/exec/c-split"
[[ -x "$C_SPLIT" ]] || fail "build did not produce $C_SPLIT"

OUT="$TOOL_DIR/build/test"
rm -rf "$OUT"
mkdir -p "$OUT/whole" "$OUT/split"

cc -Wall -Werror "$TESTS_DIR/sample.c" -o "$OUT/whole/sample"
want="$("$OUT/whole/sample")"

"$C_SPLIT" --part-bytes 1 "$TESTS_DIR/sample.c" "$OUT/split" > "$OUT/parts.txt" \
    || fail "sample.c was refused"
nparts="$(wc -l < "$OUT/parts.txt")"
[[ "$nparts" -ge 4 ]] || fail "sample.c gave $nparts parts, expected a cut after every function"
objs=()
while read -r p; do
    cc -Wall -Werror -c "$p" -o "${p%.c}.o" || fail "part $p does not compile"
    objs+=("${p%.c}.o")
done < "$OUT/parts.txt"
cc "${objs[@]}" -o "$OUT/split/sample" || fail "the parts do not link"
got="$("$OUT/split/sample")"
[[ "$got" == "$want" ]] || fail "split sample prints '$got', expected '$want'"
echo "PASS  sample.c ($nparts parts)"

# --renumber-locals: the locals of each function and prototype from 0, in
# order of first appearance; literals and comments untouched. The parts must
# still build into the program the unsplit file is, and read as
# renumber.expected (the parts after the header include, in order).
mkdir -p "$OUT/renumber"
cc -Wall -Werror -Wno-unused-label "$TESTS_DIR/renumber.c" -o "$OUT/renumber/whole"
rn_want="$("$OUT/renumber/whole")"
"$C_SPLIT" --renumber-locals --part-bytes 1 "$TESTS_DIR/renumber.c" "$OUT/renumber/split" > "$OUT/renumber/parts.txt" \
    || fail "renumber.c was refused"
objs=()
while read -r p; do
    cc -Wall -Werror -Wno-unused-label -c "$p" -o "${p%.c}.o" || fail "renumbered part $p does not compile"
    objs+=("${p%.c}.o")
done < "$OUT/renumber/parts.txt"
cc "${objs[@]}" -o "$OUT/renumber/split/prog" || fail "the renumbered parts do not link"
rn_got="$("$OUT/renumber/split/prog")"
[[ "$rn_got" == "$rn_want" ]] || fail "renumbered renumber.c prints '$rn_got', expected '$rn_want'"
diff -u "$TESTS_DIR/renumber.expected" \
    <(cat "$OUT/renumber/split/renumber.h"; while read -r p; do tail -n +2 "$p"; done < "$OUT/renumber/parts.txt") \
    || fail "renumber.c renumbered differently (see diff above)"
echo "PASS  --renumber-locals"

# --stable-names --drop-comments (with --renumber-locals, as rc2/bootstrap
# uses them): stable-shifted.c is stable.c with every compiler number and
# every source position in a comment changed, so the two must split into the
# same files, read as stable.expected, and still build into the program.
STABLE_FLAGS=(--renumber-locals --stable-names --drop-comments --part-bytes 1)
mkdir -p "$OUT/stable/a" "$OUT/stable/b"
cp "$TESTS_DIR/stable.c" "$OUT/stable/a/stable.c"
cp "$TESTS_DIR/stable-shifted.c" "$OUT/stable/b/stable.c"
cc -Wall -Werror "$TESTS_DIR/stable.c" -o "$OUT/stable/whole"
st_want="$("$OUT/stable/whole")"
for d in a b; do
    "$C_SPLIT" "${STABLE_FLAGS[@]}" "$OUT/stable/$d/stable.c" "$OUT/stable/$d/split" > "$OUT/stable/$d/parts.txt" \
        || fail "stable.c ($d) was refused"
done
diff -r "$OUT/stable/a/split" "$OUT/stable/b/split" || fail "shifted numbers changed the split text (see diff above)"
objs=()
while read -r p; do
    cc -Wall -Werror -c "$p" -o "${p%.c}.o" || fail "stable part $p does not compile"
    objs+=("${p%.c}.o")
done < "$OUT/stable/a/parts.txt"
cc "${objs[@]}" -o "$OUT/stable/prog" || fail "the stable parts do not link"
st_got="$("$OUT/stable/prog")"
[[ "$st_got" == "$st_want" ]] || fail "stable.c split prints '$st_got', expected '$st_want'"
diff -u "$TESTS_DIR/stable.expected" \
    <(cat "$OUT/stable/a/split/stable.h"; while read -r p; do tail -n +2 "$p"; done < "$OUT/stable/a/parts.txt") \
    || fail "stable.c split differently (see diff above)"
echo "PASS  --stable-names --drop-comments"

# The Makefile from a command file shaped like rc2's (`--directive writecc`):
# relative paths, resolved against `cwd`, and a `$` that make must not expand.
mkdir -p "$OUT/mk/obj"
cp "$TESTS_DIR/sample.c" "$OUT/mk/sample.c"
cat > "$OUT/mk/sample.cmd" <<EOF
cwd $OUT/mk
object obj/sample.o
compile "cc" "-Wall" "-Werror" "-DPRICE=\"\\\$1\"" "-c" "sample.c" "-o" "obj/sample.o"
final "cc" "obj/sample.o" "-o" "obj/sample"
EOF
"$C_SPLIT" --part-bytes 1 --commands "$OUT/mk/sample.cmd" "$OUT/mk/sample.c" "$OUT/mk/split" > /dev/null \
    || fail "no Makefile for sample.c"
make -s -C "$OUT/mk/split" -j4 || fail "the Makefile does not build"
got="$("$OUT/mk/obj/sample")"
[[ "$got" == "$want" ]] || fail "the Makefile's sample prints '$got', expected '$want'"
# What was static is local again in the object the parts make.
nm "$OUT/mk/obj/sample.o" | grep -q ' t helper$' || fail "helper is not local in the merged object"
nm "$OUT/mk/obj/sample.o" | grep -q ' T twice$' || fail "twice is not global in the merged object"
echo "PASS  Makefile ($(grep -c '^[^ ]*\.o:' "$OUT/mk/split/Makefile") parts)"

# `clean` removes what make built, and leaves what c-split wrote.
make -s -C "$OUT/mk/split" clean || fail "make clean failed"
left="$(find "$OUT/mk/obj" "$OUT/mk/split" -name '*.o' -o -name '*.roots' -o -name '*.syms' -o -name sample -type f)"
[[ -z "$left" ]] || fail "make clean left: $left"
[[ -f "$OUT/mk/split/sample.h" && -f "$OUT/mk/split/sample-0.c" ]] || fail "make clean removed the parts"
echo "PASS  make clean"

# A compound literal in an initializer is data, not a function body.
"$C_SPLIT" "$TESTS_DIR/compound.c" "$OUT/compound" > /dev/null || fail "compound.c was refused"
grep -q '^extern Pair p2' "$OUT/compound/compound.h" || fail "compound.c: p2 is not declared extern in the header"
echo "PASS  compound literal in an initializer"

for f in "$TESTS_DIR"/refuse-*.c; do
    name="$(basename "$f")"
    set +e
    "$C_SPLIT" "$f" "$OUT/refused" > /dev/null 2> "$OUT/$name.err"
    code=$?
    set -e
    [[ "$code" -eq 1 ]] || fail "$name: exit code $code, expected 1 ($(cat "$OUT/$name.err"))"
    echo "PASS  $name ($(cat "$OUT/$name.err"))"
done

set +e
"$C_SPLIT" > /dev/null 2>&1
code=$?
set -e
[[ "$code" -eq 2 ]] || fail "no arguments: exit code $code, expected 2"
echo "PASS  usage error"
