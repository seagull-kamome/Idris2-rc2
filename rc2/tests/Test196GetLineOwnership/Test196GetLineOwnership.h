// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

// Companion header for Test196GetLineOwnership.idr: the companion .c's own
// function, called from Idris via %foreign.

#include <stdint.h>

// Makes standard input a file with the lines of the test, whatever stdin was.
int64_t idris2rc2_test196_feed(void);
