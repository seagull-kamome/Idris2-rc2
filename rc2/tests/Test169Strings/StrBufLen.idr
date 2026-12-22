module Test169Strings.StrBufLen

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- The buffer size of a String whose payload is UINT32_MAX bytes, the most
-- its uint32_t length holds, counts the NUL: 4294967296, not 0. Checked in C
-- (StrBufLenSupport.c) rather than by building a 4 GiB String.

%cg rc2 extraRuntime=Test169Strings/StrBufLenSupport.c

%foreign "C:idris2rc2_test169_strBufLen"
prim__strBufLen : Int -> PrimIO Int

export
run : IO ()
run = for_ [0, 1, 4294967294, 4294967295] $ \n => printLn !(primIO (prim__strBufLen n))
