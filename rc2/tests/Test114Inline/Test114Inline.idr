module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Compiler.RC2.Inline (rc2/doc/inlining.md): small-function splicing, comparison fusion through a call, and dead code left behind.
-- Each section is a formerly separate test kept verbatim as its own
-- module (its `main` renamed `run`); see rc2/tests/README.md.

import Test114Inline.SmallFunctionInline
import Test114Inline.CompareFusionThroughCall
import Test114Inline.DeadCodeInline
import Test114Inline.InlineCalleeFirst
import Test114Inline.FunDedup
import Test114Inline.ConstFields
import Test114Inline.ShareSubtrees

main : IO ()
main = do
    SmallFunctionInline.run
    CompareFusionThroughCall.run
    DeadCodeInline.run
    InlineCalleeFirst.run
    FunDedup.run
    ConstFields.run
    ShareSubtrees.run
