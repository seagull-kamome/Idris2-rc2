// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

#include <locale.h>

#include "Test82RuntimeLocale.h"

char const *idris2rc2_test82_ctype(void) {
    return setlocale(LC_CTYPE, NULL);
}
