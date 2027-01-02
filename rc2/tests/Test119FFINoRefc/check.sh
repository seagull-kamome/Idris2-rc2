#!/usr/bin/env bash
# Post-compile check run by verify.sh. See rc2/doc/ffi-cexpr.md.
set -u
name="$2"
c="$1/${name}_rc2.c"
[ -f "$c" ] || { echo "FAIL  $name (no generated C in $c)"; exit 0; }

# The GMP expressions also have C twins, which must stay unused.
shims="$(grep -c 'idris2rc2_test128_gmp' "$c" || true)"

# Integer results: `$r` expands to the allocated out-parameter inside the
# expression (`mpz_add(retVal->v, ...)`), emitted as a bare statement, and
# no implicit leading out-parameter is added on top (the `C:` convention).
# An Integer argument is marshalled as for `C:` (`idris2rc2_integerView`).
add="$(grep -cE '^ *mpz_add\(retVal->v, \(\(\(mpz_ptr\)idris2rc2_integerView\(var_1, [^;]*\(\(\(mpz_ptr\)idris2rc2_integerView\(var_2, [^;]*\);$' "$c" || true)"
inl="$(grep -cE '^ *mpz_pow_ui\(tmp_[0-9]+->v, \(\(\(mpz_ptr\)idris2rc2_integerView\(' "$c" || true)"
bad="$(grep -cE 'mpz_(add|mul|sub|pow_ui|set_si|set_ui)\(([a-zA-Z_0-9]+)->v, \2->v' "$c" || true)"
set1="$(grep -cE '^ *mpz_set_si\(retVal->v, \(long\)\(' "$c" || true)"
rep="$(grep -cE '^ *\(mpz_set_si\(retVal->v, 3\), mpz_mul\(retVal->v, .*, retVal->v\), mpz_add_ui\(retVal->v, retVal->v, 1\)\);$' "$c" || true)"
if [ "$shims" = 0 ] && [ "$add" -ge 1 ] && [ "$inl" -ge 1 ] && [ "$set1" -ge 1 ] && [ "$rep" -ge 1 ] && [ "$bad" = "0" ]; then
    echo "PASS  $name (GMP expressions use \$r as the out-parameter without calling C twins)"
else
    echo "FAIL  $name (GMP shims $shims, mpz_add $add, mpz_pow_ui inline $inl, mpz_set_si $set1, repeated \$r $rep, doubled out-parameter $bad in $c)"
fi
