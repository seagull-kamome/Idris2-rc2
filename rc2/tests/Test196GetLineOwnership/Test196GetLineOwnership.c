// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

// Companion C for Test196GetLineOwnership.idr: replaces standard input by a file
// holding the lines of the test, so that the test does not read what verify.sh
// (or a terminal) happens to give it.

#include "Test196GetLineOwnership.h"

#include <stdio.h>
#include <unistd.h>

int64_t idris2rc2_test196_feed(void) {
    FILE *f = tmpfile();
    if (f == NULL) return -1;
    // a plain line, a CRLF line, a line with a CR inside it, a line with a NUL
    // inside it, and a last line with no newline at all
    static const char data[] = "first\nsecond\r\nmid\rdle\nnul\0byte\nlast-no-newline";
    fwrite(data, 1, sizeof data - 1, f);
    fflush(f);
    rewind(f);
    if (dup2(fileno(f), 0) < 0) return -1;
    clearerr(stdin);
    return 0;
}
