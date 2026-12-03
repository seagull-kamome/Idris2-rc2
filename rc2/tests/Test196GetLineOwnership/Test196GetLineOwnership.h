// Copyright 2026, Hattori,Hiroki. All rights reserved.
// This module was licensed by BSD3.

// Companion header for Test196GetLineOwnership.idr: the companion .c's own
// function, called from Idris via %foreign.

#include <stdint.h>

// Makes standard input a file with the lines of the test, whatever stdin was.
int64_t idris2rc2_test196_feed(void);
