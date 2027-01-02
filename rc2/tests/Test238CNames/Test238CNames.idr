module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Names that used to become the same C name, so that the C didn't compile (rc2/doc/c-names.md):
-- `f'` and `f_tick`, a lambda inside `f` and a function `f_0`, `P_Q.g` and `P.Q.g`, a character and
-- its code. They are in a module of their own, called from another: `check.sh` builds the same with
-- `--inc rc2`, where the two are compiled apart and have to agree on the names.

import Test238CNames.Report

main : IO ()
main = report
