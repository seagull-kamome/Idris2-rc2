module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Must fail to compile with the message in ExportListArgument.err (checked by
-- ../check.sh); never imported by Test118FFI.

%export "C:bad_export_list"
sumAll : List Int -> Int
sumAll = sum

main : IO ()
main = printLn (sumAll [1, 2, 3])
