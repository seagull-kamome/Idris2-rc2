#!/usr/bin/env bash
# Builds and runs stringmodel.c against the runtime: random operations compared
# with a plain model, every end of a String alive at once, two readers of one
# String, and threads that share Strings. Under AddressSanitizer and
# UndefinedBehaviorSanitizer; the threads under ThreadSanitizer.
# Usage: ./run.sh [operations per seed]
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC2_DIR="$(cd "$HERE/../.." && pwd)"
SUP="$RC2_DIR/support/rc2"
OUT="${STRING_TEST_OUT:-$RC2_DIR/tests/build/strings}"
OPERATIONS="${1:-8000}"
mkdir -p "$OUT"
status=0

build() { # build <name> <cflags...>
  local name=$1; shift
  ${CC:-gcc} -std=gnu11 -w "$@" -pthread -I "$SUP" -o "$OUT/stringmodel_$name" \
    "$HERE/stringmodel.c" "$SUP"/idris2rc2_*.c -lgmp -lm 2> "$OUT/stringmodel_$name.log" && return
  echo "FAIL  strings ($name): build, see $OUT/stringmodel_$name.log"
  return 1
}
run() { # run <build> <arguments of stringmodel...>
  local name=$1; shift
  local log="$OUT/$name-${*// /-}.out"
  log="${log// /-}"
  if "$OUT/stringmodel_$name" "$@" > "$log" 2>&1; then
    echo "PASS  strings ($*, $name)"
  else
    echo "FAIL  strings ($*, $name): see $log"; tail -n 5 "$log"; status=1
  fi
}

if build asan -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined; then
  for seed in 1 2 3 4 5 6; do run asan model "$seed" "$OPERATIONS"; done
  run asan tails
  run asan readers
else status=1; fi
if build tsan -O1 -g -fsanitize=thread; then run tsan threads; else status=1; fi
exit $status
