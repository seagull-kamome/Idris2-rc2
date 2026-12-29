// What C reads through the `char *` of a String argument, up to the NUL.
//
// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

#include "Test215StringPositions.h"

#include <string.h>

int64_t idris2rc2_test215_length(char const *s) {
  return (int64_t)strlen(s);
}

int64_t idris2rc2_test215_sum(char const *s) {
  int64_t sum = 7;
  for (; *s; s++) sum = (sum * 31 + (unsigned char)*s) % 1000003;
  return sum;
}
