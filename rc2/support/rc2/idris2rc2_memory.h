#pragma once

#include "idris2rc2_datatypes.h"
#include "idris2rc2_pool.h"
#include "idris2rc2_util.h"

IDRIS2RC2_Value *idris2rc2_alloc(size_t size);
#define IDRIS2RC2_NEW(t) ((t *)idris2rc2_alloc(sizeof(t)))

// The allocation entry of the cell types (the tags idris2rc2_cellBytes below
// lists, for the check mode); every other type uses idris2rc2_alloc. The two are split so that a cell allocator can take over the
// cells alone: rc2/doc/small-object-allocator.md. A cell is released with
// idris2rc2_cellFree (NULL allowed), never with a bare free().
IDRIS2RC2_Value *idris2rc2_cellAlloc(size_t size);
#define IDRIS2RC2_NEW_CELL(t) ((t *)idris2rc2_cellAlloc(sizeof(t)))
void idris2rc2_cellFree(void *cell);

// The sizes of the two cells that vary: the allocation decides pool or malloc
// from these (idris2rc2_poolClass of the size).
#define IDRIS2RC2_CON_BYTES(arity, tag) \
  (sizeof(IDRIS2RC2_Constructor) + sizeof(IDRIS2RC2_Value *) * ((arity) + ((tag) < 0 ? 1 : 0)))
#define IDRIS2RC2_CLOSURE_BYTES(arity) (sizeof(IDRIS2RC2_Closure) + sizeof(IDRIS2RC2_Value *) * (arity))
_Static_assert(sizeof(IDRIS2RC2_IORef) <= IDRIS2RC2_POOL_MAX_CELL && sizeof(IDRIS2RC2_Int64) <= IDRIS2RC2_POOL_MAX_CELL &&
                   sizeof(IDRIS2RC2_Bits64) <= IDRIS2RC2_POOL_MAX_CELL && sizeof(IDRIS2RC2_Double) <= IDRIS2RC2_POOL_MAX_CELL &&
                   sizeof(IDRIS2RC2_GCPointer) <= IDRIS2RC2_POOL_MAX_CELL,
               "the fixed-size cells fit in the pool");

// Whether a cell was taken from the pool, as its allocation recorded it.
static inline bool idris2rc2_cellPooled(IDRIS2RC2_Value *v) {
  return v->header.reserved & IDRIS2RC2_HDR_POOLED;
}

#ifdef IDRIS2RC2_POOL_CHECK
static inline size_t idris2rc2_cellBytes(IDRIS2RC2_Value *v) {
  switch (v->header.tag) {
  case IDRIS2RC2_TAG_CONSTRUCTOR: {
    IDRIS2RC2_Constructor *c = (IDRIS2RC2_Constructor *)v;
    return IDRIS2RC2_CON_BYTES(c->arity, c->tag);
  }
  case IDRIS2RC2_TAG_CLOSURE:
    return IDRIS2RC2_CLOSURE_BYTES(((IDRIS2RC2_Closure *)v)->arity);
  case IDRIS2RC2_TAG_IOREF:
  case IDRIS2RC2_TAG_LAZY:
    return sizeof(IDRIS2RC2_IORef);
  case IDRIS2RC2_TAG_INT64:
    return sizeof(IDRIS2RC2_Int64);
  case IDRIS2RC2_TAG_BITS64:
    return sizeof(IDRIS2RC2_Bits64);
  case IDRIS2RC2_TAG_DOUBLE:
    return sizeof(IDRIS2RC2_Double);
  case IDRIS2RC2_TAG_GCPOINTER:
    return sizeof(IDRIS2RC2_GCPointer);
  default:
    IDRIS2RC2_VERIFY(false, "cellFree: tag %d is not a cell", (int)v->header.tag);
    return 0;
  }
}
#endif

// idris2rc2_cellFree without the NULL test, and with what is not a pool cell
// sent to free(). For the runtime's own code: the generated C calls
// idris2rc2_cellFree, which is not inlined into every site.
static inline void idris2rc2_cellFreeInline(void *cell) {
  if (!idris2rc2_cellPooled((IDRIS2RC2_Value *)cell)) {
    free(cell);
    return;
  }
#ifdef IDRIS2RC2_POOL_CHECK
  IDRIS2RC2_VERIFY(idris2rc2_poolPageClass(cell) == idris2rc2_poolClass(idris2rc2_cellBytes((IDRIS2RC2_Value *)cell)),
                   "cellFree: the page is of class %d", idris2rc2_poolPageClass(cell));
  idris2rc2_poolFree(cell);
#else
  idris2rc2_poolFreeInline(cell);
#endif
}

// EXPERIMENTAL: idris2rc2_dup/idris2rc2_dup_n/idris2rc2_drop's own hot
// path (the refcount check/adjust itself, atomic or plain depending on
// whether the program has gone multi-threaded: rc2/doc/hybrid-refcount.md)
// is defined here as
// `static inline`, not as an ordinary out-of-line function in memory.c,
// so that a program's own generated .c file -- which #includes this
// header -- sees the plain atomic instructions directly rather than an
// opaque call across a translation-unit boundary into the prebuilt
// libidris2rc2.a. An opaque call is a real, avoidable cost on top of the
// atomic RMW itself: call/ret overhead, argument/return register
// shuffling per the calling convention, and -- the bigger effect for a
// run of several back-to-back dup/drop calls on *different* variables
// (e.g. reading several fields out of one destructured constructor) --
// the compiler can never reorder or overlap the latency of separate
// opaque calls the way it can with plain inlined instructions, even
// though no single hardware instruction can atomically touch more than
// one memory location at once (there is no cross-address equivalent of
// idris2rc2_dup_n's own single-address batching). idris2rc2_teardown
// (the actual per-tag cleanup, reached only once a value's last
// reference is actually dropped) stays a real out-of-line call in
// memory.c -- it is the cold path, not worth inlining or duplicating
// into every translation unit.
void idris2rc2_teardown(IDRIS2RC2_Value *v);

// Switches every refcount update to atomic operations for good; called
// before any thread other than the first can touch an Idris value
// (rc2/doc/hybrid-refcount.md).
void idris2rc2_enableMultiThreading(void);
int idris2rc2_isMultiThreaded(void);

// The single-threaded halves of idris2rc2_dup and idris2rc2_rc_release, for
// a caller that has tested !idris2rc2_threaded itself (the IORef accessors,
// ioprims.h): no atomics, no second test.
static inline void idris2rc2_rc_acquirePlain(IDRIS2RC2_Header *h) {
  if (h->rc != IDRIS2RC2_REFCOUNT_MAX) h->rc++;
}

static inline bool idris2rc2_rc_releasePlain(IDRIS2RC2_Header *h) {
  uint16_t c = h->rc;
  if (c == IDRIS2RC2_REFCOUNT_MAX) return false;
  h->rc = (uint16_t)(c - 1);
  return c == 1;
}

// Drops one reference; true if it was the last, so the caller tears the
// object down. Once threaded, the acquire before that is a load, not
// atomic_thread_fence: ThreadSanitizer does not model fences and reports
// every such teardown as a race. The subtract is a compare-and-swap for the
// same reason as in idris2rc2_rc_acquireShared.
static inline bool idris2rc2_rc_release(IDRIS2RC2_Header *h) {
  if (__builtin_expect(idris2rc2_threaded, 0)) {
    uint16_t cur = atomic_load_explicit(&h->refCount, memory_order_relaxed);
    do {
      if (cur == IDRIS2RC2_REFCOUNT_MAX) return false;
    } while (!atomic_compare_exchange_weak_explicit(
	&h->refCount, &cur, (uint16_t)(cur - 1), memory_order_release,
	memory_order_relaxed));
    if (cur != 1) return false;
    (void)atomic_load_explicit(&h->refCount, memory_order_acquire);
    return true;
  }
  return idris2rc2_rc_releasePlain(h);
}

// Adds `n` references (n >= 1) once threaded. A compare-and-swap, not a
// fetch_add after the REFCOUNT_MAX check: other threads may move the count
// between the two, and the add would then wrap it or unfreeze an immortal
// (rc2/doc/concurrency.md, "The count at REFCOUNT_MAX").
static inline void idris2rc2_rc_acquireShared(IDRIS2RC2_Header *h, int n) {
  uint16_t cur = atomic_load_explicit(&h->refCount, memory_order_relaxed);
  while (cur != IDRIS2RC2_REFCOUNT_MAX) {
    uint16_t next = cur > IDRIS2RC2_REFCOUNT_MAX - n ? IDRIS2RC2_REFCOUNT_MAX
						     : (uint16_t)(cur + n);
    if (atomic_compare_exchange_weak_explicit(&h->refCount, &cur, next,
					      memory_order_relaxed,
					      memory_order_relaxed))
      break;
  }
}

// Increments the refcount of `v` (a no-op for unboxed/NULL/immortal values)
// and returns it, so it can be used inline: `x = idris2rc2_dup(y);`
static inline IDRIS2RC2_Value *idris2rc2_dup(IDRIS2RC2_Value *v) {
  if (v && !idris2rc2_is_unboxed(v)) {
    if (__builtin_expect(idris2rc2_threaded, 0))
      idris2rc2_rc_acquireShared(&v->header, 1);
    else
      idris2rc2_rc_acquirePlain(&v->header);
  }

  return v;
}

// idris2rc2_dup and idris2rc2_drop while the program has one thread
// (idris2rc2_rc_acquirePlain).
static inline IDRIS2RC2_Value *idris2rc2_dupPlain(IDRIS2RC2_Value *v) {
  if (v && !idris2rc2_is_unboxed(v)) idris2rc2_rc_acquirePlain(&v->header);
  return v;
}

static inline void idris2rc2_dropPlain(IDRIS2RC2_Value *v) {
  if (v && !idris2rc2_is_unboxed(v) && idris2rc2_rc_releasePlain(&v->header))
    idris2rc2_teardown(v);
}

// Batched form of idris2rc2_dup: increments v's refcount by `n` (n >= 1)
// in a single atomic update, equivalent in effect to n separate
// idris2rc2_dup(v) calls but without their repeated per-call branch and
// atomic-op overhead. Same no-op conditions as idris2rc2_dup (unboxed/
// NULL/immortal). See Compiler.RC2.RCExp's RDup and its own `extra`
// field for the IR-level source of a batched increment.
static inline IDRIS2RC2_Value *idris2rc2_dup_n(IDRIS2RC2_Value *v, int n) {
  if (v && !idris2rc2_is_unboxed(v)) {
    if (idris2rc2_threaded) {
      idris2rc2_rc_acquireShared(&v->header, n);
    } else {
      uint16_t cur = v->header.rc;
      if (cur != IDRIS2RC2_REFCOUNT_MAX)
	v->header.rc = cur > IDRIS2RC2_REFCOUNT_MAX - n ? IDRIS2RC2_REFCOUNT_MAX
							: (uint16_t)(cur + n);
    }
  }
  return v;
}

// Decrements the refcount of `v`, freeing it (recursively) once it reaches
// zero. A no-op for unboxed/NULL/immortal values.
static inline void idris2rc2_drop(IDRIS2RC2_Value *v) {
  if (v && !idris2rc2_is_unboxed(v) && idris2rc2_rc_release(&v->header))
    idris2rc2_teardown(v);
}
// Releases what a dead String holds outside its own block.
void idris2rc2_releaseStringParts(IDRIS2RC2_Value *v);
// idris2rc2_drop of a String, which is never NULL or an immediate: the last
// reference frees it here, without idris2rc2_teardown's dispatch on the tag
// (rc2/doc/constructor-layout.md, "Strings").
static inline void idris2rc2_dropString(IDRIS2RC2_Value *v) {
  if (idris2rc2_rc_release(&v->header)) {
    if ((v->header.reserved & (IDRIS2RC2_HDR_FLAG | IDRIS2RC2_HDR_AUX)) != IDRIS2RC2_HDR_FLAG)
      idris2rc2_releaseStringParts(v);
    free(v);
  }
}
// Unconditionally deallocates `v` right now, with no refcount check at
// all -- the RFree IR primitive's lowering. Only ever safe to call on a
// value statically proven to be a brand-new, unshared allocation (see
// RCExp.idr/RC.idr's module notes on RFree). A no-op for unboxed/NULL.
void idris2rc2_free(IDRIS2RC2_Value *v);

// idris2rc2_drop / idris2rc2_dup of each argument, out of line
// (rc2/doc/batched-drops.md). Under clang they are preserve_most, which a
// caller has to know: their names say which, so a program and a runtime
// built by different compilers fail to link instead of corrupting registers.
#if defined(__clang__) && (defined(__x86_64__) || defined(__aarch64__))
#  if __has_attribute(zero_call_used_regs)
#    define IDRIS2RC2_RC_CC __attribute__((preserve_most, zero_call_used_regs("skip")))
#  else
#    define IDRIS2RC2_RC_CC __attribute__((preserve_most))
#  endif
#  define idris2rc2_drop3 idris2rc2_drop3_pm
#  define idris2rc2_drop4 idris2rc2_drop4_pm
#  define idris2rc2_drop5 idris2rc2_drop5_pm
#  define idris2rc2_drop6 idris2rc2_drop6_pm
#  define idris2rc2_dup3 idris2rc2_dup3_pm
#  define idris2rc2_dup4 idris2rc2_dup4_pm
#  define idris2rc2_dup5 idris2rc2_dup5_pm
#  define idris2rc2_dup6 idris2rc2_dup6_pm
#else
#  define IDRIS2RC2_RC_CC
#endif
IDRIS2RC2_RC_CC void idris2rc2_drop3(IDRIS2RC2_Value *a, IDRIS2RC2_Value *b, IDRIS2RC2_Value *c);
IDRIS2RC2_RC_CC void idris2rc2_drop4(IDRIS2RC2_Value *a, IDRIS2RC2_Value *b, IDRIS2RC2_Value *c, IDRIS2RC2_Value *d);
IDRIS2RC2_RC_CC void idris2rc2_drop5(IDRIS2RC2_Value *a, IDRIS2RC2_Value *b, IDRIS2RC2_Value *c, IDRIS2RC2_Value *d, IDRIS2RC2_Value *e);
IDRIS2RC2_RC_CC void idris2rc2_drop6(IDRIS2RC2_Value *a, IDRIS2RC2_Value *b, IDRIS2RC2_Value *c, IDRIS2RC2_Value *d, IDRIS2RC2_Value *e, IDRIS2RC2_Value *f);
IDRIS2RC2_RC_CC void idris2rc2_dup3(IDRIS2RC2_Value *a, IDRIS2RC2_Value *b, IDRIS2RC2_Value *c);
IDRIS2RC2_RC_CC void idris2rc2_dup4(IDRIS2RC2_Value *a, IDRIS2RC2_Value *b, IDRIS2RC2_Value *c, IDRIS2RC2_Value *d);
IDRIS2RC2_RC_CC void idris2rc2_dup5(IDRIS2RC2_Value *a, IDRIS2RC2_Value *b, IDRIS2RC2_Value *c, IDRIS2RC2_Value *d, IDRIS2RC2_Value *e);
IDRIS2RC2_RC_CC void idris2rc2_dup6(IDRIS2RC2_Value *a, IDRIS2RC2_Value *b, IDRIS2RC2_Value *c, IDRIS2RC2_Value *d, IDRIS2RC2_Value *e, IDRIS2RC2_Value *f);

// A cell whose size is known where it is made: the pool class is a constant
// there, and the allocation is the pop of a free list, inline in the generated C
// (rc2/doc/small-object-allocator.md, stage 2). An empty free list, and the
// pool off, go to idris2rc2_cellAlloc, which writes the header of what it
// hands out itself: a malloc'd cell must not be marked pooled.
static inline IDRIS2RC2_Value *idris2rc2_cellAllocInline(size_t size) {
  int k = idris2rc2_poolClass(size);
  if (__builtin_expect(k < 0, 0)) return idris2rc2_cellAlloc(size);
  IDRIS2RC2_Value *v = (IDRIS2RC2_Value *)idris2rc2_poolTryAlloc(k);
  if (__builtin_expect(v == NULL, 0)) return idris2rc2_cellAlloc(size);
  v->header.rc = 1;
  v->header.tag = IDRIS2RC2_TAG_NONE;
  v->header.reserved = IDRIS2RC2_HDR_POOLED;
  return v;
}

static inline IDRIS2RC2_Constructor *idris2rc2_newConstructor(int arity, int tag) {
  IDRIS2RC2_Constructor *c = (IDRIS2RC2_Constructor *)idris2rc2_cellAllocInline(IDRIS2RC2_CON_BYTES(arity, tag));
  c->header.tag = IDRIS2RC2_TAG_CONSTRUCTOR;
  c->arity = (uint16_t)arity;
  c->tag = (int16_t)tag;
  if (tag < 0)
    idris2rc2_setConName(c, NULL);
  return c;
}

// A constructor in the caller's frame, immortal like a static constant
// (rc2/doc/stack-con.md). `cell` holds IDRIS2RC2_CON_BYTES(arity, tag) bytes.
static inline IDRIS2RC2_Constructor *idris2rc2_initStackConstructor(void *cell, int arity, int tag) {
  IDRIS2RC2_Constructor *c = (IDRIS2RC2_Constructor *)cell;
  c->header.rc = IDRIS2RC2_REFCOUNT_MAX;
  c->header.tag = IDRIS2RC2_TAG_CONSTRUCTOR;
  c->header.reserved = 0;
  c->arity = (uint16_t)arity;
  c->tag = (int16_t)tag;
  return c;
}

static inline IDRIS2RC2_Closure *idris2rc2_mkClosure(IDRIS2RC2_Value *(*fn)(), uint8_t arity,
                                                     uint8_t filled) {
  // Always allocate room for the full `arity`, not just `filled` -- lets
  // idris2rc2_tailcallApplyClosure grow a unique closure in place
  // (args[filled] = arg; filled++) instead of reallocating on every
  // partial application. Overhead is at most (arity - filled) pointers,
  // and Idris2 functions rarely have many params.
#if defined(IDRIS2RC2_DEBUG) || defined(IDRIS2RC2_POOL_CHECK)
  IDRIS2RC2_VERIFY(filled <= arity, "mkClosure: filled %d > arity %d", (int)filled, (int)arity);
#endif
  IDRIS2RC2_Closure *c = (IDRIS2RC2_Closure *)idris2rc2_cellAllocInline(IDRIS2RC2_CLOSURE_BYTES(arity));
  c->header.tag = IDRIS2RC2_TAG_CLOSURE;
  c->fn = fn;
  c->arity = arity;
  c->filled = filled;
  return c; // caller fills in args[]
}

// Prelude.Maybe's Just is always tag=1, arity=1: an ordinary
// `Just x` lowers to `idris2rc2_newConstructor(1, 1)`, and ConstFold's
// Prelude.Maybe is one fixed, versioned library type shared by every
// rc2 program, not a per-program user-defined ADT whose tag assignment
// varies; would break if a future Idris2 ever reordered Nothing/Just's
// declaration. Takes ownership of `val` (stores it directly, no dup) --
// same convention as idris2rc2_newConstructor's own callers elsewhere.
// Nothing itself needs no equivalent helper: Compiler.RC2.Emit's own
// RCon/RConCase represent it as a bare NULL, never a real allocation
// (see idris2rc2_conTag's own doc comment, datatypes.h).
IDRIS2RC2_Value *idris2rc2_wrapJust(IDRIS2RC2_Value *val);

IDRIS2RC2_Value *idris2rc2_mkDouble(double d);

#define idris2rc2_mkChar(x) \
  ((IDRIS2RC2_Value *)(((uintptr_t)(uint32_t)(x) << idris2rc2_unbox_shift) + 1))
#define idris2rc2_mkBits8(x) \
  ((IDRIS2RC2_Value *)(((uintptr_t)(uint8_t)(x) << idris2rc2_unbox_shift) + 1))
#define idris2rc2_mkBits16(x) \
  ((IDRIS2RC2_Value *)(((uintptr_t)(uint16_t)(x) << idris2rc2_unbox_shift) + 1))
#define idris2rc2_mkBits32(x) \
  ((IDRIS2RC2_Value *)(((uintptr_t)(uint32_t)(x) << idris2rc2_unbox_shift) + 1))
#define idris2rc2_mkInt8(x)                             \
  ((IDRIS2RC2_Value *)(((uintptr_t)(uint8_t)(int8_t)(x) \
			<< idris2rc2_unbox_shift) +     \
		       1))
#define idris2rc2_mkInt16(x)                              \
  ((IDRIS2RC2_Value *)(((uintptr_t)(uint16_t)(int16_t)(x) \
			<< idris2rc2_unbox_shift) +       \
		       1))
#define idris2rc2_mkInt32(x)                              \
  ((IDRIS2RC2_Value *)(((uintptr_t)(uint32_t)(int32_t)(x) \
			<< idris2rc2_unbox_shift) +       \
		       1))
#define idris2rc2_mkBool(x) (idris2rc2_mkInt8(x))

IDRIS2RC2_Value *idris2rc2_mkBits64(uint64_t i);
// An Int64 is an immediate when it fits (rc2/doc/immediate-ints.md), nearly
// always: that test is inline, only the box is a call.
IDRIS2RC2_Value *idris2rc2_mkInt64Boxed(int64_t i);
static inline IDRIS2RC2_Value *idris2rc2_mkInt64(int64_t i) {
  if (__builtin_expect(i >= IDRIS2RC2_IMM_I64_MIN && i < IDRIS2RC2_IMM_I64_LIMIT, 1))
    return IDRIS2RC2_IMM_INT64(i);
  return idris2rc2_mkInt64Boxed(i);
}

// Aborts if `n` can't fit the descriptor's own uint32_t length field
// (datatypes.h) -- shared by every String constructor/concatenation that
// sums or measures a byte count, so an oversized result fails loudly
// instead of silently wrapping into a corrupt, too-short `len`. Returns
// `size_t`, not `uint32_t`: a caller adding the NUL terminator at this
// width keeps the full payload range instead of wrapping at UINT32_MAX.
static inline size_t idris2rc2_checkedStrLen(size_t n) {
  IDRIS2RC2_VERIFY(n <= UINT32_MAX, "string too large (%zu bytes)", n);
  return n;
}

// bufLen includes the NUL. Sets len = bufLen - 1: the caller must fill
// exactly that many content bytes (embedded NUL allowed) -- the trailing
// byte at str[bufLen - 1] is already the terminator, left at '\0' by this
// function's own memset.
IDRIS2RC2_String *idris2rc2_mkEmptyString(size_t bufLen);
void idris2rc2_strAuxInit(IDRIS2RC2_String *s);
// strlen-based: for a plain C string with no embedded NUL (e.g. an
// external library's char* return).
IDRIS2RC2_String *idris2rc2_mkString(char const *s);
// Copies exactly `len` bytes of `s` (which may contain embedded NUL) and
// appends a NUL terminator.
IDRIS2RC2_String *idris2rc2_mkStringLen(char const *s, size_t len);

// A raw C pointer as a boxed word: an immediate unless its top bit is set
// (doc/native-pointer.md).
static inline IDRIS2RC2_Value *idris2rc2_mkPtr(void *raw) {
  uint64_t u = (uint64_t)(uintptr_t)raw;
  return u < IDRIS2RC2_IMM_U64_LIMIT ? IDRIS2RC2_IMM_BITS64(u) : idris2rc2_mkBits64(u);
}
static inline void *idris2rc2_toPtr(IDRIS2RC2_Value *v) {
  return (void *)(uintptr_t)idris2rc2_to_u64(v);
}
IDRIS2RC2_GCPointer *idris2rc2_mkGCPointer(void *raw,
					   IDRIS2RC2_Closure *onCollect);
IDRIS2RC2_ThreadID *idris2rc2_mkThreadID(pthread_t tid);
IDRIS2RC2_Array *idris2rc2_mkArray(int length);
// Wraps a raw buffer.c allocation (see buffer.h); takes ownership -- freed
// with a bare free() when the wrapper's refcount reaches zero.
IDRIS2RC2_Buffer *idris2rc2_mkBuffer(void *buf);

extern IDRIS2RC2_String const idris2rc2_emptyStringValue;

// Integer: an immediate (the Int64 layout) when it lies in
// [IDRIS2RC2_IMM_I64_MIN, IDRIS2RC2_IMM_I64_LIMIT), a boxed mpz otherwise
// -- never a boxed mpz for a value that fits (rc2/doc/immediate-ints.md).
_Static_assert(GMP_NUMB_BITS == 64,
	       "an immediate Integer is viewed as one GMP limb");
IDRIS2RC2_Integer *idris2rc2_mkInteger(void);
IDRIS2RC2_Value *idris2rc2_mkIntegerLiteral(char const *digits);
IDRIS2RC2_Value *idris2rc2_mkIntegerFromMpz(mpz_srcptr src);
IDRIS2RC2_Value *idris2rc2_mkIntegerBoxedI64(int64_t n);
IDRIS2RC2_Value *idris2rc2_mkIntegerBoxedU64(uint64_t n);
IDRIS2RC2_Value *idris2rc2_integerNormalize(IDRIS2RC2_Integer *r);

static inline IDRIS2RC2_Value *idris2rc2_mkIntegerI64(int64_t n) {
  if (n >= IDRIS2RC2_IMM_I64_MIN && n < IDRIS2RC2_IMM_I64_LIMIT)
    return IDRIS2RC2_IMM_INT64(n);
  return idris2rc2_mkIntegerBoxedI64(n);
}
static inline IDRIS2RC2_Value *idris2rc2_mkIntegerU64(uint64_t n) {
  if (n < (uint64_t)IDRIS2RC2_IMM_I64_LIMIT) return IDRIS2RC2_IMM_INT64(n);
  return idris2rc2_mkIntegerBoxedU64(n);
}

// Stack storage letting an immediate Integer be read as a read-only mpz.
typedef struct {
  __mpz_struct z;
  mp_limb_t limb;
} IDRIS2RC2_IntegerView;

static inline mpz_srcptr idris2rc2_integerView(IDRIS2RC2_Value *x,
					       IDRIS2RC2_IntegerView *buf) {
  if (!idris2rc2_is_unboxed(x)) return ((IDRIS2RC2_Integer *)x)->v;
  int64_t n = idris2rc2_imm_signed(x);
  buf->limb = n < 0 ? -(uint64_t)n : (uint64_t)n;
  return mpz_roinit_n(&buf->z, &buf->limb, n < 0 ? -1 : 1);
}
