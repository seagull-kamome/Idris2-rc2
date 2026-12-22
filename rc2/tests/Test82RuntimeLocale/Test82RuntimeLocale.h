// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

#pragma once

// Read back the process's current LC_CTYPE, so the Idris side can prove
// idris2rc2_rtInit's setlocale(LC_ALL, "") actually ran.
char const *idris2rc2_test82_ctype(void);
