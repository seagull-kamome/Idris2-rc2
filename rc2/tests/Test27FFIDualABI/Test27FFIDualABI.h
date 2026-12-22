// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

#include <stdint.h>

int64_t idris2rc2_test27_add(int64_t a, int64_t b);
uint64_t idris2rc2_test27_scaleBits64(uint64_t x, uint64_t factor);
int32_t idris2rc2_test27_scaleInt32(int32_t x, int32_t factor);
double idris2rc2_test27_mulDouble(double a, double b);
int64_t idris2rc2_test27_mixed(int64_t n, const char *tag);
void idris2rc2_test27_noop(int64_t n);
char idris2rc2_test27_bumpChar(char c);

// absorbed from former Test50FFIInlineNoWorker.h
int64_t idris2rc2_test50_add(int64_t a, int64_t b);
int64_t idris2rc2_test50_mixed(int64_t n, const char *tag);
void idris2rc2_test50_noop(int64_t n);
char idris2rc2_test50_bumpChar(char c);

// Takes an Idris closure it never calls: only how the argument is passed
// and dropped matters (see check.sh).
int64_t idris2rc2_test27_ignoreClosure(void *f, int64_t n);
