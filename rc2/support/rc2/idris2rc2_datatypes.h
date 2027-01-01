#pragma once

// Value representation for the rc2 backend runtime.
//
// Every heap value starts with a small header carrying an atomic
// reference count and a type tag. Small fixed-width integers/Char are
// represented unboxed, packed into the pointer itself (tagged pointers),
// exactly like a plain pointer with its low bit set so it can never be
// confused with a real (word-aligned) heap pointer.
//
// This design targets 64-bit (LP64) platforms only: an unboxed payload of
// up to 32 bits is packed into the upper bits of the pointer word, leaving
// the low 2 bits free for tagging.

#include <gmp.h>
#include <pthread.h>
#include <semaphore.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define IDRIS2RC2_TAG_NONE 0
#define IDRIS2RC2_TAG_BITS32 3
#define IDRIS2RC2_TAG_BITS64 4
#define IDRIS2RC2_TAG_INT32 7
#define IDRIS2RC2_TAG_INT64 8
#define IDRIS2RC2_TAG_INTEGER 9
#define IDRIS2RC2_TAG_DOUBLE 10
#define IDRIS2RC2_TAG_STRING 12
#define IDRIS2RC2_TAG_CLOSURE 15
#define IDRIS2RC2_TAG_CONSTRUCTOR 17
#define IDRIS2RC2_TAG_IOREF 20
#define IDRIS2RC2_TAG_ARRAY 21
#define IDRIS2RC2_TAG_GCPOINTER 23
#define IDRIS2RC2_TAG_BUFFER 24
#define IDRIS2RC2_TAG_MUTEX 25
#define IDRIS2RC2_TAG_CONDITION 26
#define IDRIS2RC2_TAG_SEMAPHORE 27
#define IDRIS2RC2_TAG_BARRIER 28
#define IDRIS2RC2_TAG_JOINHANDLE 29
#define IDRIS2RC2_TAG_CHANNEL 30
#define IDRIS2RC2_TAG_THREADID 31
#define IDRIS2RC2_TAG_LAZY 32

typedef struct {
  // Values that reach the maximum reference count are treated as immortal
  // (never freed). This also covers statically-allocated values.
#define IDRIS2RC2_REFCOUNT_MAX UINT16_MAX
  union {
    _Atomic uint16_t refCount;
    uint16_t rc;
  };
  uint8_t tag;
  uint8_t reserved; // IDRIS2RC2_HDR_* bits
} IDRIS2RC2_Header;

// `header.reserved` (rc2/doc/constructor-layout.md, "The reserved byte").
// FLAG means what its tag says: a String's bytes share its allocation, a
// lazy value is evaluated. POOLED: the cell came from the pool, so its
// release goes back there instead of to free(). ROOMY: a String's block has
// the size idris2rc2_strAppend rounds to, not the exact one.
#define IDRIS2RC2_HDR_FLAG 0x01
#define IDRIS2RC2_HDR_ROOMY 0x02
// The other bits are a String's (rc2/doc/string-positions.md). ASCII, NONASCII:
// what a scan of the bytes found (neither: not scanned). AUX: an
// IDRIS2RC2_StringAux follows the cell. SLICE: the bytes are the end of
// another String's, which the word after the cell (and AUX) keeps alive.
#define IDRIS2RC2_HDR_ASCII 0x04
#define IDRIS2RC2_HDR_NONASCII 0x08
#define IDRIS2RC2_HDR_AUX 0x10
#define IDRIS2RC2_HDR_SLICE 0x20
#define IDRIS2RC2_HDR_POOLED 0x80

#define IDRIS2RC2_STOCKVAL(t) \
  { {IDRIS2RC2_REFCOUNT_MAX}, (t), 0 }
// The header of a String literal, whose bytes the compiler has looked at.
#define IDRIS2RC2_STOCKSTR(ascii) \
  { {IDRIS2RC2_REFCOUNT_MAX}, IDRIS2RC2_TAG_STRING, (ascii) ? IDRIS2RC2_HDR_ASCII : IDRIS2RC2_HDR_NONASCII }

typedef struct {
  IDRIS2RC2_Header header;
  // Payload follows, depending on `header.tag` (see IDRIS2RC2_* structs below).
} IDRIS2RC2_Value;

// A value word with bit 0 set is an immediate; any other word is a heap
// object or NULL. Every immediate integer is shifted left by one, whatever
// its type, so a value read at another type than it was made at (an `Int`
// the front end uses as a `Bool`) keeps its number (rc2/doc/immediate-ints.md).
#define idris2rc2_is_unboxed(p) ((uintptr_t)(p)&1)
#define idris2rc2_unbox_shift 1
// A raw C pointer held natively. Never defined: an incomplete type, so the C
// compiler tells it from an IDRIS2RC2_Value * (doc/native-pointer.md).
typedef struct IDRIS2RC2_Raw IDRIS2RC2_Raw;
// The native types of the world token and of an erased value: both are always
// NULL, opaque pointers so the C compiler tells them from each other and from
// an IDRIS2RC2_Value * (rc2/doc/world-erased-marks.md).
typedef struct IDRIS2RC2_World IDRIS2RC2_World;
typedef struct IDRIS2RC2_Erased IDRIS2RC2_Erased;

#define IDRIS2RC2_IMM(bits) ((IDRIS2RC2_Value *)(((uintptr_t)(bits) << 1) | 1))
#define idris2rc2_imm_signed(p) ((int64_t)((intptr_t)(p) >> 1))
#define idris2rc2_imm_unsigned(p) ((uint64_t)((uintptr_t)(p) >> 1))

// Int/Int64 and Bits64 are immediate only within this range, boxed beyond.
#define IDRIS2RC2_IMM_I64_MIN (-((int64_t)1 << 62))
#define IDRIS2RC2_IMM_I64_LIMIT ((int64_t)1 << 62)
#define IDRIS2RC2_IMM_U64_LIMIT ((uint64_t)1 << 63)
#define IDRIS2RC2_IMM_INT64(x) IDRIS2RC2_IMM((int64_t)(x))
#define IDRIS2RC2_IMM_BITS64(x) IDRIS2RC2_IMM((uint64_t)(x))

#define idris2rc2_to_i64(p)                          \
  (idris2rc2_is_unboxed(p) ? idris2rc2_imm_signed(p) \
			   : ((IDRIS2RC2_Int64 *)(p))->v)
#define idris2rc2_to_u64(p)                            \
  (idris2rc2_is_unboxed(p) ? idris2rc2_imm_unsigned(p) \
			   : ((IDRIS2RC2_Bits64 *)(p))->v)
#define idris2rc2_to_u32(p) \
  ((uint32_t)((uintptr_t)(p) >> idris2rc2_unbox_shift))
#define idris2rc2_to_i32(p) ((int32_t)((uintptr_t)(p) >> idris2rc2_unbox_shift))
#define idris2rc2_to_u16(p) \
  ((uint16_t)((uintptr_t)(p) >> idris2rc2_unbox_shift))
#define idris2rc2_to_i16(p) ((int16_t)((uintptr_t)(p) >> idris2rc2_unbox_shift))
#define idris2rc2_to_u8(p) ((uint8_t)((uintptr_t)(p) >> idris2rc2_unbox_shift))
#define idris2rc2_to_i8(p) ((int8_t)((uintptr_t)(p) >> idris2rc2_unbox_shift))
#define idris2rc2_to_char(p) \
  ((uint32_t)((uintptr_t)(p) >> idris2rc2_unbox_shift))
#define idris2rc2_to_bool(p) (idris2rc2_to_i8(p))
#define idris2rc2_to_double(p) (((IDRIS2RC2_Double *)(p))->v)

typedef struct {
  IDRIS2RC2_Header header;
  uint32_t v;
} IDRIS2RC2_Bits32;
typedef struct {
  IDRIS2RC2_Header header;
  uint64_t v;
} IDRIS2RC2_Bits64;
typedef struct {
  IDRIS2RC2_Header header;
  int32_t v;
} IDRIS2RC2_Int32;
typedef struct {
  IDRIS2RC2_Header header;
  int64_t v;
} IDRIS2RC2_Int64;
typedef struct {
  IDRIS2RC2_Header header;
  mpz_t v;
} IDRIS2RC2_Integer;
typedef struct {
  IDRIS2RC2_Header header;
  double v;
} IDRIS2RC2_Double;
typedef struct {
  IDRIS2RC2_Header header;
  uint32_t len;	 // byte length of str's content, excluding the terminator
  char *str;	 // NUL-terminated, UTF-8 bytes; may contain embedded NUL bytes;
		 // indexing is byte-based
} IDRIS2RC2_String;
_Static_assert(sizeof(IDRIS2RC2_String) == 16,
	       "len fills the header's existing padding before the pointer");

// What a long String remembers about its character positions. Any thread that
// holds the String may write it; each field is right by itself whatever the
// others say.
typedef struct {
  _Atomic uint64_t cursor; // the last position looked up: character << 32 | byte
  _Atomic uint32_t chars;  // how many characters, or 0 if not counted yet
  _Atomic uint32_t work;   // 64-byte blocks scanned for positions so far
  uint32_t *_Atomic table; // the byte offset of every 128th character, or NULL
} IDRIS2RC2_StringAux;
_Static_assert(sizeof(IDRIS2RC2_StringAux) == 24, "");
#define IDRIS2RC2_STR_AUX_MIN 1024 // the shortest String that has one, in bytes
#define idris2rc2_strAux(s) ((IDRIS2RC2_StringAux *)((IDRIS2RC2_String *)(s) + 1))
#define idris2rc2_strAuxBytes(flags) ((flags) & IDRIS2RC2_HDR_AUX ? sizeof(IDRIS2RC2_StringAux) : 0)
#define idris2rc2_strParent(s) \
  (*(IDRIS2RC2_Value **)((char *)((IDRIS2RC2_String *)(s) + 1) + idris2rc2_strAuxBytes(((IDRIS2RC2_String *)(s))->header.reserved)))

// `tag` is -1 for a constructor identified by name instead, which keeps
// its name in one extra slot after its fields: rc2/doc/constructor-layout.md.
typedef struct {
  IDRIS2RC2_Header header;
  uint16_t arity;
  int16_t tag;
  IDRIS2RC2_Value *args[];
} IDRIS2RC2_Constructor;

#define idris2rc2_conName(p)                    \
  ((char const *)((IDRIS2RC2_Constructor *)(p)) \
       ->args[((IDRIS2RC2_Constructor *)(p))->arity])
#define idris2rc2_setConName(c, nm) \
  ((c)->args[(c)->arity] = (IDRIS2RC2_Value *)(void *)(nm))

// A zero-argument, tagged data constructor other than Nil/Nothing/Z/
// MkUnit (those four are represented as a bare NULL instead, matched by
// NULL-vs-non-NULL -- see Compiler.RC2.Emit's RCon/RConCase) has no
// fields to store, so it's represented the same way as any other small
// unboxed scalar: its own tag packed into a tagged pointer (see
// RCEmptyCon in Compiler.RC2.RCExp), never a real IDRIS2RC2_Constructor
// allocation. A scrutinee of such a type can therefore be *either* a
// tagged pointer or a real heap IDRIS2RC2_Constructor* depending on
// which alternative it happens to hold at runtime, so any tag-based
// dispatch (Compiler.RC2.Emit's RConCase) must check is_unboxed first
// rather than always dereferencing as a heap object.
#define idris2rc2_conTag(p)                               \
  (idris2rc2_is_unboxed(p) ? (int32_t)idris2rc2_to_u32(p) \
			   : ((IDRIS2RC2_Constructor *)(p))->tag)

// A constructor of at most eight fields returned by value:
// rc2/doc/struct-return.md. IDRIS2RC2_Ret<n> has room for n fields;
// IDRIS2RC2_Ret1 (16 bytes) comes back in two registers, a wider one
// through memory the caller provides.
typedef union {
  IDRIS2RC2_Value *p;
  int64_t i;
  double d;
} IDRIS2RC2_RetField;

typedef struct {
  int64_t tag;
  IDRIS2RC2_RetField f0;
} IDRIS2RC2_Ret1;
typedef struct {
  int64_t tag;
  IDRIS2RC2_RetField f0, f1;
} IDRIS2RC2_Ret2;
typedef struct {
  int64_t tag;
  IDRIS2RC2_RetField f0, f1, f2;
} IDRIS2RC2_Ret3;
typedef struct {
  int64_t tag;
  IDRIS2RC2_RetField f0, f1, f2, f3;
} IDRIS2RC2_Ret4;
typedef struct {
  int64_t tag;
  IDRIS2RC2_RetField f0, f1, f2, f3, f4;
} IDRIS2RC2_Ret5;
typedef struct {
  int64_t tag;
  IDRIS2RC2_RetField f0, f1, f2, f3, f4, f5;
} IDRIS2RC2_Ret6;
typedef struct {
  int64_t tag;
  IDRIS2RC2_RetField f0, f1, f2, f3, f4, f5, f6;
} IDRIS2RC2_Ret7;
typedef struct {
  int64_t tag;
  IDRIS2RC2_RetField f0, f1, f2, f3, f4, f5, f6, f7;
} IDRIS2RC2_Ret8;

// `arity`/`filled` sit in the header's alignment gap, before `fn`:
// rc2/doc/constructor-layout.md, "Closures".
typedef struct {
  IDRIS2RC2_Header header;
  uint8_t arity;
  uint8_t filled;
  void *fn;  // cast to the right arity's function pointer type to call
  IDRIS2RC2_Value *args[];
} IDRIS2RC2_Closure;

// A folded constant data constructor (Compiler.RC2.Opts.ConstFold's
// RCConstCon)'s own static storage -- mirrors IDRIS2RC2_Constructor's
// layout field-for-field, but with a fixed-size `args[N]` in place of
// the flexible array member, since plain C has no static-initializer
// syntax for a flexible array member. Unlike IDRIS2RC2_ConstClosure
// above (whose trailing `args[]` is always empty by construction, so a
// single shared type sharing just the leading fields suffices), a
// constant constructor's field count varies per constructor (Cons has
// 2, Just has 1, a 3-field record has 3, ...), so no single fixed-size
// type can cover every instance. Instead this pre-declares one such
// type per field count actually possible in practice: `RCConstCon`'s
// own field count can never be 0 (Compiler.RC2.Opts.ConstFold's RCon-folding
// comment: NIL/NOTHING/ZERO/UNIT -- the only would-be zero-arity
// constants -- take the separate RCNull route instead, never reaching
// RCConstCon), so the family starts at 1; it goes up to 20 to match
// IDRIS2RC2_Closure's own established 0-20 real-arity range in this
// codebase (see idris2rc2_dispatchClosure's switch in idris2rc2_rt.c, whose
// cases run 0 through 20 with no case above 20). Compiler.RC2.EmitUtil's
// boxedConstConExpr selects the matching IDRIS2RC2_ConstConstructorN by
// field count, falling back to a per-call-site anonymous-struct
// declaration for the (in practice unreachable) N > 20 case. Like
// IDRIS2RC2_ConstClosure, these are never heap-allocated, sizeof()'d,
// or handed to anything assuming the real IDRIS2RC2_Constructor layout.
#define IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(n) \
  typedef struct {                            \
    IDRIS2RC2_Header header;                  \
    uint16_t arity;                           \
    int16_t tag;                              \
    IDRIS2RC2_Value *args[n];                 \
  } IDRIS2RC2_ConstConstructor##n;
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(1)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(2)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(3)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(4)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(5)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(6)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(7)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(8)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(9)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(10)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(11)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(12)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(13)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(14)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(15)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(16)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(17)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(18)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(19)
IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR(20)
#undef IDRIS2RC2_DEFINE_CONST_CONSTRUCTOR

// A zero-filled (Compiler.RC2.Opts.ConstFold's RCConstPartial with no captures)
// closure constant's own static storage -- shares just
// IDRIS2RC2_Closure's own leading header/arity/filled/fn member
// sequence and omits the trailing flexible `args[]` array entirely
// (always empty here, by construction: `filled` is always 0 for a
// value with this type). See Compiler.RC2.EmitUtil's
// boxedConstPartialExpr for the full rationale. Never heap-allocated,
// sizeof()'d, or handed to anything assuming the real IDRIS2RC2_Closure
// layout -- an IDRIS2RC2_Value* pointing at one is only ever read as
// far as these same leading fields (which is all any code path that
// can see an immortal, REFCOUNT_MAX closure ever needs).
typedef struct {
  IDRIS2RC2_Header header;
  uint8_t arity;
  uint8_t filled;
  void *fn;
} IDRIS2RC2_ConstClosure;

// A closure over constants only (rc2/doc/static-closures.md): the real
// IDRIS2RC2_Closure layout with a fixed-size `args[n]` in place of the flexible
// array member, which has no static initializer in C. `filled` is `n`.
#define IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(n) \
  typedef struct {                             \
    IDRIS2RC2_Header header;                   \
    uint8_t arity;                             \
    uint8_t filled;                            \
    void *fn;                                  \
    IDRIS2RC2_Value *args[n];                  \
  } IDRIS2RC2_ConstClosureArgs##n;
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(1)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(2)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(3)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(4)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(5)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(6)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(7)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(8)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(9)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(10)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(11)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(12)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(13)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(14)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(15)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(16)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(17)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(18)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(19)
IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS(20)
#undef IDRIS2RC2_DEFINE_CONST_CLOSURE_ARGS

// `lock` guards `v` itself (the swap-and-drop-old sequence in
// writeIORef/readIORef, ioprims.h) -- see util.h's idris2rc2_spin_lock
// doc comment for why a bare atomic load+dup on `v` isn't enough.
//
// A lazy value (rc2/doc/lazy-memoization.md) is this struct too, tagged
// IDRIS2RC2_TAG_LAZY, and uses only `av`: a saturated closure until the
// first force stores the value, which is written once and then only read,
// so a forced cell is read without the lock. `header.reserved` has
// IDRIS2RC2_HDR_FLAG once the value is stored. `evaluator`, read and written
// under `lock`, is the number of the thread that last started to evaluate it
// (0: none), in space the alignment of `v` leaves unused. An IORef uses only
// `v`; no object mixes the two.
typedef struct {
  IDRIS2RC2_Header header;
  atomic_flag lock;
  uint32_t evaluator;
  union {
    IDRIS2RC2_Value *v;
    IDRIS2RC2_Value *_Atomic av;
  };
} IDRIS2RC2_IORef;
// `av` must overlay `v` exactly, and never hide a lock of its own.
_Static_assert(sizeof(IDRIS2RC2_Value *_Atomic) == sizeof(IDRIS2RC2_Value *),
	       "an atomic pointer has a plain pointer's size");
_Static_assert(ATOMIC_POINTER_LOCK_FREE == 2,
	       "atomic pointers are always lock-free");

typedef struct {
  IDRIS2RC2_Header header;
  IDRIS2RC2_Value *p;
  IDRIS2RC2_Closure *onCollect;
} IDRIS2RC2_GCPointer;

// Backs Prelude.IO's `fork`'s own `ThreadID` return value. `ThreadID` is
// `[external]` upstream (CFUser: identity pass-through, see
// Compiler.RC2.EmitUtil's packCFType/extractValue for CFUser), so any
// valid IDRIS2RC2_Value* would type-check -- this exists purely so the pthread_t idris2rc2_fork needs to hand back has
// somewhere to live that a normal drop actually reclaims, with no
// separate malloc/free of its own. No teardown action
// beyond freeing this struct itself: idris2rc2_fork already
// pthread_detach()s before returning, unlike IDRIS2RC2_JoinHandle
// (concurrency_util.c), which conditionally detaches based on its own
// `joined` flag because a real join is possible for it.
typedef struct {
  IDRIS2RC2_Header header;
  pthread_t tid;
} IDRIS2RC2_ThreadID;

// `lock` guards `items` the same way IDRIS2RC2_IORef's own lock guards
// `v` -- one lock for the whole array (coarse-grained, matching a
// single IORef's own granularity), not one per element.
typedef struct {
  IDRIS2RC2_Header header;
  atomic_flag lock;
  int capacity;
  IDRIS2RC2_Value **items;
} IDRIS2RC2_Array;

// Wraps a raw malloc'd buffer.c allocation (see IDRIS2RC2_RawBuffer in
// buffer.h) so it participates in refcounting like any other heap value;
// freed via idris2rc2_teardown's IDRIS2RC2_TAG_BUFFER case (memory.c).
typedef struct {
  IDRIS2RC2_Header header;
  void *buf;
} IDRIS2RC2_Buffer;

// Mutex/Condition back System.Concurrency.RC2 (libs/rc2base) -- upstream
// System.Concurrency.idr's `Mutex`/`Condition` are `[external]`, which
// rc2 marshals as CFUser (an unconstrained IDRIS2RC2_Value* passthrough,
// see Compiler.RC2.EmitUtil's packCFType/extractValue for CFUser), so any
// value shaped like this is a valid one. The pthread object is embedded
// directly (one allocation, no extra indirection) and destroyed by idris2rc2_teardown once refcount
// reaches zero, same as IDRIS2RC2_TAG_BUFFER's free(buf).
typedef struct {
  IDRIS2RC2_Header header;
  pthread_mutex_t mutex;
} IDRIS2RC2_Mutex;

typedef struct {
  IDRIS2RC2_Header header;
  pthread_cond_t cond;
} IDRIS2RC2_Condition;

typedef struct {
  IDRIS2RC2_Header header;
  sem_t sem;
} IDRIS2RC2_Semaphore;

typedef struct {
  IDRIS2RC2_Header header;
  pthread_barrier_t barrier;
} IDRIS2RC2_Barrier;

// Backs System.Concurrency.RC2's rc2-specific joinable fork (forkJoin/
// join) -- upstream System.Concurrency.idr's ThreadID/threadWait can't
// join anything from a C backend (threadWait is scheme-only), so this is
// a new type, not a %foreign_impl patch onto an existing one. `joined`
// guards idris2rc2_teardown: pthread_detach only if join was never
// called (so a dropped-but-never-joined thread isn't leaked as a
// zombie); once idris2rc2_join has pthread_join'd, `tid` is no longer a
// valid identifier and must not be touched again.
typedef struct {
  IDRIS2RC2_Header header;
  pthread_t tid;
  bool joined;
} IDRIS2RC2_JoinHandle;

// Backs System.Concurrency.RC2's Channel: an unbounded FIFO queue of
// owned IDRIS2RC2_Value* nodes, guarded by an embedded mutex/condition
// pair (put appends+signals, get blocks while empty then pops). Torn
// down by idris2rc2_teardown, which must walk any still-queued nodes,
// dropping each one's value, before destroying the mutex/cond -- a
// channel dropped with pending, never-received messages must not leak
// them.
typedef struct idris2rc2_ChannelNode {
  struct idris2rc2_ChannelNode *next;
  IDRIS2RC2_Value *value;
} idris2rc2_ChannelNode;

typedef struct {
  IDRIS2RC2_Header header;
  pthread_mutex_t mutex;
  pthread_cond_t cond;
  idris2rc2_ChannelNode *head;
  idris2rc2_ChannelNode *tail;
} IDRIS2RC2_Channel;
