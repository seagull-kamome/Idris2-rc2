module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- These calls rely on rc2's foreign conventions or return different
-- results with RefC. RefC cannot marshal Integer arguments or results.

import Test119FFINoRefc.GCPtrAliasString
import Test119FFINoRefc.ConstCFStringReturn
import Test119FFINoRefc.CExprPriority
import Test119FFINoRefc.NativePtr
import Test119FFINoRefc.ForeignScalar
import Test119FFINoRefc.CollectSafe
import Test119FFINoRefc.FFIInteger

-- check.sh inspects the GMP wrappers even when all calls were inlined.
%cg rc2 keepforeign

main : IO ()
main = do
    GCPtrAliasString.run
    ConstCFStringReturn.run
    CExprPriority.run
    NativePtr.run
    ForeignScalar.run
    CollectSafe.run
    FFIInteger.run
