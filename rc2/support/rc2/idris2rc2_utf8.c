#include "idris2rc2_utf8.h"

// A byte >= 0x80 with the pattern 10xxxxxx is a continuation byte -- part
// of a preceding character, never a boundary of its own.
static inline int isContinuation(unsigned char b) { return (b & 0xC0) == 0x80; }

// Sequence length a lead byte claims, or 0 if it can't lead a sequence at
// all (a stray continuation byte, or 0xF5..0xFF, which UTF-8 never uses).
static inline int leadByteLen(unsigned char b) {
  if ((b & 0x80) == 0x00) return 1;
  if ((b & 0xE0) == 0xC0) return 2;
  if ((b & 0xF0) == 0xE0) return 3;
  if (b >= 0xF0 && b <= 0xF4) return 4;
  return 0;
}

// Whether a complete n-byte sequence decoded to `cp` is the shortest form
// of a Unicode scalar value: not overlong, not a surrogate, not past U+10FFFF.
static inline int isScalarOfLen(uint32_t cp, int n) {
  static const uint32_t smallest[5] = {0, 0, 0x80, 0x800, 0x10000};
  return cp >= smallest[n] && cp <= 0x10FFFF && (cp < 0xD800 || cp > 0xDFFF);
}

// Decodes the character that starts `u[0]`, of which `avail` (>= 1) bytes may
// be read. An invalid byte, or an incomplete sequence (a lead byte followed by
// fewer continuation bytes than it claims) gives U+FFFD for the lead byte and
// the continuation bytes that follow it; a complete sequence that is not a
// shortest-form scalar value (overlong, surrogate, past U+10FFFF) gives
// U+FFFD for the whole sequence. Same result as Chez Scheme.
static uint32_t decodeBounded(unsigned char const *u, size_t avail, size_t *consumed) {
  int n = leadByteLen(u[0]);
  if (n == 0) {
    *consumed = 1;
    return IDRIS2RC2_UTF8_REPLACEMENT;
  }
  uint32_t cp;
  switch (n) {
    case 1: cp = u[0]; break;
    case 2: cp = u[0] & 0x1F; break;
    case 3: cp = u[0] & 0x0F; break;
    default: cp = u[0] & 0x07; break;
  }
  int k = 1;
  while (k < n && (size_t)k < avail && isContinuation(u[k])) {
    cp = (cp << 6) | (uint32_t)(u[k] & 0x3F);
    k++;
  }
  *consumed = (size_t)k;
  return (k < n || !isScalarOfLen(cp, n)) ? IDRIS2RC2_UTF8_REPLACEMENT : cp;
}

uint32_t idris2rc2_utf8DecodeAt(char const *s, size_t byteLen, size_t offset, size_t *consumed) {
  if (offset >= byteLen) {
    *consumed = 1;
    return IDRIS2RC2_UTF8_REPLACEMENT;
  }
  return decodeBounded((unsigned char const *)s + offset, byteLen - offset, consumed);
}

uint32_t idris2rc2_utf8DecodeAtNul(char const *s, size_t offset, size_t *consumed) {
  unsigned char const *u = (unsigned char const *)s + offset;
  // Caller (stringIteratorNext) already did the O(1) EOF check itself
  // (s[pos] == '\0') before calling in, so u[0] is never the terminator
  // here. A multi-byte sequence's tail running into the NUL ends it: the
  // bytes available are those before the terminator, at most four.
  size_t avail = 1;
  while (avail < 4 && u[avail - 1] != '\0' && u[avail] != '\0') avail++;
  return decodeBounded(u, avail, consumed);
}

// Whether the byte at `i` is a continuation byte that the character before it
// takes in, so not a character of its own.
static inline bool isTakenIn(unsigned char const *u, size_t i) {
  if (!isContinuation(u[i])) return false;
  for (size_t d = 1; d <= 3 && d <= i; d++)
    if (!isContinuation(u[i - d])) return leadByteLen(u[i - d]) > (int)d;
  return false;
}

typedef uint8_t bytes16 __attribute__((vector_size(16)));
static inline bytes16 load16(unsigned char const *p) {
  bytes16 v;
  memcpy(&v, p, sizeof v);
  return v;
}

// isTakenIn of p[0..16), 0xFF for true. Reads from p[-3].
static inline bytes16 takenIn16(unsigned char const *p) {
  bytes16 const b1 = load16(p - 1), b2 = load16(p - 2), b3 = load16(p - 3);
  bytes16 const c0 = (bytes16)((load16(p) & 0xC0) == 0x80);
  bytes16 const c1 = (bytes16)((b1 & 0xC0) == 0x80), c2 = (bytes16)((b2 & 0xC0) == 0x80);
  bytes16 const lead2 = (bytes16)((bytes16)(b1 - 0xC0) <= 0xF4 - 0xC0);
  bytes16 const lead3 = (bytes16)((bytes16)(b2 - 0xE0) <= 0xF4 - 0xE0);
  bytes16 const lead4 = (bytes16)((bytes16)(b3 - 0xF0) <= 0xF4 - 0xF0);
  return c0 & (lead2 | (c1 & (lead3 | (c2 & lead4))));
}

// The sum of the sixteen bytes of `v`, which must be below 256.
static inline size_t sum16(bytes16 v) {
  uint64_t w[2];
  memcpy(w, &v, sizeof w);
  return (size_t)(((w[0] + w[1]) * UINT64_C(0x0101010101010101)) >> 56);
}

size_t idris2rc2_utf8Skip(char const *s, size_t byteLen, size_t offset, size_t *chars) {
  unsigned char const *u = (unsigned char const *)s;
  size_t left = *chars;
  if (left <= 8)
    for (; left && offset < byteLen && u[offset] < 0x80; left--) offset++;
  // A short hop is cheaper one character at a time; takenIn16 also needs three
  // bytes to look back at.
  bool const hop = left <= 8;
  for (; (hop || offset < 3 || byteLen - offset < 16) && left && offset < byteLen; left--) {
    size_t consumed;
    decodeBounded(u + offset, byteLen - offset, &consumed);
    offset += consumed;
  }
  if (!left || offset == byteLen) {
    *chars = left;
    return offset;
  }
  while (offset + 64 <= byteLen) {
    uint64_t w[8], high = 0;
    memcpy(w, u + offset, sizeof w);
    for (int k = 0; k < 8; k++) high |= w[k];
    if (!(high & UINT64_C(0x8080808080808080))) {
      if (left < 64) {
        *chars = 0;
        return offset + left;
      }
      left -= 64;
      offset += 64;
      continue;
    }
    // Each term is 0 or -1 per byte, and a sum of -1s is a count.
    bytes16 const taken = takenIn16(u + offset) + takenIn16(u + offset + 16) + takenIn16(u + offset + 32) +
                          takenIn16(u + offset + 48);
    size_t const n = 64 - sum16(-taken);
    if (n > left) break;
    left -= n;
    offset += 64;
  }
  while (offset + 16 <= byteLen) {
    size_t const n = 16 - sum16(-takenIn16(u + offset));
    if (n > left) break;
    left -= n;
    offset += 16;
  }
  for (; offset < byteLen; offset++)
    if (!isTakenIn(u, offset)) {
      if (!left) break;
      left--;
    }
  *chars = left;
  return offset;
}

size_t idris2rc2_utf8Back(char const *s, size_t offset, size_t chars) {
  unsigned char const *u = (unsigned char const *)s;
  while (chars--) {
    offset--;
    while (isTakenIn(u, offset))
      offset--;
  }
  return offset;
}

size_t idris2rc2_utf8AsciiPrefix(char const *s, size_t byteLen) {
  size_t i = 0;
  for (; i + 64 <= byteLen; i += 64) {
    uint64_t w[8], any = 0;
    memcpy(w, s + i, sizeof w);
    for (int k = 0; k < 8; k++) any |= w[k];
    if (any & UINT64_C(0x8080808080808080)) break;
  }
  for (; i + 8 <= byteLen; i += 8) {
    uint64_t w;
    memcpy(&w, s + i, sizeof w);
    if (w & UINT64_C(0x8080808080808080)) break;
  }
  while (i < byteLen && !((unsigned char)s[i] & 0x80)) i++;
  return i;
}

size_t idris2rc2_utf8Length(char const *s, size_t byteLen) {
  size_t left = SIZE_MAX;
  idris2rc2_utf8Skip(s, byteLen, 0, &left);
  return SIZE_MAX - left;
}

size_t idris2rc2_utf8ByteOffsetOfChar(char const *s, size_t byteLen, size_t charIdx) {
  return idris2rc2_utf8Skip(s, byteLen, 0, &charIdx);
}

int idris2rc2_utf8EncodeLen(uint32_t cp) {
  if (cp < 0x80) return 1;
  if (cp < 0x800) return 2;
  if (cp < 0x10000) return 3;
  return 4;
}

int idris2rc2_utf8EncodeInto(uint32_t cp, char *out) {
  if (cp < 0x80) {
    out[0] = (char)cp;
    return 1;
  }
  if (cp < 0x800) {
    out[0] = (char)(0xC0 | (cp >> 6));
    out[1] = (char)(0x80 | (cp & 0x3F));
    return 2;
  }
  if (cp < 0x10000) {
    out[0] = (char)(0xE0 | (cp >> 12));
    out[1] = (char)(0x80 | ((cp >> 6) & 0x3F));
    out[2] = (char)(0x80 | (cp & 0x3F));
    return 3;
  }
  out[0] = (char)(0xF0 | (cp >> 18));
  out[1] = (char)(0x80 | ((cp >> 12) & 0x3F));
  out[2] = (char)(0x80 | ((cp >> 6) & 0x3F));
  out[3] = (char)(0x80 | (cp & 0x3F));
  return 4;
}
