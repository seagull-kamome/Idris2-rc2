#include "idris2rc2_numeric.h"
#include "idris2rc2_utf8.h"

#include <inttypes.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

// Every one-line wrapper (unbox, apply a C operator or a
// single library call, box the result) lives as `static inline` in
// numeric.h, so the C compiler can inline it at each call site
// rather than always paying for a real function call. Only the genuinely
// multi-statement functions below -- a real algorithm (Euclidean division
// for Integer), a shared non-trivial helper (`idris2rc2_integerLsb`) plus its
// dependent callers (can't move just the callers: the helper is `static`,
// so a copy would be needed in every translation unit that inlines a
// caller, and it isn't a one-liner itself), or measure-then-format string
// conversions -- stay defined here.

// ---- Integer (arbitrary precision, via GMP) ----
IDRIS2RC2_Value *idris2rc2_integerBinopSlow(IDRIS2RC2_Value *x, IDRIS2RC2_Value *y, idris2rc2_mpz_binop fn) {
  IDRIS2RC2_IntegerView xb, yb;
  mpz_srcptr xv = idris2rc2_integerView(x, &xb);
  mpz_srcptr yv = idris2rc2_integerView(y, &yb);
  IDRIS2RC2_Integer *dst = idris2rc2_isUnique(x) ? (IDRIS2RC2_Integer *)x
                          : idris2rc2_isUnique(y) ? (IDRIS2RC2_Integer *)y
                          : idris2rc2_mkInteger();
  fn(dst->v, xv, yv);
  if ((IDRIS2RC2_Value *)dst != x) idris2rc2_drop(x);
  if ((IDRIS2RC2_Value *)dst != y) idris2rc2_drop(y);
  return idris2rc2_integerNormalize(dst);
}

IDRIS2RC2_Value *idris2rc2_integerShiftSlow(IDRIS2RC2_Value *x, IDRIS2RC2_Value *y, int left) {
  IDRIS2RC2_IntegerView xb, yb;
  mpz_srcptr xv = idris2rc2_integerView(x, &xb);
  mpz_srcptr yv = idris2rc2_integerView(y, &yb);
  if (mpz_sgn(yv) < 0) left = !left;
  // `mpz_get_ui` alone would keep the low 64 bits of a larger count. The
  // largest one shifts everything out, or is more than GMP can shift left by.
  mp_bitcnt_t count = mpz_cmpabs_ui(yv, ULONG_MAX) < 0 ? mpz_get_ui(yv) : ULONG_MAX;
  IDRIS2RC2_Integer *dst = idris2rc2_isUnique(x) ? (IDRIS2RC2_Integer *)x : idris2rc2_mkInteger();
  if (left)
    mpz_mul_2exp(dst->v, xv, count);
  else
    mpz_fdiv_q_2exp(dst->v, xv, count);
  if ((IDRIS2RC2_Value *)dst != x) idris2rc2_drop(x);
  idris2rc2_drop(y);
  return idris2rc2_integerNormalize(dst);
}

IDRIS2RC2_Value *idris2rc2_integerNegateSlow(IDRIS2RC2_Value *x) {
  IDRIS2RC2_Integer *dst = idris2rc2_isUnique(x) ? (IDRIS2RC2_Integer *)x : idris2rc2_mkInteger();
  mpz_neg(dst->v, ((IDRIS2RC2_Integer *)x)->v);
  if ((IDRIS2RC2_Value *)dst != x) idris2rc2_drop(x);
  return idris2rc2_integerNormalize(dst);
}

int idris2rc2_integerCmpSlow(IDRIS2RC2_Value *x, IDRIS2RC2_Value *y) {
  IDRIS2RC2_IntegerView xb, yb;
  return mpz_cmp(idris2rc2_integerView(x, &xb), idris2rc2_integerView(y, &yb));
}

int idris2rc2_integerEqualsLiteral(IDRIS2RC2_Value *x, char const *digits) {
  if (idris2rc2_is_unboxed(x))
    return 0;
  mpz_t lit;
  mpz_init_set_str(lit, digits, 10);
  int eq = mpz_cmp(((IDRIS2RC2_Integer *)x)->v, lit) == 0;
  mpz_clear(lit);
  return eq;
}

// Euclidean: the remainder is never negative.
IDRIS2RC2_Value *idris2rc2_div_Integer(IDRIS2RC2_Value *x, IDRIS2RC2_Value *y) {
  if (idris2rc2_integer_both_imm(x, y) && idris2rc2_imm_signed(y) != 0) {
    int64_t a = idris2rc2_imm_signed(x);
    int64_t b = idris2rc2_imm_signed(y);
    int64_t q = a / b;
    if (a % b < 0)
      q += b > 0 ? -1 : 1;
    return idris2rc2_mkIntegerI64(q);
  }
  IDRIS2RC2_IntegerView xb, yb;
  mpz_srcptr xv = idris2rc2_integerView(x, &xb);
  mpz_srcptr yv = idris2rc2_integerView(y, &yb);
  mpz_t rem, yq;
  mpz_inits(rem, yq, NULL);
  mpz_mod(rem, xv, yv);
  mpz_sub(yq, xv, rem);
  IDRIS2RC2_Integer *r = idris2rc2_mkInteger();
  mpz_divexact(r->v, yq, yv);
  mpz_clears(rem, yq, NULL);
  return idris2rc2_integerNormalize(r);
}

// ---- casts to fixed-width string ----
// The digits are written backwards into a buffer on the stack, and the String
// is made once at its length: snprintf would parse its format, and be called
// twice to learn the length first.
static IDRIS2RC2_Value *idris2rc2_decimalString(uint64_t u, bool negative) {
  char buf[21]; // UINT64_MAX has 20 digits; INT64_MIN has 19 and a sign
  char *p = buf + sizeof buf;
  do {
    *--p = (char)('0' + u % 10);
    u /= 10;
  } while (u);
  if (negative)
    *--p = '-';
  return (IDRIS2RC2_Value *)idris2rc2_mkStringLen(p, (size_t)(buf + sizeof buf - p));
}
// The magnitude through uint64_t, so that minBound has one.
#define IDRIS2RC2_CAST_TO_STRING_SIGNED(FROM, FCTY, FGET)                       \
  IDRIS2RC2_Value *idris2rc2_cast_##FROM##_to_string(IDRIS2RC2_Value *x) {      \
    FCTY v = FGET(x);                                                            \
    return idris2rc2_decimalString(v < 0 ? -(uint64_t)v : (uint64_t)v, v < 0);   \
  }
#define IDRIS2RC2_CAST_TO_STRING_UNSIGNED(FROM, FCTY, FGET)                     \
  IDRIS2RC2_Value *idris2rc2_cast_##FROM##_to_string(IDRIS2RC2_Value *x) {      \
    return idris2rc2_decimalString(FGET(x), false);                            \
  }
IDRIS2RC2_CAST_TO_STRING_SIGNED(Int8, int8_t, idris2rc2_to_i8)
IDRIS2RC2_CAST_TO_STRING_SIGNED(Int16, int16_t, idris2rc2_to_i16)
IDRIS2RC2_CAST_TO_STRING_SIGNED(Int32, int32_t, idris2rc2_to_i32)
IDRIS2RC2_CAST_TO_STRING_SIGNED(Int64, int64_t, idris2rc2_to_i64)
IDRIS2RC2_CAST_TO_STRING_UNSIGNED(Bits8, uint8_t, idris2rc2_to_u8)
IDRIS2RC2_CAST_TO_STRING_UNSIGNED(Bits16, uint16_t, idris2rc2_to_u16)
IDRIS2RC2_CAST_TO_STRING_UNSIGNED(Bits32, uint32_t, idris2rc2_to_u32)
IDRIS2RC2_CAST_TO_STRING_UNSIGNED(Bits64, uint64_t, idris2rc2_to_u64)

// ---- Double <-> String: locale-independent, matches the frontend ----
//
// Not snprintf("%f") / atof, which follow the process LC_NUMERIC
// (a "de_DE" locale would print/parse "3,14").
// `cast` is a language-level conversion bound to Idris's numeric-literal
// syntax, which is always '.'-based, so the runtime carries its own
// decimal<->binary code rather than forcing a "C" locale around libc on
// every call. See rc2/doc/runtime-lifecycle.md.
//
// No fast path yet -- every call allocates GMP temporaries. A branch-
// free path (Eisel-Lemire parse, Grisu/Ryu print) is deferred; see
// rc2/TODO.md's "Double <-> String fast path" entry. `Double -> String`
// is not on any hot path today.
//
// LP64 assumption: `unsigned long` is 64-bit, so `mpz_set_ui` / the
// `unsigned long` GMP entry points take a full `uint64_t` mantissa
// directly. This whole backend is Linux/x86-64 only (see env.sh).

// Nearest double to num/den (both strictly > 0), round to nearest,
// ties to even. May return +inf on overflow or 0.0 on underflow.
static double idris2rc2_ratio_to_double(mpz_t num_in, mpz_t den_in) {
  if (mpz_sgn(num_in) == 0) return 0.0;        // guard the scaling loops below
  mpz_t num, den, q, r, r2;
  mpz_inits(num, den, q, r, r2, NULL);
  mpz_set(num, num_in);
  mpz_set(den, den_in);

  long bn = (long)mpz_sizeinbase(num, 2);
  long bd = (long)mpz_sizeinbase(den, 2);
  long s = 53 - (bn - bd);            // scale num by 2^s (or den by 2^-s)
  // Subnormal binary64 values are integer multiples of 2^-1074.
  // Round in those units so ldexp cannot round the quotient a second time.
  if (s > 1074) s = 1074;
  if (s >= 0) mpz_mul_2exp(num, num, (mp_bitcnt_t)s);
  else        mpz_mul_2exp(den, den, (mp_bitcnt_t)(-s));
  mpz_fdiv_qr(q, r, num, den);

  // Normal quotients use 53 bits. At the smallest spacing, keep a
  // shorter quotient (including zero) and use the exact remainder below.
  while (s < 1074 && mpz_sizeinbase(q, 2) < 53) {
    mpz_mul_2exp(num, num, 1); s += 1;
    mpz_fdiv_qr(q, r, num, den);
  }
  while (mpz_sizeinbase(q, 2) > 53) {
    mpz_mul_2exp(den, den, 1); s -= 1;
    mpz_fdiv_qr(q, r, num, den);
  }

  // round: compare 2*r against den
  mpz_mul_2exp(r2, r, 1);
  int c = mpz_cmp(r2, den);
  if (c > 0 || (c == 0 && mpz_odd_p(q))) {
    mpz_add_ui(q, q, 1);
    if (mpz_sizeinbase(q, 2) > 53) { mpz_fdiv_q_2exp(q, q, 1); s -= 1; }
  }

  double mant = mpz_get_d(q);         // exact: q holds at most 53 bits
  double result = ldexp(mant, (int)(-s));
  mpz_clears(num, den, q, r, r2, NULL);
  return result;
}

// mpz_get_d truncates; a cast from Integer rounds to nearest, as on Chez.
double idris2rc2_integerToDoubleSlow(IDRIS2RC2_Value *x) {
  mpz_srcptr v = ((IDRIS2RC2_Integer *)x)->v;
  mpz_t mag, one;
  mpz_init(mag);
  mpz_abs(mag, v);
  mpz_init_set_ui(one, 1);
  double d = idris2rc2_ratio_to_double(mag, one);
  mpz_clears(mag, one, NULL);
  return mpz_sgn(v) < 0 ? -d : d;
}

// ---- String -> number ----
// The type checker works out a cast from String with the cast of the system
// the compiler runs on, which is string->number of Chez Scheme, and a proof
// by Refl can rest on the answer. So a cast at run time has to give the
// same one. string->number reads, besides
// [+|-] digits [. digits] [e [+|-] digits],
//   1/2   1/2e3   1d3 1s3 1f3 1l3   1## (100.0)   1.5|24   +inf.0   -nan.0
// and the complex forms 1+0i and 1@0 when the value is real. Any other
// string is 0. So is a number that is not real or, for an integer type, not
// finite: there the type checker stops with an error.

// num * 10^dexp, or num / den * 10^dexp when `ratio` is set, or `special`
// when that is not 0. An exact number has no '.', '#', '|' or exponent in
// it; the others are doubles on Chez.
typedef struct {
  mpz_t num, den;
  long dexp;
  int neg, exact, ratio;
  int hash;                             // a '#' stands for a digit
  double special;
} idris2rc2_Real;

static void idris2rc2_realInit(idris2rc2_Real *r) {
  memset(r, 0, sizeof *r);
  mpz_inits(r->num, r->den, NULL);
  r->exact = 1;
}

static void idris2rc2_realClear(idris2rc2_Real *r) {
  mpz_clears(r->num, r->den, NULL);
}

static int idris2rc2_realIsExactZero(const idris2rc2_Real *r) {
  return r->exact && mpz_sgn(r->num) == 0;
}

static int idris2rc2_isDigit(char c) { return c >= '0' && c <= '9'; }

// Append the digits at `*p` to `v`. After the first digit of a number, `n`
// of which are read already, a '#' stands for an unknown digit, read as 0;
// no other digit follows it. Returns the new number of digits.
static long idris2rc2_scanDigits(const char **p, mpz_t v, long n, int *hash) {
  for (; idris2rc2_isDigit(**p) && !*hash; (*p)++, n++) {
    mpz_mul_ui(v, v, 10);
    mpz_add_ui(v, v, (unsigned long)(**p - '0'));
  }
  for (; n > 0 && **p == '#'; (*p)++, n++) {
    mpz_mul_ui(v, v, 10);
    *hash = 1;
  }
  return n;
}

// Read one real number at `p` into `r`, which realInit has set up. The
// position after it, or NULL when there is none.
static const char *idris2rc2_scanReal(const char *p, idris2rc2_Real *r) {
  if (*p == '+' || *p == '-') {
    r->neg = *p++ == '-';
    if (strncasecmp(p, "inf.0", 5) == 0 || strncasecmp(p, "nan.0", 5) == 0) {
      r->special = *p == 'i' || *p == 'I' ? HUGE_VAL : NAN;
      r->exact = 0;
      return p + 5;
    }
  }

  int denHash = 0, expo = 0;
  long n = idris2rc2_scanDigits(&p, r->num, 0, &r->hash);
  if (*p == '/' && n > 0) {
    p++;
    r->ratio = 1;
    if (idris2rc2_scanDigits(&p, r->den, 0, &denHash) == 0) return NULL;
  } else if (*p == '.') {
    p++;
    r->exact = 0;
    long all = idris2rc2_scanDigits(&p, r->num, n, &r->hash);
    r->dexp = n - all;
    n = all;
  }
  if (n == 0) return NULL;

  if (*p != '\0' && strchr("esfdlESFDL", *p)) {
    int esign = *++p == '-';
    if (*p == '+' || *p == '-') p++;
    if (!idris2rc2_isDigit(*p)) return NULL;
    long ev = 0;
    for (; idris2rc2_isDigit(*p); p++) {
      ev = ev * 10 + (*p - '0');
      if (ev > 2046) ev = 2047;
    }
    r->dexp += esign ? -ev : ev;
    expo = 1;
    // Chez takes such an exponent for 0 or infinity, whatever the digits.
    if (ev > 2046) {
      if (esign) { mpz_set_ui(r->num, 0); mpz_set_ui(r->den, 1); }
      else if (r->ratio || mpz_sgn(r->num) != 0) r->special = HUGE_VAL;
    }
  }
  // '|' and a number of bits of precision, which change nothing here
  int bits = *p == '|' && idris2rc2_isDigit(p[1]) && (expo || !(r->ratio || r->hash));
  if (bits)
    for (p++; idris2rc2_isDigit(*p); p++) {}

  if (r->ratio && mpz_sgn(r->den) == 0 && !denHash && !expo) return NULL;   // exact
  r->hash |= denHash;
  if (r->hash || expo || bits) r->exact = 0;
  return p;
}

// Read the whole of `s` as one number with a real value.
static int idris2rc2_scanNumber(const char *s, idris2rc2_Real *r) {
  const char *p = idris2rc2_scanReal(s, r);
  if (p == NULL) return 0;
  if (*p == '\0') return 1;

  // Real + imaginary part, or magnitude @ angle
  int ok = 0;
  idris2rc2_Real t;
  idris2rc2_realInit(&t);
  if ((*p == 'i' || *p == 'I') && (*s == '+' || *s == '-')) {
    ok = p[1] == '\0' && idris2rc2_realIsExactZero(r);
  } else if (*p == '+' || *p == '-' || *p == '@') {
    int polar = *p == '@';
    p = idris2rc2_scanReal(polar ? p + 1 : p, &t);
    if (p != NULL && !polar) p = *p == 'i' || *p == 'I' ? p + 1 : NULL;
    if (p != NULL && *p == '\0')
      ok = idris2rc2_realIsExactZero(&t) || (polar && idris2rc2_realIsExactZero(r));
  }
  idris2rc2_realClear(&t);
  return ok;
}

// num / den * 10^dexp, correctly rounded. `den` is not 0.
static double idris2rc2_scaledToDouble(mpz_srcptr num, mpz_srcptr den, long dexp) {
  if (mpz_sgn(num) == 0) return 0.0;
  // ~ log10 of the value
  long mag = (long)mpz_sizeinbase(num, 10) - (long)mpz_sizeinbase(den, 10) + 1 + dexp;
  if (mag > 340) return HUGE_VAL;       // beyond DBL_MAX
  if (mag < -340) return 0.0;           // below the smallest subnormal
  mpz_t n, d;
  mpz_inits(n, d, NULL);
  mpz_ui_pow_ui(d, 10, (unsigned long)(dexp >= 0 ? dexp : -dexp));
  if (dexp >= 0) { mpz_mul(n, num, d); mpz_set(d, den); }
  else           { mpz_mul(d, den, d); mpz_set(n, num); }
  double out = idris2rc2_ratio_to_double(n, d);
  mpz_clears(n, d, NULL);
  return out;
}

// A ratio with an exponent or a '#' in it. Chez rounds num, den and their
// quotient before it scales that, so the last bit can differ from a correct
// rounding of the whole. Not every answer is Chez's when num or den itself
// is beyond DBL_MAX.
static double idris2rc2_ratioToDouble(const idris2rc2_Real *r, mpz_srcptr one) {
  if (mpz_sgn(r->den) == 0) return mpz_sgn(r->num) == 0 ? NAN : HUGE_VAL;
  double n = idris2rc2_scaledToDouble(r->num, one, 0), d = idris2rc2_scaledToDouble(r->den, one, 0);
  double q = n / d;
  if (isinf(n) && isfinite(d) && !r->hash)
    q = idris2rc2_scaledToDouble(r->num, r->den, 0);
  if (r->dexp >= -308 && r->dexp <= 307)
    return q * idris2rc2_scaledToDouble(one, one, r->dexp);
  if (q == 0.0 || !isfinite(q)) return q;
  // Past that the product is exact until its own rounding.
  // q = m * 2^(e - 53)
  int e;
  double frac = frexp(q, &e);
  mpz_t m, two;
  mpz_init_set_d(m, ldexp(frac, 53));
  mpz_init_set_ui(two, 1);
  if (e > 53) mpz_mul_2exp(m, m, (mp_bitcnt_t)(e - 53));
  else        mpz_mul_2exp(two, two, (mp_bitcnt_t)(53 - e));
  q = idris2rc2_scaledToDouble(m, two, r->dexp);
  mpz_clears(m, two, NULL);
  return q;
}

static double idris2rc2_realToDouble(const idris2rc2_Real *r) {
  double out;
  mpz_t one;
  mpz_init_set_ui(one, 1);
  if (r->special != 0.0)
    out = r->special;
  else if (r->ratio && !r->exact)
    out = idris2rc2_ratioToDouble(r, one);
  else
    out = idris2rc2_scaledToDouble(r->num, r->ratio ? r->den : one, r->dexp);
  mpz_clear(one);
  // "-0" is the integer 0, and only "-0.0" is -0.0.
  return r->neg && !idris2rc2_realIsExactZero(r) ? -out : out;
}

// C-string -> double, locale-independent, correctly rounded; 0.0 when the
// string is no number. Reused by the shortest-string formatter for its
// round-trip check, and (declared in numeric.h) by libs/rc2base's
// Data.Double.Convert as the exact fallback its Eisel-Lemire fast path
// defers to on any input its own table-driven approximation can't resolve
// unambiguously.
double idris2rc2_parse_double(const char *p) {
  idris2rc2_Real r;
  idris2rc2_realInit(&r);
  double d = idris2rc2_scanNumber(p, &r) ? idris2rc2_realToDouble(&r) : 0.0;
  idris2rc2_realClear(&r);
  return d;
}

// A NUL inside a String is no part of a number, but would end the C string.
static int idris2rc2_hasNul(const IDRIS2RC2_String *s) {
  return strlen(s->str) != s->len;
}

IDRIS2RC2_Value *idris2rc2_cast_string_to_Double(IDRIS2RC2_Value *x) {
  IDRIS2RC2_String *s = (IDRIS2RC2_String *)x;
  return idris2rc2_mkDouble(idris2rc2_hasNul(s) ? 0.0 : idris2rc2_parse_double(s->str));
}

// Place a decimal point in the significant-digit string `ds` (length
// `nd`, no leading or trailing zero) so that the value is
// 0.<ds> * 10^k, writing a C-parseable literal into `out`. Plain
// notation for k in (-6, 21], `<m>e<n>` otherwise.
static void idris2rc2_place_point(char *out, const char *ds, int nd, long k) {
  int o = 0;
  if (k > -6 && k <= 21) {
    if (k <= 0) {
      out[o++] = '0';
      out[o++] = '.';
      for (long i = 0; i < -k; i++) out[o++] = '0';
      memcpy(out + o, ds, (size_t)nd); o += nd;
    } else if (k >= nd) {
      memcpy(out + o, ds, (size_t)nd); o += nd;
      for (long i = 0; i < k - nd; i++) out[o++] = '0';
      out[o++] = '.';
      out[o++] = '0';
    } else {
      memcpy(out + o, ds, (size_t)k); o += (int)k;
      out[o++] = '.';
      memcpy(out + o, ds + k, (size_t)(nd - k)); o += nd - (int)k;
    }
    out[o] = '\0';
  } else {
    out[o++] = ds[0];
    if (nd > 1) {
      out[o++] = '.';
      memcpy(out + o, ds + 1, (size_t)(nd - 1)); o += nd - 1;
    }
    out[o++] = 'e';
    // integer conversion -- LC_NUMERIC only touches the radix char and
    // (with the unused ' flag) grouping, neither of which applies here.
    sprintf(out + o, "%ld", k - 1);
  }
}

// Shortest decimal string that round-trips to `v` (finite, > 0), into
// `buf` (<= 32 bytes needed). Probe significant-digit counts p = 1..17:
// round `v` to `p` significant decimal digits with an exact GMP
// division, form the literal, and keep the first that re-parses to
// exactly `v`. 17 significant digits always round-trip an IEEE double,
// so the loop always terminates with a match. Declared in numeric.h and
// reused by libs/rc2base's Data.Double.Convert as its Grisu2 fast path's
// exact fallback/correctness backstop.
void idris2rc2_shortest_double(double v, char *buf) {
  uint64_t bits;
  memcpy(&bits, &v, sizeof bits);
  int be = (int)((bits >> 52) & 0x7FF);
  uint64_t frac = bits & 0xFFFFFFFFFFFFFULL;
  uint64_t mant;
  int e2;
  if (be == 0) { mant = frac;                   e2 = -1074; }
  else         { mant = frac | (1ULL << 52);    e2 = be - 1075; }

  int e10 = (int)floor(log10(v));                // rough; off-by-one is self-correcting

  mpz_t num, den, pw, N, R, r2;
  mpz_inits(num, den, pw, N, R, r2, NULL);

  buf[0] = '\0';
  for (int p = 1; p <= 17; p++) {
    // scale v by 10^q10 so the rounded integer has ~p digits:
    long q10 = (long)p - 1 - e10;
    // v * 10^q10 = mant * 2^e2 * 10^q10
    if (q10 >= 0) {
      // = (mant * 5^q10) * 2^(e2 + q10)
      mpz_ui_pow_ui(pw, 5, (unsigned long)q10);
      mpz_mul_ui(num, pw, (unsigned long)mant);   // LP64: mant fits in a ulong
      mpz_set_ui(den, 1);
    } else {
      // = mant * 2^(e2 + q10) / 5^(-q10)
      mpz_set_ui(num, (unsigned long)mant);
      mpz_ui_pow_ui(den, 5, (unsigned long)(-q10));
    }
    long sh = (long)e2 + q10;
    if (sh >= 0) mpz_mul_2exp(num, num, (mp_bitcnt_t)sh);
    else         mpz_mul_2exp(den, den, (mp_bitcnt_t)(-sh));

    // N = round(num / den), ties to even
    mpz_fdiv_qr(N, R, num, den);
    mpz_mul_2exp(r2, R, 1);
    int c = mpz_cmp(r2, den);
    if (c > 0 || (c == 0 && mpz_odd_p(N))) mpz_add_ui(N, N, 1);
    if (mpz_sgn(N) == 0) continue;

    // N holds ~p digits (p <= 17, plus at most one from an off-by-one
    // log10 estimate), so it always fits this buffer.
    char dstr[24];
    mpz_get_str(dstr, 10, N);
    int L = (int)strlen(dstr);
    int strip = 0;
    while (L - strip > 1 && dstr[L - 1 - strip] == '0') strip++;
    int nd = L - strip;
    dstr[nd] = '\0';
    long exp10 = (long)strip - q10;               // value ~ dstr * 10^exp10
    long k = nd + exp10;                          // digits left of the B-D point

    char cand[48];
    idris2rc2_place_point(cand, dstr, nd, k);

    if (idris2rc2_parse_double(cand) == v) { strcpy(buf, cand); break; }
  }
  mpz_clears(num, den, pw, N, R, r2, NULL);
}

IDRIS2RC2_Value *idris2rc2_cast_Double_to_string(IDRIS2RC2_Value *x) {
  double v = idris2rc2_to_double(x);
  char buf[64];
  if (isnan(v)) {
    strcpy(buf, "nan");
  } else if (isinf(v)) {
    strcpy(buf, signbit(v) ? "-inf" : "inf");
  } else if (v == 0.0) {
    strcpy(buf, signbit(v) ? "-0.0" : "0.0");
  } else {
    char body[48];
    idris2rc2_shortest_double(fabs(v), body);
    if (signbit(v)) { buf[0] = '-'; strcpy(buf + 1, body); }
    else            { strcpy(buf, body); }
  }
  size_t n = strlen(buf);
  IDRIS2RC2_String *r = idris2rc2_mkEmptyString(n + 1);
  memcpy(r->str, buf, n + 1);
  return (IDRIS2RC2_Value *)r;
}

// ---- Char ----
IDRIS2RC2_Value *idris2rc2_cast_Char_to_string(IDRIS2RC2_Value *x) {
  uint32_t c = idris2rc2_to_char(x);
  char buf[4];
  int n = idris2rc2_utf8EncodeInto(c, buf);
  IDRIS2RC2_String *r = idris2rc2_mkEmptyString((size_t)n + 1);
  memcpy(r->str, buf, (size_t)n);
  return (IDRIS2RC2_Value *)r;
}

// ---- Integer ----
// The low `bits` bits, two's complement, as a cast from Integer takes them.
static uint64_t idris2rc2_integerLsb(IDRIS2RC2_Value *x, mp_bitcnt_t bits) {
  if (idris2rc2_is_unboxed(x))
    return (uint64_t)idris2rc2_imm_signed(x);
  mpz_t r;
  mpz_init(r);
  mpz_fdiv_r_2exp(r, ((IDRIS2RC2_Integer *)x)->v, bits);
  uint64_t v = mpz_get_ui(r);
  mpz_clear(r);
  return v;
}
IDRIS2RC2_Value *idris2rc2_cast_Integer_to_Int8(IDRIS2RC2_Value *x) { return idris2rc2_mkInt8((int8_t)idris2rc2_integerLsb(x, 8)); }
IDRIS2RC2_Value *idris2rc2_cast_Integer_to_Int16(IDRIS2RC2_Value *x) { return idris2rc2_mkInt16((int16_t)idris2rc2_integerLsb(x, 16)); }
IDRIS2RC2_Value *idris2rc2_cast_Integer_to_Int32(IDRIS2RC2_Value *x) { return idris2rc2_mkInt32((int32_t)idris2rc2_integerLsb(x, 32)); }
// An immediate Integer is an immediate Int64 already (the same layout and range).
IDRIS2RC2_Value *idris2rc2_cast_Integer_to_Int64(IDRIS2RC2_Value *x) {
  if (idris2rc2_is_unboxed(x)) return x;
  return idris2rc2_mkInt64((int64_t)idris2rc2_integerLsb(x, 64));
}
IDRIS2RC2_Value *idris2rc2_cast_Integer_to_Bits8(IDRIS2RC2_Value *x) { return idris2rc2_mkBits8((uint8_t)idris2rc2_integerLsb(x, 8)); }
IDRIS2RC2_Value *idris2rc2_cast_Integer_to_Bits16(IDRIS2RC2_Value *x) { return idris2rc2_mkBits16((uint16_t)idris2rc2_integerLsb(x, 16)); }
IDRIS2RC2_Value *idris2rc2_cast_Integer_to_Bits32(IDRIS2RC2_Value *x) { return idris2rc2_mkBits32((uint32_t)idris2rc2_integerLsb(x, 32)); }
IDRIS2RC2_Value *idris2rc2_cast_Integer_to_Bits64(IDRIS2RC2_Value *x) { return idris2rc2_mkBits64((uint64_t)idris2rc2_integerLsb(x, 64)); }
// Out-of-range and surrogate values give NUL rather than whatever low
// bits survive a truncation.
IDRIS2RC2_Value *idris2rc2_cast_Integer_to_Char(IDRIS2RC2_Value *x) {
  if (!idris2rc2_is_unboxed(x))
    return idris2rc2_mkChar(0);
  int64_t c = idris2rc2_imm_signed(x);
  if ((c >= 0 && c <= 0xD7FF) || (c >= 0xE000 && c <= 0x10FFFF))
    return idris2rc2_mkChar((uint32_t)c);
  return idris2rc2_mkChar(0);
}
IDRIS2RC2_Value *idris2rc2_cast_Integer_to_string(IDRIS2RC2_Value *x) {
  if (idris2rc2_is_unboxed(x))
    return idris2rc2_cast_Int64_to_string(x);
  IDRIS2RC2_String *r = IDRIS2RC2_NEW(IDRIS2RC2_String);
  r->header.tag = IDRIS2RC2_TAG_STRING;
  r->str = mpz_get_str(NULL, 10, ((IDRIS2RC2_Integer *)x)->v);
  r->len = (uint32_t)idris2rc2_checkedStrLen(strlen(r->str));
  return (IDRIS2RC2_Value *)r;
}

// ---- string ----
// Whether the whole of `s` is digits, with a sign in front or none.
// `*out` is then its value modulo 2^64.
static int idris2rc2_plainInteger(const IDRIS2RC2_String *s, uint64_t *out) {
  const char *p = s->str, *end = p + s->len;
  int neg = p < end && *p == '-';
  if (neg || (p < end && *p == '+')) p++;
  if (p == end) return 0;
  uint64_t v = 0;
  for (; p < end; p++) {
    unsigned d = (unsigned)(unsigned char)*p - '0';
    if (d > 9) return 0;
    v = v * 10 + d;
  }
  *out = neg ? 0 - v : v;
  return 1;
}

IDRIS2RC2_Value *idris2rc2_cast_string_to_Integer(IDRIS2RC2_Value *x) {
  IDRIS2RC2_String *s = (IDRIS2RC2_String *)x;
  uint64_t v;
  if (idris2rc2_plainInteger(s, &v)) {
    if (s->len <= 18) return idris2rc2_mkIntegerI64((int64_t)v);
    IDRIS2RC2_Integer *z = idris2rc2_mkInteger();
    mpz_set_str(z->v, s->str + (s->str[0] == '+'), 10);   // it takes no '+'
    return idris2rc2_integerNormalize(z);
  }
  IDRIS2RC2_Value *out = IDRIS2RC2_IMM_INT64(0);
  idris2rc2_Real r;
  idris2rc2_realInit(&r);
  if (!idris2rc2_hasNul(s) && idris2rc2_scanNumber(s->str, &r)) {
    if (r.exact) {
      IDRIS2RC2_Integer *z = idris2rc2_mkInteger();
      if (r.ratio) mpz_tdiv_q(z->v, r.num, r.den);
      else         mpz_set(z->v, r.num);
      if (r.neg) mpz_neg(z->v, z->v);
      out = idris2rc2_integerNormalize(z);
    } else {
      out = idris2rc2_doubleToInteger(idris2rc2_realToDouble(&r));
    }
  }
  idris2rc2_realClear(&r);
  return out;
}

uint64_t idris2rc2_stringToWrapped(IDRIS2RC2_Value *x) {
  uint64_t v;
  if (idris2rc2_plainInteger((IDRIS2RC2_String *)x, &v)) return v;
  IDRIS2RC2_Value *z = idris2rc2_cast_string_to_Integer(x);
  v = (uint64_t)idris2rc2_integerLsb(z, 64);
  idris2rc2_drop(z);
  return v;
}
IDRIS2RC2_Value *idris2rc2_cast_string_to_Char(IDRIS2RC2_Value *x) {
  char const *s = ((IDRIS2RC2_String *)x)->str;
  size_t byteLen = ((IDRIS2RC2_String *)x)->len;
  if (byteLen == 0)
    return idris2rc2_mkChar(0);
  size_t consumed;
  return idris2rc2_mkChar(idris2rc2_utf8DecodeAt(s, byteLen, 0, &consumed));
}
