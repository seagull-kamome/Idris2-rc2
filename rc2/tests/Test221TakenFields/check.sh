#!/usr/bin/env bash
# Post-compile check run by verify.sh. See rc2/doc/inlining.md.
set -u
tmp="$1"
name="$2"
here="$(cd "$(dirname "$0")" && pwd)"
rc2="$here/../../build/exec/idris2-rc2"
off="$tmp/${name}_noinline"
dump="$tmp/${name}_rc2.rcexpr"
fail() { echo "FAIL  $name ($1)"; }

if ! ( cd "$here/.." && IDRIS2_CFLAGS="-I$here" IDRIS2_LDFLAGS="$tmp/${name}_companion.o" \
        "$rc2" --cg rc2 --directive dumprcexpr --directive noinline \
        "$name/$name.idr" -o "$off" ) > "$off.log" 2>&1; then
    fail "noinline build failed, see $off.log"
    exit 0
fi

# Match the reader and its worker. A missing definition cannot show
# whether we removed the constructor or left a call to its builder.
reader() {
    awk -v f="$1" '
        /^def / {
            inside = ($2 == "Main." f || $2 ~ ("_Main_" f "(_borrowed)?:"))
            if (inside) seen = 1
        }
        inside && /Mk(Order|Sorted)|Main\.orderBy/ { record = 1 }
        END { print !seen ? "missing" : (record ? "record" : "fields") }
    ' "$2"
}

for f in readCmp readMany readNearest; do
    on="$(reader "$f" "$dump")"
    disabled="$(reader "$f" "$off.rcexpr")"
    if [ "$on" = fields ] && [ "$disabled" = record ]; then
        echo "PASS  $name ($f reads only its fields, noinline keeps the record)"
    else
        fail "$f expected fields and noinline record, got $on and $disabled"
    fi
done

# The saved output checks argument order and the single evaluation
# of the shared lazy field. Also run the same program without inlining.
if timeout 30 "$off" > "$off.out" 2>&1 && diff -u "$here/$name.expected" "$off.out"; then
    echo "PASS  $name (noinline preserves argument order and sharing)"
else
    fail "noinline output differs, see $off.out"
fi
