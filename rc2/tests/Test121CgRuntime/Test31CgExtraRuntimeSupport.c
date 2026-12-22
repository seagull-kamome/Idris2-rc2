// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

// Injected via `%cg rc2 extraRuntime=...` (Test121CgRuntime/CgExtraRuntime.idr) --
// not a real standalone translation unit, no #include guard needed:
// spliced as raw text into rc2's own generated .c, right after its
// own `#include <idris2rc2_runtime.h>`.

#include <stdint.h>

int64_t idris2rc2_test31_extra_double(int64_t x) {
    return x * 2;
}
