// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

// Spliced into the generated C by StrBufLen.idr's `%cg rc2 extraRuntime`, after
// `#include <idris2rc2_runtime.h>`. Not named Test169Strings.c: verify.sh would
// also link it in as a companion object, a second definition of the function.

#include <stdint.h>

// The NUL-terminated buffer size idris2rc2_strAppend and the fast pack/concat
// primitives ask idris2rc2_mkEmptyString for, without allocating it.
int64_t idris2rc2_test169_strBufLen(int64_t len) {
    return (int64_t)(idris2rc2_checkedStrLen((size_t)len) + 1);
}
