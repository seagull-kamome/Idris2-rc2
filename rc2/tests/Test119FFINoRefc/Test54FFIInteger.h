// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

#include <gmp.h>
#include <stdint.h>

char *idris2rc2_test54_toDecimalString(mpz_t x);

// absorbed from former Test55FFIIntegerReturn.h -- `result` (the
// Integer return value's own out-parameter) is always the *first*
// parameter, matching GMP's own convention.
void idris2rc2_test55_fromDecimalString(mpz_t result, const char *s);
void idris2rc2_test55_fromDecimalStringIO(mpz_t result, const char *s);
void idris2rc2_test55_addInt(mpz_t result, mpz_t x, int64_t y);
void idris2rc2_test55_addIntIO(mpz_t result, mpz_t x, int64_t y);

// Integer results/arguments (the `$r` section): the out-parameter comes
// first, as for every `C:` Integer result.
void idris2rc2_test128_gmpadd(mpz_t r, mpz_t a, mpz_t b);
void idris2rc2_test128_gmpmul(mpz_t r, mpz_t a, mpz_t b);
void idris2rc2_test128_gmpsub(mpz_t r, mpz_t a, mpz_t b);
void idris2rc2_test128_gmpfromint(mpz_t r, int64_t a);
void idris2rc2_test128_gmppow(mpz_t r, mpz_t a, int64_t n);
void idris2rc2_test128_gmp42(mpz_t r);
void idris2rc2_test128_gmp3x1(mpz_t r, mpz_t a);
int64_t idris2rc2_test128_gmpsgn(mpz_t a);
