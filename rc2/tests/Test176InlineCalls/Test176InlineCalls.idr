module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

import System
import Test176InlineCalls.InlineWithCalls

main : IO ()
main = do
  args <- getArgs
  run (cast (length args) + 4)
