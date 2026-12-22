module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Must fail to compile with the message in ExportGCPtrReturn.err (checked by
-- ../check.sh); never imported by Test118FFI.

import System.FFI

%export "C:bad_export_gcptr"
wrap : Int -> GCAnyPtr
wrap _ = believe_me ()

main : IO ()
main = putStrLn "unreachable"
