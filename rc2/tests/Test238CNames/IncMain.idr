module IncMain

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- No prelude: an incremental build links only modules built with `--inc rc2`.
import Builtin
import PrimIO
import Test238CNames.Report

main : IO ()
main = report
