module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Loop conversion (Compiler.RC2.Opts.Loop, rc2/doc/loop-conversion.md): self-tail loops, their continuations, invariant and native-shadowed parameters, a loop with no exit, and direct tail calls to leaf functions.
-- Each section is a formerly separate test kept verbatim as its own
-- module (its `main` renamed `run`); see rc2/tests/README.md.

import Test110Loop.SelfTailLoop
import Test110Loop.LoopContinuePostDrop
import Test110Loop.LoopInvariantParam
import Test110Loop.LoopCallArgNativeShadow
import Test110Loop.LoopConstClosureParam
import Test110Loop.EndlessLoopLet
import Test110Loop.LeafTail

partial
main : IO ()
main = do
    SelfTailLoop.run
    LoopContinuePostDrop.run
    LoopInvariantParam.run
    LoopCallArgNativeShadow.run
    LoopConstClosureParam.run
    EndlessLoopLet.run
    LeafTail.run
