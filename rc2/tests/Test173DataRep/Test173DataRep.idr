module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Constructor representation: ADTs mixing native and boxed fields, and nullary constructors as operands.
-- Each section is a formerly separate test kept verbatim as its own
-- module (its `main` renamed `run`); see rc2/tests/README.md.

import Test173DataRep.ConstructorFields
import Test173DataRep.EmptyCon

main : IO ()
main = do
    ConstructorFields.run
    EmptyCon.run
