// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

#include "Test236StructReadOrder.h"
#include <stdlib.h>

typedef struct { int64_t x; } cell;

// The cell made last: a name for it that Idris never sees.
static cell *last;

void *idris2rc2_test236_make(int64_t x) {
    last = malloc(sizeof(cell));
    last->x = x;
    return last;
}

int64_t idris2rc2_test236_bump(void) {
    last->x += 100;
    return last->x;
}

void idris2rc2_test236_free(void *p) { free(p); }
