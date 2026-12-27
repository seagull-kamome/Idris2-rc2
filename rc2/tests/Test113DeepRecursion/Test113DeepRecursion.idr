module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Recursion a million deep that must not overflow the C stack: TRMC, difference lists, and teardown of long structures.
-- Each section is a formerly separate test kept verbatim as its own
-- module (its `main` renamed `run`); see rc2/tests/README.md.

import Test113DeepRecursion.Trmc
import Test113DeepRecursion.TeardownDeep
import Test113DeepRecursion.TeardownShapes
import Test113DeepRecursion.TeardownRandom
import Test113DeepRecursion.ClosureCtx
import Test113DeepRecursion.TrmcHoles
import Test113DeepRecursion.TrmcMutual
import Test113DeepRecursion.TrmcNested
import Test113DeepRecursion.TrmcWrapped

covering
main : IO ()
main = do
    Trmc.run
    TeardownDeep.run
    TeardownShapes.run
    TeardownRandom.run
    ClosureCtx.run
    TrmcHoles.run
    TrmcMutual.run
    TrmcNested.run
    TrmcWrapped.run
