#include "idris2rc2_rt.h"
#include "idris2rc2_caf_memoize.h"
#include "idris2rc2_memory.h"
#include "idris2rc2_util.h"

#include <locale.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Process lifecycle hooks -- see idris2rc2_rt.h for the contract and why the
// generated main() (Compiler.RC2.Emit's footer) is what calls them.
void idris2rc2_rtInit(void) {
  // Adopt the environment's locale (LC_ALL / LC_CTYPE / LANG). Without
  // this a C program stays in the "C" locale no matter what the
  // environment says, and libc's <regex.h> engine (Text.Regex.POSIX)
  // then treats every subject byte-wise: `.` matches one byte, not one
  // codepoint, and [[:alpha:]] / case-folding are ASCII-only. A UTF-8
  // LC_CTYPE switches regexec to its multibyte path (match offsets stay
  // byte offsets either way, so Data.String.RC2.unsafeStringByteSlice
  // is still correct).
  //
  // LC_NUMERIC is deliberately left to follow the environment too:
  // numeric.c's Double<->String casts do not use libc's
  // locale-sensitive "%f"/atof, so `cast` stays '.'-based regardless,
  // while a program that calls into libc's own printf/strfmon via FFI
  // gets whatever the environment asked for.
  setlocale(LC_ALL, "");
}

void idris2rc2_rtFinish(void) {
  // Drop every memoized Boxed CAF's own permanent reference
  // (Compiler.RC2.RCExp's RMemoize, rc2/doc/caf-memoization.md) --
  // strong references, not GC'd/weak, so this is the only place they're
  // ever released at all.
  idris2rc2_memo_boxed_dropAll();
  // Flush every stdio stream. A normal `return` from main() already
  // does this, but a future teardown path (or a hook added here later)
  // may exit less gently; belt and braces.
  fflush(NULL);
}

typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN0)();
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN1)(IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN2)(IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN3)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN4)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN5)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN6)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN7)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN8)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN9)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN10)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN11)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN12)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN13)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN14)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN15)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN16)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN17)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN18)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN19)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN20)(IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN21)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN22)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN23)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN24)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN25)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN26)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN27)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN28)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN29)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN30)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN31)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUN32)(IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *,
                                      IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *, IDRIS2RC2_Value *);
typedef IDRIS2RC2_Value *(*const IDRIS2RC2_FUNSTAR)(IDRIS2RC2_Value **);

// When adding arities above 32, extend this switch and MaxExtractFunArgs in
// Compiler/RC2/EmitUtil.idr accordingly.
//
// Extracted from idris2rc2_dispatchClosure below (which just calls this
// with c->fn/c->arity/c->args) so idris2rc2_applyClosureN can reuse the
// exact same arity-keyed switch over its own on-stack args array,
// without a second copy of these 33 cases -- see
// rc2/doc/rapp-nary-closure-apply.md's own "Runtime side" section.
static inline IDRIS2RC2_Value *idris2rc2_dispatchFn(void *fn, uint8_t arity, IDRIS2RC2_Value **xs) {
  switch (arity) {
  default:
    return (*(IDRIS2RC2_FUNSTAR)fn)(xs);
  case 0:
    return (*(IDRIS2RC2_FUN0)fn)();
  case 1:
    return (*(IDRIS2RC2_FUN1)fn)(xs[0]);
  case 2:
    return (*(IDRIS2RC2_FUN2)fn)(xs[0], xs[1]);
  case 3:
    return (*(IDRIS2RC2_FUN3)fn)(xs[0], xs[1], xs[2]);
  case 4:
    return (*(IDRIS2RC2_FUN4)fn)(xs[0], xs[1], xs[2], xs[3]);
  case 5:
    return (*(IDRIS2RC2_FUN5)fn)(xs[0], xs[1], xs[2], xs[3], xs[4]);
  case 6:
    return (*(IDRIS2RC2_FUN6)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5]);
  case 7:
    return (*(IDRIS2RC2_FUN7)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6]);
  case 8:
    return (*(IDRIS2RC2_FUN8)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7]);
  case 9:
    return (*(IDRIS2RC2_FUN9)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8]);
  case 10:
    return (*(IDRIS2RC2_FUN10)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8], xs[9]);
  case 11:
    return (*(IDRIS2RC2_FUN11)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8], xs[9], xs[10]);
  case 12:
    return (*(IDRIS2RC2_FUN12)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8], xs[9], xs[10], xs[11]);
  case 13:
    return (*(IDRIS2RC2_FUN13)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8], xs[9], xs[10], xs[11], xs[12]);
  case 14:
    return (*(IDRIS2RC2_FUN14)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8], xs[9], xs[10], xs[11], xs[12], xs[13]);
  case 15:
    return (*(IDRIS2RC2_FUN15)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8], xs[9], xs[10], xs[11], xs[12], xs[13],
                               xs[14]);
  case 16:
    return (*(IDRIS2RC2_FUN16)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8], xs[9], xs[10], xs[11], xs[12], xs[13],
                               xs[14], xs[15]);
  case 17:
    return (*(IDRIS2RC2_FUN17)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8], xs[9], xs[10], xs[11], xs[12], xs[13],
                               xs[14], xs[15], xs[16]);
  case 18:
    return (*(IDRIS2RC2_FUN18)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8], xs[9], xs[10], xs[11], xs[12], xs[13],
                               xs[14], xs[15], xs[16], xs[17]);
  case 19:
    return (*(IDRIS2RC2_FUN19)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8], xs[9], xs[10], xs[11], xs[12], xs[13],
                               xs[14], xs[15], xs[16], xs[17], xs[18]);
  case 20:
    return (*(IDRIS2RC2_FUN20)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6],
                               xs[7], xs[8], xs[9], xs[10], xs[11], xs[12], xs[13],
                               xs[14], xs[15], xs[16], xs[17], xs[18], xs[19]);
  case 21:
    return (*(IDRIS2RC2_FUN21)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20]);
  case 22:
    return (*(IDRIS2RC2_FUN22)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20], xs[21]);
  case 23:
    return (*(IDRIS2RC2_FUN23)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20], xs[21], xs[22]);
  case 24:
    return (*(IDRIS2RC2_FUN24)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20], xs[21], xs[22], xs[23]);
  case 25:
    return (*(IDRIS2RC2_FUN25)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20], xs[21], xs[22], xs[23], xs[24]);
  case 26:
    return (*(IDRIS2RC2_FUN26)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20], xs[21], xs[22], xs[23], xs[24], xs[25]);
  case 27:
    return (*(IDRIS2RC2_FUN27)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20], xs[21], xs[22], xs[23], xs[24], xs[25], xs[26]);
  case 28:
    return (*(IDRIS2RC2_FUN28)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20], xs[21], xs[22], xs[23], xs[24], xs[25], xs[26], xs[27]);
  case 29:
    return (*(IDRIS2RC2_FUN29)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20], xs[21], xs[22], xs[23], xs[24], xs[25], xs[26], xs[27], xs[28]);
  case 30:
    return (*(IDRIS2RC2_FUN30)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20], xs[21], xs[22], xs[23], xs[24], xs[25], xs[26], xs[27], xs[28],
                               xs[29]);
  case 31:
    return (*(IDRIS2RC2_FUN31)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20], xs[21], xs[22], xs[23], xs[24], xs[25], xs[26], xs[27], xs[28],
                               xs[29], xs[30]);
  case 32:
    return (*(IDRIS2RC2_FUN32)fn)(xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8], xs[9], xs[10],
                               xs[11], xs[12], xs[13], xs[14], xs[15], xs[16], xs[17], xs[18], xs[19],
                               xs[20], xs[21], xs[22], xs[23], xs[24], xs[25], xs[26], xs[27], xs[28],
                               xs[29], xs[30], xs[31]);
  }
}

static inline IDRIS2RC2_Value *idris2rc2_dispatchClosure(IDRIS2RC2_Closure *c) {
  return idris2rc2_dispatchFn(c->fn, c->arity, c->args);
}

// Fast path for idris2rc2_applyClosure only (see its own call site) --
// dispatches a non-unique closure's FINAL argument straight into `fn`
// without ever materializing the grown IDRIS2RC2_Closure that
// idris2rc2_tailcallApplyClosure's own non-unique branch would build
// just to hand it to idris2rc2_trampoline for immediate dispatch and
// teardown. `c->filled` existing args are dup'd (same as that branch
// would do) and passed positionally ahead of `arg`; case N therefore
// dups exactly N-1 of them (xs[0..N-2]) with `arg` last -- mirrors
// idris2rc2_dispatchClosure's own switch shape, so extending it above
// arity 32 needs the same extension there too.
static inline IDRIS2RC2_Value *idris2rc2_dispatchWithExtra(IDRIS2RC2_Closure *c, IDRIS2RC2_Value *arg) {
  IDRIS2RC2_Value **const xs = c->args;
  switch (c->arity) {
  case 1:
    return (*(IDRIS2RC2_FUN1)c->fn)(arg);
  case 2:
    return (*(IDRIS2RC2_FUN2)c->fn)(idris2rc2_dup(xs[0]), arg);
  case 3:
    return (*(IDRIS2RC2_FUN3)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), arg);
  case 4:
    return (*(IDRIS2RC2_FUN4)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               arg);
  case 5:
    return (*(IDRIS2RC2_FUN5)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), arg);
  case 6:
    return (*(IDRIS2RC2_FUN6)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), arg);
  case 7:
    return (*(IDRIS2RC2_FUN7)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               arg);
  case 8:
    return (*(IDRIS2RC2_FUN8)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), arg);
  case 9:
    return (*(IDRIS2RC2_FUN9)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), arg);
  case 10:
    return (*(IDRIS2RC2_FUN10)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               arg);
  case 11:
    return (*(IDRIS2RC2_FUN11)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), arg);
  case 12:
    return (*(IDRIS2RC2_FUN12)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), arg);
  case 13:
    return (*(IDRIS2RC2_FUN13)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               arg);
  case 14:
    return (*(IDRIS2RC2_FUN14)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), arg);
  case 15:
    return (*(IDRIS2RC2_FUN15)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), arg);
  case 16:
    return (*(IDRIS2RC2_FUN16)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               arg);
  case 17:
    return (*(IDRIS2RC2_FUN17)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), arg);
  case 18:
    return (*(IDRIS2RC2_FUN18)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), arg);
  case 19:
    return (*(IDRIS2RC2_FUN19)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               arg);
  case 20:
    return (*(IDRIS2RC2_FUN20)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), arg);
  case 21:
    return (*(IDRIS2RC2_FUN21)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), arg);
  case 22:
    return (*(IDRIS2RC2_FUN22)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), idris2rc2_dup(xs[20]), arg);
  case 23:
    return (*(IDRIS2RC2_FUN23)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), idris2rc2_dup(xs[20]),
                               idris2rc2_dup(xs[21]), arg);
  case 24:
    return (*(IDRIS2RC2_FUN24)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), idris2rc2_dup(xs[20]),
                               idris2rc2_dup(xs[21]), idris2rc2_dup(xs[22]), arg);
  case 25:
    return (*(IDRIS2RC2_FUN25)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), idris2rc2_dup(xs[20]),
                               idris2rc2_dup(xs[21]), idris2rc2_dup(xs[22]), idris2rc2_dup(xs[23]), arg);
  case 26:
    return (*(IDRIS2RC2_FUN26)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), idris2rc2_dup(xs[20]),
                               idris2rc2_dup(xs[21]), idris2rc2_dup(xs[22]), idris2rc2_dup(xs[23]),
                               idris2rc2_dup(xs[24]), arg);
  case 27:
    return (*(IDRIS2RC2_FUN27)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), idris2rc2_dup(xs[20]),
                               idris2rc2_dup(xs[21]), idris2rc2_dup(xs[22]), idris2rc2_dup(xs[23]),
                               idris2rc2_dup(xs[24]), idris2rc2_dup(xs[25]), arg);
  case 28:
    return (*(IDRIS2RC2_FUN28)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), idris2rc2_dup(xs[20]),
                               idris2rc2_dup(xs[21]), idris2rc2_dup(xs[22]), idris2rc2_dup(xs[23]),
                               idris2rc2_dup(xs[24]), idris2rc2_dup(xs[25]), idris2rc2_dup(xs[26]), arg);
  case 29:
    return (*(IDRIS2RC2_FUN29)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), idris2rc2_dup(xs[20]),
                               idris2rc2_dup(xs[21]), idris2rc2_dup(xs[22]), idris2rc2_dup(xs[23]),
                               idris2rc2_dup(xs[24]), idris2rc2_dup(xs[25]), idris2rc2_dup(xs[26]),
                               idris2rc2_dup(xs[27]), arg);
  case 30:
    return (*(IDRIS2RC2_FUN30)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), idris2rc2_dup(xs[20]),
                               idris2rc2_dup(xs[21]), idris2rc2_dup(xs[22]), idris2rc2_dup(xs[23]),
                               idris2rc2_dup(xs[24]), idris2rc2_dup(xs[25]), idris2rc2_dup(xs[26]),
                               idris2rc2_dup(xs[27]), idris2rc2_dup(xs[28]), arg);
  case 31:
    return (*(IDRIS2RC2_FUN31)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), idris2rc2_dup(xs[20]),
                               idris2rc2_dup(xs[21]), idris2rc2_dup(xs[22]), idris2rc2_dup(xs[23]),
                               idris2rc2_dup(xs[24]), idris2rc2_dup(xs[25]), idris2rc2_dup(xs[26]),
                               idris2rc2_dup(xs[27]), idris2rc2_dup(xs[28]), idris2rc2_dup(xs[29]), arg);
  case 32:
    return (*(IDRIS2RC2_FUN32)c->fn)(idris2rc2_dup(xs[0]), idris2rc2_dup(xs[1]), idris2rc2_dup(xs[2]),
                               idris2rc2_dup(xs[3]), idris2rc2_dup(xs[4]), idris2rc2_dup(xs[5]),
                               idris2rc2_dup(xs[6]), idris2rc2_dup(xs[7]), idris2rc2_dup(xs[8]),
                               idris2rc2_dup(xs[9]), idris2rc2_dup(xs[10]), idris2rc2_dup(xs[11]),
                               idris2rc2_dup(xs[12]), idris2rc2_dup(xs[13]), idris2rc2_dup(xs[14]),
                               idris2rc2_dup(xs[15]), idris2rc2_dup(xs[16]), idris2rc2_dup(xs[17]),
                               idris2rc2_dup(xs[18]), idris2rc2_dup(xs[19]), idris2rc2_dup(xs[20]),
                               idris2rc2_dup(xs[21]), idris2rc2_dup(xs[22]), idris2rc2_dup(xs[23]),
                               idris2rc2_dup(xs[24]), idris2rc2_dup(xs[25]), idris2rc2_dup(xs[26]),
                               idris2rc2_dup(xs[27]), idris2rc2_dup(xs[28]), idris2rc2_dup(xs[29]),
                               idris2rc2_dup(xs[30]), arg);
  default:
    // Caller (idris2rc2_applyClosure) only reaches here for
    // 1 <= c->arity <= 32; the generic FUNSTAR arity is deliberately
    // out of scope for this fast path (falls through to the ordinary
    // mkClosure-based path instead).
    IDRIS2RC2_VERIFY(false, "idris2rc2_dispatchWithExtra: impossible arity %d", (int)c->arity);
    return NULL;
  }
}

IDRIS2RC2_Value *idris2rc2_trampolineLoop(IDRIS2RC2_Value *it) {
  while (it && !idris2rc2_is_unboxed(it) && it->header.tag == IDRIS2RC2_TAG_CLOSURE) {
    IDRIS2RC2_Closure *c = (IDRIS2RC2_Closure *)it;
    if (c->filled < c->arity)
      break;
    it = idris2rc2_dispatchClosure(c);
    // Args were already consumed by dispatchClosure (ownership passed
    // into fn, never re-dup'd), so on reaching zero here this only ever
    // needs to free the closure shell itself -- never the full
    // idris2rc2_drop teardown (which would re-drop already-consumed
    // args). Unconditional atomic decrement (rather than an isUnique
    // check followed by a separate bare decrement) is what makes this
    // race-free once another thread can hold its own counted reference
    // to the same closure (see idris2rc2_isUnique's comment in idris2rc2_rt.h).
    //
    // An immortal (REFCOUNT_MAX) closure does reach this release: a closure over
    // constants only is a static (rc2/doc/static-closures.md) and the trampoline runs
    // it each time it is returned. idris2rc2_rc_release leaves it alone (false), so
    // it is never freed.
    if (idris2rc2_rc_release(&c->header)) {
      idris2rc2_cellFreeInline(c);
    }
  }
  return it;
}

IDRIS2RC2_Value *idris2rc2_tailcallApplyClosure(IDRIS2RC2_Value *_c, IDRIS2RC2_Value *arg) {
  IDRIS2RC2_Closure *c = (IDRIS2RC2_Closure *)_c;

  // Unique: idris2rc2_mkClosure already reserved room for the full
  // arity, so growing by one argument is just a field write -- no
  // allocation, no copy, no free.
  if (idris2rc2_isUnique(c)) {
#if defined(IDRIS2RC2_DEBUG) || defined(IDRIS2RC2_POOL_CHECK)
    IDRIS2RC2_VERIFY(c->filled < c->arity, "tailcallApplyClosure: filled %d >= arity %d", (int)c->filled, (int)c->arity);
#endif
    c->args[c->filled] = arg;
    ++c->filled;
    return (IDRIS2RC2_Value *)c;
  }

  IDRIS2RC2_Closure *nc = idris2rc2_mkClosure(c->fn, c->arity, c->filled + 1);
  for (int i = 0; i < c->filled; ++i)
    nc->args[i] = idris2rc2_dup(c->args[i]);
  nc->args[c->filled] = arg;
  // c's own args were dup'd into nc above, not stolen -- c still owns
  // them, so (unlike trampoline's case above) the ordinary checked drop
  // is exactly right if this reference turns out to be the last one.
  idris2rc2_drop((IDRIS2RC2_Value *)c);

  return (IDRIS2RC2_Value *)nc;
}

IDRIS2RC2_Value *idris2rc2_applyClosure(IDRIS2RC2_Value *_c, IDRIS2RC2_Value *arg) {
  IDRIS2RC2_Closure *c = (IDRIS2RC2_Closure *)_c;
  // Unlike idris2rc2_tailcallApplyClosure's own non-unique branch (which
  // must keep returning an undispatched closure for its tail-call
  // callers -- see idris2rc2_dispatchWithExtra's doc comment above),
  // this wrapper always dispatches its result immediately via
  // idris2rc2_trampoline regardless of which branch runs, so a
  // non-unique closure receiving its FINAL argument can skip straight
  // to dispatch without ever materializing the grown closure that
  // would just be trampolined and torn down again right here.
  if (c->arity - c->filled == 1 && c->arity >= 1 && c->arity <= 32) {
    if (idris2rc2_isUnique(c)) {
      // The common case (three applies in four): the closure is ours, so the
      // argument goes into its own slot and the call takes the arguments as they
      // are, without the grow-then-trampoline round of
      // idris2rc2_tailcallApplyClosure; only the shell is released after, as
      // idris2rc2_trampolineLoop does (the arguments went into the call).
      c->args[c->filled] = arg;
      IDRIS2RC2_Value *result = idris2rc2_dispatchFn(c->fn, c->arity, c->args);
      if (idris2rc2_rc_release(&c->header))
        idris2rc2_cellFreeInline(c);
      return idris2rc2_trampoline(result);
    }
    IDRIS2RC2_Value *result = idris2rc2_dispatchWithExtra(c, arg);
    idris2rc2_drop((IDRIS2RC2_Value *)c);
    return idris2rc2_trampoline(result);
  }
  return idris2rc2_trampoline(idris2rc2_tailcallApplyClosure(_c, arg));
}

// Applies `n` new arguments to `_c` in one call, for a source-level
// curried application (`v x y ...`) `Compiler.RC2.RC`'s
// `collectAppChain` merged into one `RApp` node instead of `n` chained
// single-argument ones -- see rc2/doc/rapp-nary-closure-apply.md's own
// "Runtime side" section for the full design this mirrors. Three
// cases, none of them duplicating idris2rc2_dispatchFn's own 0-32
// switch or idris2rc2_tailcallApplyClosure's own grow-in-place logic:
//   - n == remaining (this closure's own arity, <= 32): saturates in
//     one shot, dispatched via the *same* switch idris2rc2_dispatchClosure
//     uses, so no intermediate IDRIS2RC2_Closure is ever allocated for
//     this call at all. Unique/non-unique split exactly mirrors
//     idris2rc2_tailcallApplyClosure's own reasoning applied to a whole
//     closure instead of one field: unique means `c->args[0..filled-1]`
//     transfer ownership straight into the call (no dup, only the
//     closure *shell* is torn down after -- re-dup'ing them here and
//     then idris2rc2_drop-ing `c` would double-count every filled arg);
//     non-unique dups
//     each into the scratch buffer (the closure itself keeps its own
//     copy for whoever else still references it) and then drops `c`
//     normally.
//   - n < remaining: still partial afterwards -- exactly
//     idris2rc2_tailcallApplyClosure's own unique-in-place/grow-by-copy
//     split, generalized from +1 to +n new args.
//   - n > remaining, or arity > 32 (FUNSTAR territory, deliberately out
//     of the fast lane above): fully generic, already-correct
//     one-argument-at-a-time fallback through the existing
//     idris2rc2_applyClosure -- bounded by `n` iterations, correct for
//     any relationship between `n` and this closure's own remaining
//     arity (including a result of the first dispatch itself being
//     another under-applied closure that swallows more of `newArgs`).
IDRIS2RC2_Value *idris2rc2_applyClosureN(IDRIS2RC2_Value *_c, IDRIS2RC2_Value **newArgs, uint8_t n) {
  IDRIS2RC2_Closure *c = (IDRIS2RC2_Closure *)_c;
  uint8_t remaining = c->arity - c->filled;

  if (n == remaining && c->arity >= 1 && c->arity <= 32) {
    IDRIS2RC2_Value *xs[32];
    IDRIS2RC2_Value *result;
    if (idris2rc2_isUnique(c)) {
      for (uint8_t i = 0; i < c->filled; ++i)
        xs[i] = c->args[i];
      for (uint8_t i = 0; i < n; ++i)
        xs[c->filled + i] = newArgs[i];
      result = idris2rc2_dispatchFn(c->fn, c->arity, xs);
      // Args were already consumed by the dispatch above (ownership
      // passed into fn, never re-dup'd), so this only ever needs to
      // free the closure shell itself -- same reasoning, and same
      // unconditional-atomic-decrement race-freedom, as
      // idris2rc2_trampoline's own teardown after its own
      // dispatchClosure call.
      if (idris2rc2_rc_release(&c->header)) {
        idris2rc2_cellFreeInline(c);
      }
    } else {
      for (uint8_t i = 0; i < c->filled; ++i)
        xs[i] = idris2rc2_dup(c->args[i]);
      for (uint8_t i = 0; i < n; ++i)
        xs[c->filled + i] = newArgs[i];
      result = idris2rc2_dispatchFn(c->fn, c->arity, xs);
      idris2rc2_drop((IDRIS2RC2_Value *)c);
    }
    return idris2rc2_trampoline(result);
  }

  if (n < remaining) {
    if (idris2rc2_isUnique(c)) {
      for (uint8_t i = 0; i < n; ++i)
        c->args[c->filled + i] = newArgs[i];
      c->filled += n;
      return (IDRIS2RC2_Value *)c;
    }
    IDRIS2RC2_Closure *nc = idris2rc2_mkClosure(c->fn, c->arity, c->filled + n);
    for (uint8_t i = 0; i < c->filled; ++i)
      nc->args[i] = idris2rc2_dup(c->args[i]);
    for (uint8_t i = 0; i < n; ++i)
      nc->args[c->filled + i] = newArgs[i];
    idris2rc2_drop((IDRIS2RC2_Value *)c);
    return (IDRIS2RC2_Value *)nc;
  }

  IDRIS2RC2_Value *it = _c;
  for (uint8_t i = 0; i < n; ++i)
    it = idris2rc2_applyClosure(it, newArgs[i]);
  return it;
}

int64_t idris2rc2_extractInt(IDRIS2RC2_Value *v) {
  if (idris2rc2_is_unboxed(v))
    return idris2rc2_imm_signed(v);
  switch (v->header.tag) {
  case IDRIS2RC2_TAG_BITS32:
    return (int64_t)idris2rc2_to_u32(v);
  case IDRIS2RC2_TAG_BITS64:
    return (int64_t)idris2rc2_to_u64(v);
  case IDRIS2RC2_TAG_INT32:
    return (int64_t)((IDRIS2RC2_Int32 *)v)->v;
  case IDRIS2RC2_TAG_INT64:
    return idris2rc2_to_i64(v);
  case IDRIS2RC2_TAG_INTEGER:
    return (int64_t)mpz_get_si(((IDRIS2RC2_Integer *)v)->v);
  case IDRIS2RC2_TAG_DOUBLE:
    return (int64_t)idris2rc2_to_double(v);
  default:
    return -1;
  }
}

IDRIS2RC2_Value *idris2rc2_crash(IDRIS2RC2_Value *msg) {
  IDRIS2RC2_String *s = (IDRIS2RC2_String *)msg;
  fprintf(stderr, "ERROR: %s\n", s ? s->str : "(no message)");
  exit(1);
}

// What an RCrash lowers to (see idris2rc2_rt.h).
void idris2rc2_crashC(const char *msg) {
  fprintf(stderr, "ERROR: %s\n", msg);
  exit(1);
}

// Name strings for Idris2's "typecase" feature: a `Type` value pattern
// matched against a primitive type (e.g. `f : Type -> ...; f Int = ...`)
// or against the reflected function-type former `(_ -> _)` compiles down
// to an untagged constructor (ConInfo TYCON) match/build referencing a
// *name* with no backing top-level definition anywhere in the program
// (Compiler.CompileExpr.toCExpTm's `Ref fc (TyCon arity) fn` and
// `Bind fc x (Pi ...) sc` cases just synthesize a bare `CCon` on the fly).
// Since there is no definition, Compiler.RC2.RC/Emit's usual per-program
// `idris2rc2_constr_<Name>` declaration (emitted alongside a real
// `MkRCCon Nothing _ _`) never fires for these -- so, exactly as RefC's
// own runtime does (support/refc/prim.c), the whole fixed set of
// primitive-type name strings is predeclared here once, unconditionally.
char const idris2rc2_constr_Int[] = "Int";
char const idris2rc2_constr_Int8[] = "Int8";
char const idris2rc2_constr_Int16[] = "Int16";
char const idris2rc2_constr_Int32[] = "Int32";
char const idris2rc2_constr_Int64[] = "Int64";
char const idris2rc2_constr_Bits8[] = "Bits8";
char const idris2rc2_constr_Bits16[] = "Bits16";
char const idris2rc2_constr_Bits32[] = "Bits32";
char const idris2rc2_constr_Bits64[] = "Bits64";
char const idris2rc2_constr_Double[] = "Double";
char const idris2rc2_constr_Integer[] = "Integer";
char const idris2rc2_constr_Char[] = "Char";
char const idris2rc2_constr_String[] = "String";
char const idris2rc2_constr____gt[] = "->";
// `%World` joins this set for the same reason as everything else here --
// `PrimIO.unsafeCreateWorld`'s own `%MkWorld` construction references it as
// a bare typecase `TyCon` value (Compiler.CompileExpr.toCExpTm's `Ref fc
// (TyCon arity) fn` case), same shape as `Int`/`(->)`/etc above, with no
// backing top-level definition either. RefC's own support/refc/prim.c
// doesn't have this one -- not because it's handled differently there, but
// because whole-program compilation (rc2's own included) always inlines
// `unsafeCreateWorld` into its own single caller before this shape ever
// reaches Emit; only compiling PrimIO.idr in total isolation
// (Compiler.RC2.RC2's own incCompile, rc2/doc/incremental-compile.md) ever
// exposes it, an undefined-reference link error otherwise.
char const idris2rc2_constr__percentWorld[] = "%World";

// ---- Lazy values (rc2/doc/lazy-memoization.md) ----

IDRIS2RC2_Value *idris2rc2_mkLazy(IDRIS2RC2_Value *thunk) {
  IDRIS2RC2_IORef *c = IDRIS2RC2_NEW_CELL(IDRIS2RC2_IORef);
  c->header.tag = IDRIS2RC2_TAG_LAZY;
  atomic_flag_clear(&c->lock);
  atomic_init(&c->av, thunk);
  return (IDRIS2RC2_Value *)c;
}

// The cells this thread is evaluating, innermost last: a cell found here
// is forcing itself. A fixed thread-local array first; a deeper nesting
// moves to the heap, freed again once the stack is empty, so a thread
// that exits leaves nothing behind.
#define IDRIS2RC2_FORCING_INLINE 64
static _Thread_local IDRIS2RC2_IORef *tl_forcingInline[IDRIS2RC2_FORCING_INLINE];
static _Thread_local IDRIS2RC2_IORef **tl_forcing = NULL;
static _Thread_local size_t tl_forcingLen = 0;
static _Thread_local size_t tl_forcingCap = 0;

static bool forcingHere(IDRIS2RC2_IORef *c) {
  for (size_t i = tl_forcingLen; i > 0; --i)
    if (tl_forcing[i - 1] == c)
      return true;
  return false;
}

static void pushForcing(IDRIS2RC2_IORef *c) {
  if (!tl_forcing) {
    tl_forcing = tl_forcingInline;
    tl_forcingCap = IDRIS2RC2_FORCING_INLINE;
  }
  if (tl_forcingLen == tl_forcingCap) {
    size_t cap = tl_forcingCap * 2;
    IDRIS2RC2_IORef **p = malloc(cap * sizeof *p);
    IDRIS2RC2_VERIFY(p, "out of memory");
    memcpy(p, tl_forcing, tl_forcingLen * sizeof *p);
    if (tl_forcing != tl_forcingInline)
      free(tl_forcing);
    tl_forcing = p;
    tl_forcingCap = cap;
  }
  tl_forcing[tl_forcingLen++] = c;
}

static void popForcing(void) {
  if (--tl_forcingLen == 0 && tl_forcing != tl_forcingInline) {
    free(tl_forcing);
    tl_forcing = tl_forcingInline;
    tl_forcingCap = IDRIS2RC2_FORCING_INLINE;
  }
}

IDRIS2RC2_Value *idris2rc2_force(IDRIS2RC2_Value *v) {
  if (!v || idris2rc2_is_unboxed(v) || v->header.tag != IDRIS2RC2_TAG_LAZY)
    return idris2rc2_dup(v);
  IDRIS2RC2_IORef *c = (IDRIS2RC2_IORef *)v;
  // Evaluated: the value is written once and stays while the cell lives.
  // Decided by the cell's own flag, never by looking at `v`: an
  // unevaluated `v` is a closure another thread may free at any moment.
  if (__atomic_load_n(&c->header.reserved, __ATOMIC_ACQUIRE) & IDRIS2RC2_HDR_FLAG)
    return idris2rc2_dup(atomic_load_explicit(&c->av, memory_order_relaxed));

  if (forcingHere(c)) {
    // Its own message, without a source line, so a test can expect it.
    fprintf(stderr, "idris2rc2: a lazy value forces itself\n");
    exit(1);
  }

  // Take our own reference to the closure under the lock: once the lock is
  // released another thread may store a result and drop the cell's.
  idris2rc2_spin_lock(&c->lock);
  IDRIS2RC2_Value *x = atomic_load_explicit(&c->av, memory_order_relaxed);
  if (c->header.reserved & IDRIS2RC2_HDR_FLAG) {
    IDRIS2RC2_Value *r = idris2rc2_dup(x);
    idris2rc2_spin_unlock(&c->lock);
    return r;
  }
  idris2rc2_dup(x);
  idris2rc2_spin_unlock(&c->lock);

  pushForcing(c);
  IDRIS2RC2_Closure *k = (IDRIS2RC2_Closure *)x;
  for (int i = 0; i < k->filled; ++i)
    idris2rc2_dup(k->args[i]);
  IDRIS2RC2_Value *r = idris2rc2_trampoline(idris2rc2_dispatchFn(k->fn, k->arity, k->args));
  popForcing();

  idris2rc2_spin_lock(&c->lock);
  if (!(c->header.reserved & IDRIS2RC2_HDR_FLAG)) {
    atomic_store_explicit(&c->av, idris2rc2_dup(r), memory_order_relaxed);
    __atomic_fetch_or(&c->header.reserved, IDRIS2RC2_HDR_FLAG, __ATOMIC_RELEASE);
    idris2rc2_spin_unlock(&c->lock);
    idris2rc2_drop(x); // the cell's reference
  } else {
    IDRIS2RC2_Value *stored = idris2rc2_dup(atomic_load_explicit(&c->av, memory_order_relaxed));
    idris2rc2_spin_unlock(&c->lock);
    idris2rc2_drop(r);
    r = stored;
  }
  idris2rc2_drop(x); // ours
  return r;
}
