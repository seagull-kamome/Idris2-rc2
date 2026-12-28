#pragma once

#include "idris2rc2_datatypes.h"

// UTF-8 codec shared by every String primitive that needs codepoint- (not
// byte-) indexed semantics, matching Idris2's own Chez backend (Scheme
// strings are Unicode-scalar sequences by spec, unlike upstream RefC's own
// byte-wise treatment). Every function here is bounds-checked against an
// explicit byte length -- never trusts NUL-termination alone -- so a
// malformed or truncated sequence can't read past the buffer regardless of
// what its own leading byte claims.

#define IDRIS2RC2_UTF8_REPLACEMENT 0xFFFDu

// Decodes the codepoint starting at byte offset `offset` (must be a valid
// character boundary, e.g. as returned by idris2rc2_utf8ByteOffsetOfChar).
// *consumed is set to the number of bytes read, always at least 1 so a
// scanning caller makes forward progress: 1..4 for a well-formed sequence;
// for an invalid lead byte (a stray continuation byte, 0xF5..0xFF) 1; for a
// sequence cut short (by byteLen or by a byte that is not a continuation) the
// lead byte and the continuation bytes that follow it; for a complete sequence
// that is not a shortest-form Unicode scalar value (overlong, surrogate, past
// U+10FFFF) its whole length. Each of these decodes to one U+FFFD, as Chez
// Scheme's utf8->string does.
uint32_t idris2rc2_utf8DecodeAt(char const *s, size_t byteLen, size_t offset, size_t *consumed);

// Sibling of idris2rc2_utf8DecodeAt for callers that hold only a
// NUL-terminated `char *` with no cached byte length at hand (e.g. a
// Data.String.Iterator representation that deliberately keeps no copy of
// the string itself, only a byte offset into the caller-supplied original
// -- see idris2rc2_strings.c's stringIteratorNext). Re-scanning strlen()
// on every single character step to get a byteLen bound for
// idris2rc2_utf8DecodeAt would turn an O(n) walk into O(n^2); this variant
// avoids that by trusting the string's own NUL terminator directly: a
// '\0' encountered as a would-be lead byte or as an expected continuation
// byte is treated as end-of-data (decoding to U+FFFD, *consumed counted as
// in idris2rc2_utf8DecodeAt's own truncation case) rather than needing a
// precomputed bound. Caller must still ensure offset itself
// doesn't point past the terminating NUL.
uint32_t idris2rc2_utf8DecodeAtNul(char const *s, size_t offset, size_t *consumed);

// Number of codepoints in s[0..byteLen) (each malformed sequence, as far as
// idris2rc2_utf8DecodeAt consumes it, counts as one U+FFFD "character").
size_t idris2rc2_utf8Length(char const *s, size_t byteLen);

// Byte offset of the charIdx-th codepoint in s[0..byteLen). Returns byteLen
// itself once charIdx reaches or passes the string's own character count,
// so every caller can treat that as "points at an empty remainder" without
// a separate bounds check of its own.
size_t idris2rc2_utf8ByteOffsetOfChar(char const *s, size_t byteLen, size_t charIdx);

// From the character boundary `offset`, the boundary `*chars` characters on, or
// byteLen if the string ends first; `*chars` is left with how many were
// missing. Sixteen bytes at a time, and the same answer as repeated
// idris2rc2_utf8DecodeAt on malformed bytes too: rc2/doc/string-positions.md.
size_t idris2rc2_utf8Skip(char const *s, size_t byteLen, size_t offset, size_t *chars);
// The boundary `chars` characters before the boundary `offset` (there must be
// that many).
size_t idris2rc2_utf8Back(char const *s, size_t offset, size_t chars);
// Bytes before the first one that is not ASCII, or byteLen.
size_t idris2rc2_utf8AsciiPrefix(char const *s, size_t byteLen);

// Bytes a valid codepoint (already range-checked, e.g. by
// idris2rc2_charFromCodepoint) needs: 1..4.
int idris2rc2_utf8EncodeLen(uint32_t cp);
// Writes cp's UTF-8 encoding into out (must have room for at least
// idris2rc2_utf8EncodeLen(cp) bytes; no NUL is added). Returns the byte
// count written, same as idris2rc2_utf8EncodeLen(cp).
int idris2rc2_utf8EncodeInto(uint32_t cp, char *out);
