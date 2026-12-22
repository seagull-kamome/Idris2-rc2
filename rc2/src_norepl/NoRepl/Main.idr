||| The `rc2` code generation backend with a driver that has no REPL
||| (`idris2-rc2-norepl`). See doc/norepl.md.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module NoRepl.Main

import Compiler.Common
import Compiler.RC2.RC2
import Data.IORef
import NoRepl.Driver
import NoRepl.SchemeStubs
import System

main : IO ()
main = do
  mainNoRepl [("rc2", codegenRC2)]
  when !(readIORef compileFailed) $ exitWith (ExitFailure 1)
