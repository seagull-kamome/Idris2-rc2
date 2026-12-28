#include "idris2rc2_strings.h"
#include "idris2rc2_memory.h"
#include "idris2rc2_rt.h"
#include "idris2rc2_util.h"
#include "idris2rc2_utf8.h"

// Character positions: rc2/doc/string-positions.md.

#define IDRIS2RC2_STR_KIND (IDRIS2RC2_HDR_ASCII | IDRIS2RC2_HDR_NONASCII)
#define IDRIS2RC2_STR_STRIDE 128    // characters between two entries of the table
#define IDRIS2RC2_STR_NEAR 32       // characters it is quicker to walk than to look up
#define IDRIS2RC2_STR_SLICE_MIN 64  // bytes it is quicker to copy than to share
#define IDRIS2RC2_STR_MAX_SLICES 0x8000

static inline uint8_t flagsOf(IDRIS2RC2_String *s) {
  return __atomic_load_n(&s->header.reserved, __ATOMIC_RELAXED);
}

// A literal is in read-only memory, so nothing is recorded in an immortal String.
static void recordKind(IDRIS2RC2_String *s, uint8_t kind) {
  if (atomic_load_explicit(&s->header.refCount, memory_order_relaxed) == IDRIS2RC2_REFCOUNT_MAX)
    return;
  if (idris2rc2_threaded)
    __atomic_fetch_or(&s->header.reserved, kind, __ATOMIC_RELAXED);
  else
    s->header.reserved |= kind;
}

// The kind of two Strings together, as far as theirs tell.
static inline uint8_t bothKinds(uint8_t a, uint8_t b) {
  return (uint8_t)((a & b & IDRIS2RC2_HDR_ASCII) | ((a | b) & IDRIS2RC2_HDR_NONASCII));
}

// Marks a String its caller has just built, which may be the shared empty one.
static inline IDRIS2RC2_Value *withKind(IDRIS2RC2_String *r, uint8_t kind) {
  if (r->len) r->header.reserved |= kind;
  return (IDRIS2RC2_Value *)r;
}

size_t idris2rc2_strChars(IDRIS2RC2_Value *str) {
  IDRIS2RC2_String *s = (IDRIS2RC2_String *)str;
  uint8_t const flags = flagsOf(s);
  size_t skip = 0;
  if (s->len < 16 && !(flags & IDRIS2RC2_HDR_ASCII)) {
    // Too short for a mark to pay for its write.
    while (skip < s->len && !((unsigned char)s->str[skip] & 0x80)) skip++;
    return skip == s->len ? skip : skip + idris2rc2_utf8Length(s->str + skip, s->len - skip);
  }
  if (flags & IDRIS2RC2_HDR_ASCII) return s->len;
  if (!(flags & IDRIS2RC2_HDR_NONASCII)) {
    skip = idris2rc2_utf8AsciiPrefix(s->str, s->len);
    recordKind(s, skip == s->len ? IDRIS2RC2_HDR_ASCII : IDRIS2RC2_HDR_NONASCII);
    if (skip == s->len) return skip;
  }
  if (!(flags & IDRIS2RC2_HDR_AUX))
    return skip + idris2rc2_utf8Length(s->str + skip, s->len - skip);
  _Atomic uint32_t *chars = &idris2rc2_strAux(s)->chars;
  size_t n = atomic_load_explicit(chars, memory_order_relaxed);
  if (!n) {
    n = skip + idris2rc2_utf8Length(s->str + skip, s->len - skip);
    atomic_store_explicit(chars, (uint32_t)n, memory_order_relaxed);
  }
  return n;
}

// The table of `s`, or NULL while there is none. It is worth its cost once the scans it would have saved add up to
// two passes over the String.
static uint32_t *tableOf(IDRIS2RC2_String *s, IDRIS2RC2_StringAux *x) {
  uint32_t *t = atomic_load_explicit(&x->table, memory_order_acquire);
  if (t || atomic_load_explicit(&x->work, memory_order_relaxed) < s->len / 32) return t;
  size_t const n = idris2rc2_strChars((IDRIS2RC2_Value *)s);
  t = malloc((n / IDRIS2RC2_STR_STRIDE + 1) * sizeof *t);
  IDRIS2RC2_VERIFY(t, "malloc failed");
  size_t offset = 0;
  for (size_t i = 0; i <= n / IDRIS2RC2_STR_STRIDE; i++) {
    t[i] = (uint32_t)offset;
    size_t step = IDRIS2RC2_STR_STRIDE;
    offset = idris2rc2_utf8Skip(s->str, s->len, offset, &step);
  }
  uint32_t *other = NULL;
  if (atomic_compare_exchange_strong_explicit(&x->table, &other, t, memory_order_acq_rel, memory_order_acquire))
    return t;
  free(t);
  return other;
}

static size_t lookUp(IDRIS2RC2_String *s, size_t idx) {
  IDRIS2RC2_StringAux *x = idris2rc2_strAux(s);
  uint64_t const cur = atomic_load_explicit(&x->cursor, memory_order_relaxed);
  size_t const cc = (size_t)(cur >> 32), cb = (size_t)(uint32_t)cur;
  size_t from = 0, left = idx, offset;
  if (cc > idx && (cc - idx <= IDRIS2RC2_STR_NEAR || ((cc - idx) * 16 < idx && !tableOf(s, x)))) {
    offset = idris2rc2_utf8Back(s->str, cb, cc - idx);
  } else {
    if (cc <= idx) {
      from = cb;
      left = idx - cc;
    }
    uint32_t *t = left > IDRIS2RC2_STR_NEAR ? tableOf(s, x) : NULL;
    if (t) {
      if (idx >= idris2rc2_strChars((IDRIS2RC2_Value *)s)) return s->len;
      from = t[idx / IDRIS2RC2_STR_STRIDE];
      left = idx % IDRIS2RC2_STR_STRIDE;
    }
    offset = idris2rc2_utf8Skip(s->str, s->len, from, &left);
    if (offset - from >= 64)
      atomic_store_explicit(&x->work, (uint32_t)(atomic_load_explicit(&x->work, memory_order_relaxed) + (offset - from) / 64),
                            memory_order_relaxed);
  }
  // Bytes appended later may join a character cut short at the end, so the end is
  // not a boundary to remember.
  if (offset < s->len)
    atomic_store_explicit(&x->cursor, (uint64_t)idx << 32 | offset, memory_order_relaxed);
  return offset;
}

// Byte offset of character `idx`, or s->len past the end.
static size_t offsetOfChar(IDRIS2RC2_String *s, size_t idx) {
  if (idx >= s->len) return s->len;
  uint8_t const flags = flagsOf(s);
  if (idx <= 8 && !(flags & IDRIS2RC2_HDR_ASCII)) return idris2rc2_utf8Skip(s->str, s->len, 0, &idx);
  if (flags & IDRIS2RC2_HDR_ASCII) return idx;
  // Scanning the whole String must not cost more than finding `idx` would.
  if (!(flags & IDRIS2RC2_HDR_NONASCII) && s->len / 16 <= idx) {
    bool const ascii = idris2rc2_utf8AsciiPrefix(s->str, s->len) == s->len;
    recordKind(s, ascii ? IDRIS2RC2_HDR_ASCII : IDRIS2RC2_HDR_NONASCII);
    if (ascii) return idx;
  }
  if (flags & IDRIS2RC2_HDR_AUX) return lookUp(s, idx);
  return idris2rc2_utf8ByteOffsetOfChar(s->str, s->len, idx);
}

// Forgets the table of a unique String whose bytes are about to change.
static void dropTable(IDRIS2RC2_StringAux *x) {
  free(atomic_load_explicit(&x->table, memory_order_relaxed));
  atomic_store_explicit(&x->table, NULL, memory_order_relaxed);
  atomic_store_explicit(&x->work, 0, memory_order_relaxed);
}

// The bytes of `s` (consumed) from byte `from` on, a character boundary before
// the end: a slice of `s`, or a copy where a slice does not pay.
static IDRIS2RC2_Value *endOf(IDRIS2RC2_String *s, size_t from) {
  size_t const len = s->len - from;
  uint8_t const flags = flagsOf(s);
  bool const slice = flags & IDRIS2RC2_HDR_SLICE;
  IDRIS2RC2_String *root = slice ? (IDRIS2RC2_String *)idris2rc2_strParent(s) : s;
  uint16_t const rc = atomic_load_explicit(&root->header.refCount, memory_order_relaxed);
  // A count that saturates keeps the root alive for good, so a root with many
  // slices gets a copy as its successor.
  bool const room = rc < IDRIS2RC2_STR_MAX_SLICES || rc == IDRIS2RC2_REFCOUNT_MAX;
  if (len < IDRIS2RC2_STR_SLICE_MIN || len < root->len / 2 || !room) {
    IDRIS2RC2_Value *r = withKind(idris2rc2_mkStringLen(s->str + from, len), flags & IDRIS2RC2_STR_KIND);
    idris2rc2_dropString((IDRIS2RC2_Value *)s);
    return r;
  }
  size_t const aux = len >= IDRIS2RC2_STR_AUX_MIN && !(flags & IDRIS2RC2_HDR_ASCII) ? sizeof(IDRIS2RC2_StringAux) : 0;
  IDRIS2RC2_String *r = (IDRIS2RC2_String *)idris2rc2_alloc(sizeof(IDRIS2RC2_String) + aux + sizeof(IDRIS2RC2_Value *));
  r->header.tag = IDRIS2RC2_TAG_STRING;
  r->header.reserved = IDRIS2RC2_HDR_SLICE | (flags & IDRIS2RC2_STR_KIND) | (aux ? IDRIS2RC2_HDR_AUX : 0);
  if (aux) idris2rc2_strAuxInit(r);
  r->len = (uint32_t)len;
  r->str = s->str + from;
  if (slice) {
    idris2rc2_strParent(r) = idris2rc2_dup((IDRIS2RC2_Value *)root);
    idris2rc2_dropString((IDRIS2RC2_Value *)s);
  } else {
    idris2rc2_strParent(r) = (IDRIS2RC2_Value *)s;
  }
  return (IDRIS2RC2_Value *)r;
}

// `s` (consumed) without its first `chars` characters, which are `bytes` bytes.
static IDRIS2RC2_Value *dropFront(IDRIS2RC2_String *s, size_t chars, size_t bytes) {
  if (bytes == 0) return (IDRIS2RC2_Value *)s;
  size_t const len = s->len - bytes;
  if (len == 0) {
    idris2rc2_dropString((IDRIS2RC2_Value *)s);
    return (IDRIS2RC2_Value *)&idris2rc2_emptyStringValue;
  }
  uint8_t const flags = flagsOf(s);
  bool const slice = flags & IDRIS2RC2_HDR_SLICE;
  if (!(slice || (flags & IDRIS2RC2_HDR_FLAG)) || !idris2rc2_isUnique((IDRIS2RC2_Value *)s)) return endOf(s, bytes);
  // The bytes kept alive for nothing are never more than the ones in use.
  size_t const dead = slice ? ((IDRIS2RC2_String *)idris2rc2_strParent(s))->len - len
                            : (size_t)(s->str - (char *)(s + 1)) - idris2rc2_strAuxBytes(flags) + bytes;
  if (dead >= IDRIS2RC2_STR_SLICE_MIN && dead > len) return endOf(s, bytes);
  s->str += bytes;
  s->len = (uint32_t)len;
  if (flags & IDRIS2RC2_HDR_AUX) {
    IDRIS2RC2_StringAux *x = idris2rc2_strAux(s);
    uint64_t const cur = atomic_load_explicit(&x->cursor, memory_order_relaxed);
    uint32_t const n = atomic_load_explicit(&x->chars, memory_order_relaxed);
    uint64_t const dropped = (uint64_t)chars << 32 | bytes;
    atomic_store_explicit(&x->cursor, cur >> 32 >= chars ? cur - dropped : 0, memory_order_relaxed);
    if (n) atomic_store_explicit(&x->chars, n - (uint32_t)chars, memory_order_relaxed);
    if (atomic_load_explicit(&x->table, memory_order_relaxed)) dropTable(x);
  }
  return (IDRIS2RC2_Value *)s;
}

IDRIS2RC2_Value *idris2rc2_strTail(IDRIS2RC2_Value *input) {
  IDRIS2RC2_String *s = (IDRIS2RC2_String *)input;
  size_t bytes = 0;
  if (s->len) idris2rc2_utf8DecodeAt(s->str, s->len, 0, &bytes);
  return dropFront(s, 1, bytes);
}

IDRIS2RC2_Value *idris2rc2_strReverse(IDRIS2RC2_Value *str) {
  IDRIS2RC2_String *in = (IDRIS2RC2_String *)str;
  size_t byteLen = in->len;
  size_t n = idris2rc2_utf8Length(in->str, byteLen);
  // Per-character byte offsets in original order, so the second pass can
  // copy whole characters (not bytes) into their mirrored position --
  // reversal preserves total byte length, but not a fixed per-character
  // width, so a plain two-pointer byte swap would scramble multi-byte
  // characters' own internal byte order.
  size_t *offsets = malloc((n + 1) * sizeof(size_t));
  IDRIS2RC2_VERIFY(offsets, "malloc failed");
  size_t offset = 0;
  for (size_t i = 0; i < n; i++) {
    offsets[i] = offset;
    size_t consumed;
    idris2rc2_utf8DecodeAt(in->str, byteLen, offset, &consumed);
    offset += consumed;
  }
  offsets[n] = byteLen;
  IDRIS2RC2_String *r = idris2rc2_mkEmptyString(byteLen + 1);
  size_t outPos = 0;
  for (size_t i = n; i > 0; i--) {
    size_t start = offsets[i - 1], width = offsets[i] - offsets[i - 1];
    memcpy(r->str + outPos, in->str + start, width);
    outPos += width;
  }
  free(offsets);
  IDRIS2RC2_Value *result = (IDRIS2RC2_Value *)r;
  idris2rc2_dropString(str);
  return result;
}

IDRIS2RC2_Value *idris2rc2_strIndex(IDRIS2RC2_Value *str, IDRIS2RC2_Value *i) {
  IDRIS2RC2_String *s = (IDRIS2RC2_String *)str;
  size_t byteLen = s->len;
  int64_t idx = idris2rc2_extractInt(i);
  size_t offset = offsetOfChar(s, (size_t)idx);
  size_t consumed;
  IDRIS2RC2_Value *result = idris2rc2_mkChar(idris2rc2_utf8DecodeAt(s->str, byteLen, offset, &consumed));
  idris2rc2_dropString(str);
  idris2rc2_drop(i);
  return result;
}

IDRIS2RC2_Value *idris2rc2_strCons(IDRIS2RC2_Value *c, IDRIS2RC2_Value *str) {
  IDRIS2RC2_String *s = (IDRIS2RC2_String *)str;
  size_t byteLen = s->len;
  uint32_t cp = idris2rc2_to_char(c);
  int cpLen = idris2rc2_utf8EncodeLen(cp);
  IDRIS2RC2_String *r = idris2rc2_mkEmptyString((size_t)cpLen + byteLen + 1);
  idris2rc2_utf8EncodeInto(cp, r->str);
  memcpy(r->str + cpLen, s->str, byteLen);
  IDRIS2RC2_Value *result = withKind(r, bothKinds(cp < 0x80 ? IDRIS2RC2_HDR_ASCII : IDRIS2RC2_HDR_NONASCII, flagsOf(s)));
  idris2rc2_drop(c);
  idris2rc2_dropString(str);
  return result;
}

// The block size a String of `size` bytes in all is given once it has been
// appended to: a function of `size` alone, so that the block need not record
// it (rc2/doc/constructor-layout.md, "Appending in place").
static size_t idris2rc2_roomySize(size_t size) {
  size_t step = 16;
  while (step < size / 8)
    step *= 2;
  return (size + step - 1) & ~(step - 1);
}

IDRIS2RC2_Value *idris2rc2_strAppend(IDRIS2RC2_Value *a, IDRIS2RC2_Value *b) {
  size_t la = ((IDRIS2RC2_String *)a)->len;
  size_t lb = ((IDRIS2RC2_String *)b)->len;
  IDRIS2RC2_String *s = (IDRIS2RC2_String *)a;
  uint8_t const flags = flagsOf(s);
  uint8_t const kind = bothKinds(flags, flagsOf((IDRIS2RC2_String *)b));
  size_t const head = sizeof(IDRIS2RC2_String) + idris2rc2_strAuxBytes(flags);
  // Not a shorter one: copying it costs less than a realloc. Nor one whose front
  // was dropped or that is to get an aux part: they are laid out anew.
  if (la >= 64 && idris2rc2_isUnique(a) && (flags & IDRIS2RC2_HDR_FLAG) && s->str == (char *)s + head &&
      ((flags & IDRIS2RC2_HDR_AUX) || la + lb < IDRIS2RC2_STR_AUX_MIN)) {
    size_t len = idris2rc2_checkedStrLen(la + lb);
    size_t size = idris2rc2_roomySize(head + len + 1);
    if (!(s->header.reserved & IDRIS2RC2_HDR_ROOMY) || size != idris2rc2_roomySize(head + la + 1)) {
      s = (IDRIS2RC2_String *)realloc(s, size);
      IDRIS2RC2_VERIFY(s && !idris2rc2_is_unboxed((IDRIS2RC2_Value *)s), "realloc failed");
      s->str = (char *)s + head;
      s->header.reserved |= IDRIS2RC2_HDR_ROOMY;
    }
    memcpy(s->str + la, ((IDRIS2RC2_String *)b)->str, lb + 1);
    s->len = (uint32_t)len;
    s->header.reserved = (uint8_t)((s->header.reserved & ~IDRIS2RC2_STR_KIND) | kind);
    if (flags & IDRIS2RC2_HDR_AUX) {
      IDRIS2RC2_StringAux *x = idris2rc2_strAux(s);
      atomic_store_explicit(&x->chars, 0, memory_order_relaxed);
      dropTable(x);
    }
    idris2rc2_dropString(b);
    return (IDRIS2RC2_Value *)s;
  }
  IDRIS2RC2_String *r = idris2rc2_mkEmptyString(idris2rc2_checkedStrLen(la + lb) + 1);
  memcpy(r->str, ((IDRIS2RC2_String *)a)->str, la);
  memcpy(r->str + la, ((IDRIS2RC2_String *)b)->str, lb);
  IDRIS2RC2_Value *result = withKind(r, kind);
  idris2rc2_dropString(a);
  idris2rc2_dropString(b);
  return result;
}

IDRIS2RC2_Value *idris2rc2_strSubstr(IDRIS2RC2_Value *start, IDRIS2RC2_Value *len, IDRIS2RC2_Value *s) {
  IDRIS2RC2_String *in = (IDRIS2RC2_String *)s;
  size_t byteLen = in->len;
  int64_t startIdx = idris2rc2_extractInt(start);
  int64_t lenIdx = idris2rc2_extractInt(len);
  if (startIdx < 0 || lenIdx < 0) {
    IDRIS2RC2_Value *result = (IDRIS2RC2_Value *)idris2rc2_mkEmptyString(1);
    idris2rc2_drop(start);
    idris2rc2_drop(len);
    idris2rc2_dropString(s);
    return result;
  }
  size_t startByte = offsetOfChar(in, (size_t)startIdx);
  // Onward from startByte, not a second lookup of startIdx + lenIdx, which
  // could overflow.
  bool const ascii = (flagsOf(in) & IDRIS2RC2_HDR_ASCII);
  size_t offset, left = (size_t)lenIdx;
  if (left >= byteLen - startByte) offset = byteLen;
  else if (ascii) offset = startByte + left;
  else offset = idris2rc2_utf8Skip(in->str, byteLen, startByte, &left);
  if (offset == byteLen && startByte < byteLen) {
    idris2rc2_drop(start);
    idris2rc2_drop(len);
    return dropFront(in, (size_t)startIdx, startByte);
  }
  IDRIS2RC2_Value *result =
      withKind(idris2rc2_mkStringLen(in->str + startByte, offset - startByte), ascii ? IDRIS2RC2_HDR_ASCII : 0);
  idris2rc2_drop(start);
  idris2rc2_drop(len);
  idris2rc2_dropString(s);
  return result;
}

char *fastPack(IDRIS2RC2_Value *charList) {
  size_t byteLen = 0;
  IDRIS2RC2_Constructor *cur = (IDRIS2RC2_Constructor *)charList;
  while (cur != NULL) {
    byteLen += (size_t)idris2rc2_utf8EncodeLen(idris2rc2_to_char(cur->args[0]));
    cur = (IDRIS2RC2_Constructor *)cur->args[1];
  }
  char *out = malloc(byteLen + 1);
  IDRIS2RC2_VERIFY(out, "malloc failed");
  size_t pos = 0;
  cur = (IDRIS2RC2_Constructor *)charList;
  while (cur != NULL) {
    pos += (size_t)idris2rc2_utf8EncodeInto(idris2rc2_to_char(cur->args[0]), out + pos);
    cur = (IDRIS2RC2_Constructor *)cur->args[1];
  }
  out[byteLen] = '\0';
  return out;
}

IDRIS2RC2_Value *idris2rc2_fastPackFixed(IDRIS2RC2_Value *charList) {
  size_t byteLen = 0;
  IDRIS2RC2_Constructor *cur = (IDRIS2RC2_Constructor *)charList;
  while (cur != NULL) {
    byteLen += (size_t)idris2rc2_utf8EncodeLen(idris2rc2_to_char(cur->args[0]));
    cur = (IDRIS2RC2_Constructor *)cur->args[1];
  }
  // No trailing NUL written here: idris2rc2_mkEmptyString writes it (and for
  // byteLen == 0 hands back the shared immortal empty string, which must not be
  // written to; rc2/doc/fastpack-fix.md).
  IDRIS2RC2_String *r = idris2rc2_mkEmptyString(idris2rc2_checkedStrLen(byteLen) + 1);
  size_t pos = 0, n = 0;
  cur = (IDRIS2RC2_Constructor *)charList;
  while (cur != NULL) {
    n++;
    pos += (size_t)idris2rc2_utf8EncodeInto(idris2rc2_to_char(cur->args[0]), r->str + pos);
    cur = (IDRIS2RC2_Constructor *)cur->args[1];
  }
  return withKind(r, n == byteLen ? IDRIS2RC2_HDR_ASCII : IDRIS2RC2_HDR_NONASCII);
}

static IDRIS2RC2_Value *unpackBytes(char const *str, size_t byteLen) {
  if (byteLen == 0)
    return NULL;
  size_t offset = 0, consumed;
  IDRIS2RC2_Constructor *head = idris2rc2_newConstructor(2, 1);
  head->args[0] = idris2rc2_mkChar(idris2rc2_utf8DecodeAt(str, byteLen, offset, &consumed));
  offset += consumed;
  IDRIS2RC2_Constructor *cur = head;
  while (offset < byteLen) {
    IDRIS2RC2_Constructor *next = idris2rc2_newConstructor(2, 1);
    next->args[0] = idris2rc2_mkChar(idris2rc2_utf8DecodeAt(str, byteLen, offset, &consumed));
    offset += consumed;
    cur->args[1] = (IDRIS2RC2_Value *)next;
    cur = next;
  }
  cur->args[1] = NULL;
  return (IDRIS2RC2_Value *)head;
}

IDRIS2RC2_Value *fastUnpack(char *str) {
  return unpackBytes(str, strlen(str));
}

IDRIS2RC2_Value *idris2rc2_fastUnpackFixed(IDRIS2RC2_Value *str) {
  IDRIS2RC2_String *s = (IDRIS2RC2_String *)str;
  return unpackBytes(s->str, s->len);
}

char *fastConcat(IDRIS2RC2_Value *strList) {
  size_t total = 0;
  IDRIS2RC2_Constructor *cur = (IDRIS2RC2_Constructor *)strList;
  while (cur != NULL) {
    total += ((IDRIS2RC2_String *)cur->args[0])->len;
    cur = (IDRIS2RC2_Constructor *)cur->args[1];
  }
  char *out = malloc(total + 1);
  IDRIS2RC2_VERIFY(out, "malloc failed");
  size_t offset = 0;
  cur = (IDRIS2RC2_Constructor *)strList;
  while (cur != NULL) {
    IDRIS2RC2_String *s = (IDRIS2RC2_String *)cur->args[0];
    memcpy(out + offset, s->str, s->len);
    offset += s->len;
    cur = (IDRIS2RC2_Constructor *)cur->args[1];
  }
  out[total] = '\0';
  return out;
}

IDRIS2RC2_Value *idris2rc2_fastConcatFixed(IDRIS2RC2_Value *strList) {
  size_t total = 0;
  IDRIS2RC2_Constructor *cur = (IDRIS2RC2_Constructor *)strList;
  while (cur != NULL) {
    total += ((IDRIS2RC2_String *)cur->args[0])->len;
    cur = (IDRIS2RC2_Constructor *)cur->args[1];
  }
  // As in idris2rc2_fastPackFixed: the terminator comes from idris2rc2_mkEmptyString.
  IDRIS2RC2_String *r = idris2rc2_mkEmptyString(idris2rc2_checkedStrLen(total) + 1);
  size_t offset = 0;
  uint8_t kind = IDRIS2RC2_HDR_ASCII;
  cur = (IDRIS2RC2_Constructor *)strList;
  while (cur != NULL) {
    IDRIS2RC2_String *s = (IDRIS2RC2_String *)cur->args[0];
    memcpy(r->str + offset, s->str, s->len);
    offset += s->len;
    kind = bothKinds(kind, flagsOf(s));
    cur = (IDRIS2RC2_Constructor *)cur->args[1];
  }
  return withKind(r, kind);
}

// stringIteratorNew/Next/ToString implement upstream's own
// Data.String.Iterator FFI primitives (libs/contrib's `RefC:` foreign
// names). Upstream's own Idris-level API always re-supplies the original
// string alongside the iterator at every call site (`uncons : (str :
// String) -> (1 it : StringIterator str) -> UnconsResult str`), by
// design -- its own module doc explains this is precisely so backends
// "can just use an integer offset" for the iterator itself. rc2's own
// reference counting (see the `annotate` pass) already guarantees that
// re-supplied `str`/`s` argument stays alive for the whole call, since
// it's a live local reachable at the call site by construction -- so the
// iterator has nothing of its own left to own or keep alive. It is
// therefore represented as a bare tagged-integer byte offset
// (idris2rc2_mkBits32/idris2rc2_to_u32, the same unboxed-scalar scheme
// idris2rc2_mkChar itself uses), not a heap allocation: no malloc, no
// GC-pointer wrapper, no finalizer, and idris2rc2_dup/idris2rc2_drop on it
// are already no-ops (unboxed values are recognized by idris2rc2_is_unboxed
// and skipped by both).
//
// These three get the string as a bare `char *` (a String argument crosses
// the FFI as `->str`), so its length is out of reach and stepping the
// offset can't call strlen() on every single character (that would turn
// an O(n) walk into O(n^2)). Both stringIteratorNext's own EOF check
// (s[pos] == '\0') and its decode step (idris2rc2_utf8DecodeAtNul) instead
// lean on the NUL terminator directly, each in O(1)/O(1-per-char); an
// embedded NUL ends the iteration.

IDRIS2RC2_Value *stringIteratorNew(char *str) {
  // str is genuinely unused: see this section's own header comment above
  // -- the string is re-supplied fresh at every subsequent Next/ToString
  // call, so there's nothing to copy or remember here beyond pos=0.
  (void)str;
  return idris2rc2_mkBits32(0);
}

IDRIS2RC2_Value *stringIteratorToString(void *a, char *str, IDRIS2RC2_Value *it_p, IDRIS2RC2_Closure *f) {
  uint32_t pos = idris2rc2_to_u32(it_p);
  IDRIS2RC2_Value *strVal = (IDRIS2RC2_Value *)idris2rc2_mkString(str + pos);
  return idris2rc2_applyClosure(idris2rc2_dup((IDRIS2RC2_Value *)f), strVal);
}

IDRIS2RC2_Value *stringIteratorNext(char *s, IDRIS2RC2_Value *it_p) {
  uint32_t pos = idris2rc2_to_u32(it_p);
  if (s[pos] == '\0')
    return NULL;
  size_t consumed;
  uint32_t cp = idris2rc2_utf8DecodeAtNul(s, (size_t)pos, &consumed);
  IDRIS2RC2_Constructor *r = idris2rc2_newConstructor(2, 1);
  r->args[0] = idris2rc2_mkChar(cp);
  // A fresh tagged integer, not idris2rc2_dup(it_p): the iterator is
  // unboxed, so there's no shared allocation to protect -- a plain new
  // tag word is both correct and cheaper.
  r->args[1] = idris2rc2_mkBits32(pos + (uint32_t)consumed);
  return (IDRIS2RC2_Value *)r;
}

// What Data.String.Iterator's uncons and withIteratorString are sent to
// instead of the two above (Compiler/RC2/ForeignDivert.idr):
// they get the String itself and stop at its length, not at a NUL.
IDRIS2RC2_Value *idris2rc2_stringIteratorNextFixed(IDRIS2RC2_Value *str, IDRIS2RC2_Value *it_p) {
  IDRIS2RC2_String *s = (IDRIS2RC2_String *)str;
  uint32_t pos = idris2rc2_to_u32(it_p);
  if (pos >= s->len)
    return NULL;
  size_t consumed;
  uint32_t cp = idris2rc2_utf8DecodeAt(s->str, s->len, pos, &consumed);
  IDRIS2RC2_Constructor *r = idris2rc2_newConstructor(2, 1);
  r->args[0] = idris2rc2_mkChar(cp);
  r->args[1] = idris2rc2_mkBits32(pos + (uint32_t)consumed);
  return (IDRIS2RC2_Value *)r;
}

IDRIS2RC2_Value *idris2rc2_stringIteratorToStringFixed(IDRIS2RC2_Value *a, IDRIS2RC2_Value *str,
                                                      IDRIS2RC2_Value *it_p, IDRIS2RC2_Value *f) {
  (void)a;
  IDRIS2RC2_String *s = (IDRIS2RC2_String *)str;
  uint32_t pos = idris2rc2_to_u32(it_p);
  IDRIS2RC2_Value *rest = (IDRIS2RC2_Value *)&idris2rc2_emptyStringValue;
  if (pos == 0)
    rest = idris2rc2_dup(str);
  else if (pos < s->len)
    rest = endOf((IDRIS2RC2_String *)idris2rc2_dup(str), pos);
  return idris2rc2_applyClosure(idris2rc2_dup(f), rest);
}
