// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

// Unlike Test24CStructSupport's own companion header (void*-typed
// specifically to dodge a duplicate-typedef clash with rc2's own
// generated struct definition), this one declares the REAL
// "test_point" typedef itself -- the same shape a genuine system/
// library header would already provide. Test120CStruct/CgExternStruct.idr's
// own `%cg rc2 externStruct=test_point` is what makes that safe (see
// its own header comment and rc2/doc/directives.md).

#include <stdint.h>
#include <time.h>

typedef struct { int64_t x; double y; } test_point;
typedef struct { int64_t w; int64_t h; } test_size;
typedef struct { double a; double b; } test_pair;

void *idris2rc2_test84_make_point(int64_t x, double y);
void *idris2rc2_test84_make_size(int64_t w, int64_t h);
void *idris2rc2_test84_make_pair(double a, double b);
void idris2rc2_test84_free_point(void *p);
// `struct tm`, a tag only (no typedef): CgSpacedStructName.idr
struct tm *idris2rc2_test84_make_tm(int sec, int min, int hour);
