// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

#include "Test129CExprPriority.h"

// Wrong on purpose: a call to this means the `C:`/`RefC:` tag won over `CExpr:`.
int64_t idris2rc2_test129_priority(void) { return 999; }
