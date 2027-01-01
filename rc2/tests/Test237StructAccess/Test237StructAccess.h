// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

#pragma once
#include <stdint.h>

// rc2's C includes this header, so this optimizes the Idris functions. At -O2
// gcc happens to read the field again in `waitFor`.
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC optimize("O3")
#endif

// A header may have a macro of this name. rc2 writes `__may_alias__`.
#define may_alias test237_not_an_attribute

// The cell as this header knows it: another type than the one rc2 declares.
struct test237_own { int64_t x; int32_t done; };

void *idris2rc2_test237_make(int64_t x);

static inline int64_t idris2rc2_test237_read(void *p) {
    return ((struct test237_own *)p)->x;
}

static inline void idris2rc2_test237_add(void *p, int64_t n) {
    ((struct test237_own *)p)->x += n;
}

// Sets `done` to 7 from another thread, a little later.
void idris2rc2_test237_finish(void *p);
