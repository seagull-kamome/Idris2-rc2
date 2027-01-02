// The String primitives against a plain array of bytes, which finds every
// character by decoding from the start (rc2/doc/string-positions.md).
//
// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.
//
// Usage: stringmodel model SEED OPERATIONS | tails | readers | threads

#include "idris2rc2_runtime.h"

#define CHECK(cond, ...)                                      \
  do {                                                        \
    if (!(cond)) {                                            \
      printf("%s:%d: %s: ", __FILE__, __LINE__, #cond);       \
      printf(__VA_ARGS__);                                    \
      putchar('\n');                                          \
      exit(1);                                                \
    }                                                         \
  } while (0)

static IDRIS2RC2_String *cell(IDRIS2RC2_Value *v) { return (IDRIS2RC2_String *)v; }
static IDRIS2RC2_Value *newString(char const *b, size_t n) { return (IDRIS2RC2_Value *)idris2rc2_mkStringLen(b, n); }
static IDRIS2RC2_Value *integer(size_t n) { return idris2rc2_mkInt64((int64_t)n); }
static uint32_t charAt(IDRIS2RC2_Value *s, size_t i) {
  return idris2rc2_to_char(idris2rc2_strIndex(idris2rc2_dup(s), integer(i)));
}
static size_t lengthOf(IDRIS2RC2_Value *s) { return (size_t)idris2rc2_to_i64(idris2rc2_strLength(s)); }

// `n` characters, the i-th of them charOf(i).
static IDRIS2RC2_Value *generate(size_t n, uint32_t (*charOf)(size_t)) {
  char *b = malloc(4 * n);
  size_t len = 0;
  for (size_t i = 0; i < n; i++) len += (size_t)idris2rc2_utf8EncodeInto(charOf(i), b + len);
  IDRIS2RC2_Value *s = newString(b, len);
  free(b);
  return s;
}
static uint32_t asciiAt(size_t i) { return 'a' + (uint32_t)(i % 26); }
static uint32_t kanjiAt(size_t i) { return 0x4E00 + (uint32_t)(i % 20000); }
static uint32_t mixedAt(size_t i) { return i % 100 == 7 ? 0x3042 : 'z'; }

// ---- the model ----

typedef struct {
  char *b;
  size_t n;
} Model;

static Model modelOf(char const *b, size_t n) {
  Model m = {malloc(n + 1), n};
  memcpy(m.b, b, n);
  return m;
}
static Model joined(char const *a, size_t na, char const *b, size_t nb) {
  Model m = {malloc(na + nb + 1), na + nb};
  memcpy(m.b, a, na);
  memcpy(m.b + na, b, nb);
  return m;
}
static size_t modelChars(Model m) {
  size_t chars = 0, k;
  for (size_t at = 0; at < m.n; at += k, chars++) idris2rc2_utf8DecodeAt(m.b, m.n, at, &k);
  return chars;
}
static size_t modelOffset(Model m, size_t chars) {
  size_t at = 0, k;
  for (; chars && at < m.n; chars--, at += k) idris2rc2_utf8DecodeAt(m.b, m.n, at, &k);
  return at;
}
static uint32_t modelChar(Model m, size_t i) {
  size_t k;
  return idris2rc2_utf8DecodeAt(m.b, m.n, modelOffset(m, i), &k);
}

static size_t below(size_t n) { return n ? (size_t)rand() % n : 0; }

// Valid text, or pieces of broken UTF-8 as well.
static Model randomBytes(void) {
  static char const *const pieces[] = {"a",    "b\n",      "あ",   "é",    "😀",       "zzzzzzzzzzzzzzzz",
                                       "\x80", "\xE3\x81", "\xF5", "\xC0", "\xF0\x90", "\x81\x81"};
  int const kind = rand() % 4;
  size_t const want = rand() % 2 ? below(6000) : below(100);
  Model m = {malloc(want + 32), 0};
  while (m.n < want) {
    char const *p = kind == 0 ? "xyzw" : kind == 1 ? "あ" : pieces[kind == 2 ? rand() % 6 : rand() % 12];
    memcpy(m.b + m.n, p, strlen(p));
    m.n += strlen(p);
  }
  return m;
}

// ---- random operations ----

#define SLOTS 12
static IDRIS2RC2_Value *value[SLOTS];
static Model model[SLOTS];

static void put(int i, IDRIS2RC2_Value *v, Model m) {
  idris2rc2_drop(value[i]);
  free(model[i].b);
  value[i] = v;
  model[i] = m;
}
// The slot's String, for an operation that is to find it unshared.
static IDRIS2RC2_Value *take(int i) {
  IDRIS2RC2_Value *v = value[i];
  value[i] = NULL;
  return v;
}

static void check(int i) {
  IDRIS2RC2_String *s = cell(value[i]);
  CHECK(s->len == model[i].n && memcmp(s->str, model[i].b, s->len) == 0, "slot %d", i);
  CHECK(s->str[s->len] == '\0', "slot %d", i);
  if (s->header.reserved & IDRIS2RC2_HDR_ASCII)
    CHECK(idris2rc2_utf8AsciiPrefix(s->str, s->len) == s->len, "slot %d", i);
}

static void lookUpSome(int i) {
  size_t const n = modelChars(model[i]);
  size_t at = below(n + 3);
  for (int k = 0; k < 20; k++) {
    at = rand() % 4 ? at + below(4) : below(n + 3);
    if (rand() % 5 == 0 && at > 5) at -= below(5);
    uint32_t const got = charAt(value[i], at), want = modelChar(model[i], at);
    CHECK(got == want, "character %zu of %zu: %x, not %x", at, n, got, want);
  }
}

static void takeTails(int i) {
  for (size_t k = rand() % 2 ? 1 : below(300); k && model[i].n; k--) {
    size_t const at = modelOffset(model[i], 1);
    Model const rest = modelOf(model[i].b + at, model[i].n - at);
    put(i, idris2rc2_strTail(take(i)), rest);
    check(i);
  }
}

static IDRIS2RC2_Value *give(IDRIS2RC2_Value *v) { return v; }

// What Data.String.Iterator does: some steps, then the rest as a String.
static void iterate(int i, int j) {
  IDRIS2RC2_Value *it = idris2rc2_mkBits32(0);
  size_t const n = modelChars(model[i]);
  size_t const steps = below(n + 1);
  for (size_t k = 0; k < steps; k++) {
    IDRIS2RC2_Constructor *r = (IDRIS2RC2_Constructor *)idris2rc2_stringIteratorNextFixed(value[i], it);
    it = r->args[1];
    idris2rc2_drop((IDRIS2RC2_Value *)r);
  }
  size_t const at = modelOffset(model[i], steps);
  CHECK(idris2rc2_to_u32(it) == at, "after %zu steps", steps);
  Model const rest = modelOf(model[i].b + at, model[i].n - at);
  IDRIS2RC2_Value *f = (IDRIS2RC2_Value *)idris2rc2_mkClosure((void *)give, 1, 0);
  put(j, idris2rc2_stringIteratorToStringFixed(NULL, value[i], it, f), rest);
  idris2rc2_drop(f);
}

static void step(void) {
  int const i = rand() % SLOTS, j = rand() % SLOTS;
  Model const m = model[i];
  switch (rand() % 14) {
  case 0: {
    Model const fresh = randomBytes();
    put(i, newString(fresh.b, fresh.n), fresh);
    break;
  }
  case 1:
  case 2:
    takeTails(i);
    break;
  case 3: {
    size_t const at = modelOffset(m, 1);
    Model const rest = modelOf(m.b + at, m.n - at);
    put(j, idris2rc2_strTail(idris2rc2_dup(value[i])), rest);
    break;
  }
  case 4:
  case 5:
  case 6:
    lookUpSome(i);
    break;
  case 7:
    CHECK(lengthOf(value[i]) == modelChars(m), "slot %d", i);
    break;
  case 8: {
    // Now and then negative, which counts as 0.
    size_t const n = modelChars(m);
    int64_t const from = (int64_t)below(n + 4) - 2, len = rand() % 3 ? (int64_t)below(n + 4) - 2 : INT64_MAX >> 2;
    size_t const first = from < 0 ? 0 : (size_t)from, count = len < 0 ? 0 : (size_t)len;
    size_t const at = modelOffset(m, first), end = count > n ? m.n : modelOffset(m, first + count);
    Model const part = modelOf(m.b + at, end - at);
    put(j, idris2rc2_strSubstr(idris2rc2_mkInt64(from), idris2rc2_mkInt64(len), idris2rc2_dup(value[i])), part);
    break;
  }
  case 9:
  case 10: {
    if (m.n + model[j].n > 20000) break;
    Model const both = joined(m.b, m.n, model[j].b, model[j].n);
    IDRIS2RC2_Value *b = idris2rc2_dup(value[j]);
    put(i, idris2rc2_strAppend(take(i), b), both);
    break;
  }
  case 11: {
    char head[4];
    uint32_t const c = rand() % 2 ? 'q' : 0x3042;
    Model const longer = joined(head, (size_t)idris2rc2_utf8EncodeInto(c, head), m.b, m.n);
    put(i, idris2rc2_strCons(idris2rc2_mkChar(c), take(i)), longer);
    break;
  }
  case 12: {
    IDRIS2RC2_Value *list = idris2rc2_fastUnpackFixed(value[i]);
    IDRIS2RC2_Value *packed = idris2rc2_fastPackFixed(list);
    idris2rc2_drop(list);
    size_t const n = modelChars(m), at = below(n);
    CHECK(lengthOf(packed) == n, "slot %d", i);
    CHECK(charAt(packed, at) == modelChar(m, at), "character %zu", at);
    idris2rc2_drop(packed);
    break;
  }
  default:
    iterate(i, j);
  }
  check(i);
  check(j);
}

static void runModel(unsigned seed, long operations) {
  srand(seed);
  if (seed % 2) idris2rc2_enableMultiThreading();
  for (int i = 0; i < SLOTS; i++) {
    Model const m = randomBytes();
    put(i, newString(m.b, m.n), m);
  }
  while (operations--) step();
  for (int i = 0; i < SLOTS; i++) put(i, NULL, (Model){NULL, 0});
}

// ---- every end of a String alive at once ----

// More slices of one String than a reference count holds.
static void runTails(void) {
  size_t const n = 200000;
  IDRIS2RC2_Value **tail = malloc(n * sizeof *tail);
  IDRIS2RC2_Value *s = generate(n, asciiAt);
  size_t copies = 0;
  for (size_t i = 0; i < n; i++) {
    tail[i] = s;
    s = idris2rc2_strTail(idris2rc2_dup(s));
    copies += !(cell(s)->header.reserved & IDRIS2RC2_HDR_SLICE);
  }
  // One for each halving and each 0x8000 slices, and the ends too short to share.
  CHECK(copies < 100, "%zu", copies);
  for (size_t i = 0; i < n; i++) CHECK(cell(tail[i])->len == n - i && charAt(tail[i], 0) == asciiAt(i), "%zu", i);
  for (size_t i = 0; i < n; i++) idris2rc2_drop(tail[i]);
  idris2rc2_drop(s);
  free(tail);
}

// ---- two readers of one String ----

// The bytes scanned are what a lookup costs. Far apart, the table keeps that to
// one stride of it a lookup, once it is built; near each other, there is no need
// of one.
static void runReaders(void) {
  size_t const n = 50000, apart[] = {0, 10, 1000, n / 2};
  for (int g = 0; g < 4; g++) {
    IDRIS2RC2_Value *s = generate(n, kanjiAt);
    for (size_t i = 0; i + apart[g] < n; i++) {
      CHECK(charAt(s, i) == kanjiAt(i), "%zu", i);
      CHECK(charAt(s, i + apart[g]) == kanjiAt(i + apart[g]), "%zu", i + apart[g]);
    }
    IDRIS2RC2_StringAux *x = idris2rc2_strAux(s);
    bool const table = atomic_load(&x->table) != NULL;
    CHECK(table == (apart[g] >= 1000), "readers %zu apart", apart[g]);
    size_t const scanned = (size_t)atomic_load(&x->work) * 64, lookups = 2 * (n - apart[g]);
    size_t const stride = 128 * 3;
    CHECK(scanned < (table ? 4 * cell(s)->len + lookups * stride : cell(s)->len), "readers %zu apart: %zu bytes", apart[g],
          scanned);
    idris2rc2_drop(s);
  }
}

// ---- threads ----

#define THREADS 4
#define SHARED 3
#define ROUNDS 40
static size_t const sharedChars = 20000;
static uint32_t (*const sharedAt[SHARED])(size_t) = {asciiAt, kanjiAt, mixedAt};
static IDRIS2RC2_Value *shared[SHARED];
static pthread_barrier_t start;

static void *readShared(void *arg) {
  uint32_t x = (uint32_t)(uintptr_t)arg;
  pthread_barrier_wait(&start);
  for (int turn = 0; turn < 100; turn++)
    for (int k = 0; k < SHARED; k++) {
      x = x * 1103515245 + 12345;
      size_t const at = (x >> 8) % sharedChars;
      CHECK(charAt(shared[k], at) == sharedAt[k](at), "character %zu", at);
      CHECK(lengthOf(shared[k]) == sharedChars, "String %d", k);
      if (turn % 50 != 49) continue;
      IDRIS2RC2_Value *s = idris2rc2_dup(shared[k]);
      for (int i = 0; i < 30; i++) s = idris2rc2_strTail(s);
      CHECK(lengthOf(s) == sharedChars - 30 && charAt(s, 9000) == sharedAt[k](9030), "String %d", k);
      idris2rc2_drop(s);
    }
  for (int k = 0; k < SHARED; k++) idris2rc2_drop(shared[k]);
  return NULL;
}

// The first lookups of a String are the ones that write to it, so every round
// has fresh ones.
static void runThreads(void) {
  idris2rc2_enableMultiThreading();
  pthread_barrier_init(&start, NULL, THREADS);
  for (int round = 0; round < ROUNDS; round++) {
    for (int k = 0; k < SHARED; k++) shared[k] = idris2rc2_dup_n(generate(sharedChars, sharedAt[k]), THREADS - 1);
    pthread_t t[THREADS];
    for (uintptr_t i = 0; i < THREADS; i++) pthread_create(&t[i], NULL, readShared, (void *)(round * THREADS + i + 1));
    for (int i = 0; i < THREADS; i++) pthread_join(t[i], NULL);
  }
  pthread_barrier_destroy(&start);
}

int main(int argc, char **argv) {
  char const *what = argc > 1 ? argv[1] : "";
  if (strcmp(what, "model") == 0 && argc == 4)
    runModel((unsigned)atoi(argv[2]), atol(argv[3]));
  else if (strcmp(what, "tails") == 0)
    runTails();
  else if (strcmp(what, "readers") == 0)
    runReaders();
  else if (strcmp(what, "threads") == 0)
    runThreads();
  else
    return 2;
  return 0;
}
