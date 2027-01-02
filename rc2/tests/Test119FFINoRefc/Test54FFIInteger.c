// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

// Companion C implementation for Test119FFINoRefc/FFIInteger.idr's own %foreign
// declaration.

#include "Test54FFIInteger.h"

// Thread-local fixed buffer, same leak-avoidance pattern as
// support/rc2/idris_net.c's own idrnet_addrToString -- packCFType's
// own idris2rc2_mkString always copies this immediately, so there is
// nothing to free either way, unlike returning a fresh mpz_get_str
// malloc(NULL, ...) allocation would be. Sized generously past this
// test's own 30-digit value plus a sign and NUL.
static _Thread_local char buf[256];

char *idris2rc2_test54_toDecimalString(mpz_t x) {
    mpz_get_str(buf, 10, x);
    return buf;
}

// idris2rc2_test55_* absorbed from former Test55FFIIntegerReturn.c.
// `result` is always a fresh, already-`mpz_init`'d mpz_t the Idris
// side allocated -- see Compiler.RC2.EmitUtil's own packCFType
// CFInteger case.

void idris2rc2_test55_fromDecimalString(mpz_t result, const char *s) {
    mpz_set_str(result, s, 10);
}

void idris2rc2_test55_fromDecimalStringIO(mpz_t result, const char *s) {
    mpz_set_str(result, s, 10);
}

void idris2rc2_test55_addInt(mpz_t result, mpz_t x, int64_t y) {
    mpz_add_ui(result, x, (unsigned long)y);
}

void idris2rc2_test55_addIntIO(mpz_t result, mpz_t x, int64_t y) {
    mpz_add_ui(result, x, (unsigned long)y);
}

void idris2rc2_test128_gmpadd(mpz_t r, mpz_t a, mpz_t b) { mpz_add(r, a, b); }
void idris2rc2_test128_gmpmul(mpz_t r, mpz_t a, mpz_t b) { mpz_mul(r, a, b); }
void idris2rc2_test128_gmpsub(mpz_t r, mpz_t a, mpz_t b) { mpz_sub(r, a, b); }
void idris2rc2_test128_gmpfromint(mpz_t r, int64_t a) { mpz_set_si(r, (long)a); }
void idris2rc2_test128_gmppow(mpz_t r, mpz_t a, int64_t n) { mpz_pow_ui(r, a, (unsigned long)n); }
void idris2rc2_test128_gmp42(mpz_t r) { mpz_set_ui(r, 42); }
void idris2rc2_test128_gmp3x1(mpz_t r, mpz_t a)
{
    mpz_set_si(r, 3);
    mpz_mul(r, a, r);
    mpz_add_ui(r, r, 1);
}
int64_t idris2rc2_test128_gmpsgn(mpz_t a) { return mpz_sgn(a); }
