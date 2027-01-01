#!/usr/bin/env bash
# The output is the same if the read stays before the branch.
set -u
name="$2"
dump="$1/${name}_rc2.rcexpr"
if awk '
    /^def / {
        inside = ($2 == "Main.sinkableStructGet" || $2 ~ /_Main_sinkableStructGet:/)
        arm = ""
    }
    !inside { next }
    $1 == "u:" { arm = $2 }
    $1 == "structGet" { reads++; if (arm == "1:B8") cell = $2 }
    $1 == "drop" && arm == "0:B8" { dropped = $2 }
    END { exit !(reads == 1 && cell != "" && dropped == "[" cell "]") }
' "$dump"; then
    echo "PASS  $name (sinkableStructGet reads the cell on True and drops it on False)"
else
    echo "FAIL  $name (expected a field read on True and a drop on False in sinkableStructGet, see $dump)"
fi
