#!/usr/bin/env bash
# Exercise verify.sh with two stand-in compilers in a disposable tree.
set -eu
ulimit -c 0
here=$(cd "$(dirname "$0")" && pwd)
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
mkdir -p "$root/rc2/build/exec" "$root/rc2/tests/TestRegen"
cd "$root/rc2/tests"
cp "$here"/{verify,build-lock}.sh .
touch ../../env.sh TestRegen/TestRegen.idr
cat > ../build/exec/idris2 <<'EOF'
#!/usr/bin/env bash
# --cg BACKEND ... -o PROGRAM
cp "$2.sh" "${!#}" && chmod +x "${!#}" || exit 1
[ ! -f "$2.fail" ]
EOF
chmod +x ../build/exec/idris2
ln -s idris2 ../build/exec/idris2-rc2
export PATH="$root/rc2/build/exec:$PATH"

saved=TestRegen/TestRegen.expected
run() {
    local status=0
    printf '#!/usr/bin/env bash\n%s\n' "$2" > rc2.sh
    printf '#!/usr/bin/env bash\n%s\n' "$3" > refc.sh
    TEST_TIMEOUT=1 bash verify.sh --skip-build --no-valgrind --only TestRegen \
        --regen-expected > run.log 2>&1 || status=$?
    if [ "$status" -ne "$1" ]; then
        cat run.log
        exit 1
    fi
}

printf 'old\n' > original
cp original "$saved"
reject() {
    run 1 "$1" "$2"
    grep -Fq "FAIL  TestRegen ($3" run.log || { cat run.log; exit 1; }
    cmp original "$saved"
}

reject 'echo new' 'echo new; kill -SEGV $$' 'refc exited'
reject 'echo new' 'echo new; exec sleep 10' 'refc timed out'
reject 'echo new; exit 7' 'echo new' 'rc2 exited 7'
reject 'echo new; echo diagnostic >&2' 'echo new' 'unexpected rc2 stderr'
reject 'echo new' 'echo other' 'output mismatch'
reject 'echo new' 'printf new' 'output mismatch'
reject 'printf "a\0b"' 'printf ab' 'output mismatch'

# A compiler may leave an executable even when it fails.
for backend in rc2 refc; do
    touch "$backend.fail"
    reject 'echo new' 'echo new' "$backend compile error"
    rm "$backend.fail"
done

# Matching output does not excuse a script that stopped partway through.
printf '#!/usr/bin/env bash\nexit 7\n' > TestRegen/check.sh
chmod +x TestRegen/check.sh
reject 'echo new' 'echo new' 'check.sh exited 7'
printf '#!/usr/bin/env bash\necho "FAIL  TestRegen (reported)"\nexit 7\n' > TestRegen/check.sh
reject 'echo new' 'echo new' 'reported'
[ "$(grep -c '^FAIL  ' run.log)" -eq 1 ]
rm TestRegen/check.sh

lint=../../tools/rcexpr-lint/build/exec/rcexpr-lint
mkdir -p "$(dirname "$lint")"
printf '#!/usr/bin/env bash\necho anomaly\nexit 1\n' > "$lint"
chmod +x "$lint"
reject 'echo new' 'echo new' 'rcexpr-lint'
rm "$lint"

# A failed rename must also leave the old file and no partial copy.
printf '#!/usr/bin/env bash\nexit 1\n' > ../build/exec/mv
chmod +x ../build/exec/mv
reject 'echo new' 'echo new' 'could not save'
rm ../build/exec/mv
[ -z "$(find TestRegen -name '*.expected.*' -print)" ]

run 0 'echo new' 'echo new; echo diagnostic >&2'
printf 'new\n' | cmp - "$saved"
grep -qx diagnostic build/TestRegen_refc.err
run 0 ':' ':'
[ -f "$saved" ] && [ ! -s "$saved" ] || exit 1
rm "$saved"
run 1 'echo new' 'exit 1'
[ ! -e "$saved" ]
run 0 'echo new' 'echo new'
printf 'new\n' | cmp - "$saved"
