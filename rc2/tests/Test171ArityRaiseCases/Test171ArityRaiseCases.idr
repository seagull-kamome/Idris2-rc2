module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- World arity raising: a world parameter, cancelling the world, an unplanned tail call
-- and a world that is a field of a parameter.
-- Each section is a formerly separate test kept verbatim as its own
-- module (its `main` renamed `run`); see rc2/tests/README.md.

import Test171ArityRaiseCases.ArityRaiseWorldParam
import Test171ArityRaiseCases.ArityRaiseCancelWorld
import Test171ArityRaiseCases.ArityRaiseUnplannedTail
import Test171ArityRaiseCases.ArityRaiseResultWorld

main : IO ()
main = do
    ArityRaiseWorldParam.run
    ArityRaiseCancelWorld.run
    ArityRaiseUnplannedTail.run
    ArityRaiseResultWorld.run
