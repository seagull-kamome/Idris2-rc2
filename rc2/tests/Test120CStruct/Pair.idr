module Test120CStruct.Pair

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Test120CStruct/CgExternStruct.idr's imported module: its own `externStruct`
-- directive has to reach the C file generated for Main as well.

import System.FFI

%cg rc2 externStruct=test_pair

public export
Pair : Type
Pair = Struct "test_pair" [("a", Double), ("b", Double)]

export
%foreign "C:idris2rc2_test84_make_pair,libc,Test84CgExternStruct.h"
prim__makePair : Double -> Double -> PrimIO Pair

export
%foreign "C:idris2rc2_test84_free_point,libc,Test84CgExternStruct.h"
prim__freePair : Pair -> PrimIO ()

export
sumPair : Pair -> Double
sumPair p = getField p "a" + getField p "b"
