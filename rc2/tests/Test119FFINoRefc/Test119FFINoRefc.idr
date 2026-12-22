module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- %foreign calls real RefC cannot build: a String aliasing its GCAnyPtr argument, a const char * return, `CExpr:` priority over `C:`, `C__collect_safe:` read as `C:`.
-- Each section is a formerly separate test kept verbatim as its own
-- module (its `main` renamed `run`); see rc2/tests/README.md.

import Test119FFINoRefc.GCPtrAliasString
import Test119FFINoRefc.ConstCFStringReturn
import Test119FFINoRefc.CExprPriority
import Test119FFINoRefc.NativePtr
import Test119FFINoRefc.ForeignScalar
import Test119FFINoRefc.CollectSafe

main : IO ()
main = do
    GCPtrAliasString.run
    ConstCFStringReturn.run
    CExprPriority.run
    NativePtr.run
    ForeignScalar.run
    CollectSafe.run
