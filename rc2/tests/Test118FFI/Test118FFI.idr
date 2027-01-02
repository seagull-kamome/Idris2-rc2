module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- RefC can run these calls, including the C twins of the CExpr bindings.
-- The Integer arguments and results are in Test119FFINoRefc.FFIInteger.

import Test118FFI.FFIStrings
import Test118FFI.WideDualABIWorker
import Test118FFI.FFIMalloc
import Test118FFI.FFICExpr

-- The checks read each wrapper's C shape; a wrapper nothing calls is otherwise left out.
%cg rc2 keepforeign

main : IO ()
main = do
    FFIStrings.run
    WideDualABIWorker.run
    FFIMalloc.run
    FFICExpr.run
