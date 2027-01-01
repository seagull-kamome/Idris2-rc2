// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

// void* for the struct: rc2's own C declares the type (see
// Test24CStructSupport.h).

#include <stdint.h>

void *idris2rc2_test236_make(int64_t x);
int64_t idris2rc2_test236_bump(void);
void idris2rc2_test236_free(void *p);
