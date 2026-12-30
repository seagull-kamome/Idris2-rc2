// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

// Companion C for Test221TakenFields.idr: replaces standard input by a file
// holding the line of the test, so that the test does not read what verify.sh
// (or a terminal) happens to give it.

#include "Test221TakenFields.h"

#include <stdio.h>
#include <unistd.h>

int64_t idris2rc2_test221_feed(void) {
    FILE *f = tmpfile();
    if (f == NULL) return -1;
    // the one line the readers' run-time values are computed from
    static const char data[] = "60\n";
    fwrite(data, 1, sizeof data - 1, f);
    fflush(f);
    rewind(f);
    if (dup2(fileno(f), 0) < 0) return -1;
    clearerr(stdin);
    return 0;
}
