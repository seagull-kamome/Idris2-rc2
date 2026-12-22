||| Registers `Compiler.RC2.RC2.codegenRC2` as the `rc2` code generation
||| backend with Idris2's driver.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Main

import Compiler.Common
import Compiler.RC2.RC2
import Data.IORef
import Idris.Driver
import System

main : IO ()
main = do
  mainWithCodegens [("rc2", codegenRC2)]
  when !(readIORef compileFailed) $ exitWith (ExitFailure 1)
