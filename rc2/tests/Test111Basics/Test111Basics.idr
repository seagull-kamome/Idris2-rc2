module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Basic language features: arithmetic, recursion (mutual and non-tail), closures and higher-order functions.
-- Each section is a formerly separate test kept verbatim as its own
-- module (its `main` renamed `run`); see rc2/tests/README.md.

import Test111Basics.Basics
import Test111Basics.Recursion
import Test111Basics.Closures

main : IO ()
main = do
    Basics.run
    Recursion.run
    Closures.run
