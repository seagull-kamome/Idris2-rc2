module Main

import System
import System.Info

-- Built by check.sh with `nocc` and each `target-os`: the C must call the function of that
-- OS's branch only, and include that OS's header only. None of them exists, so it is never
-- compiled.

%foreign "C:rc2test_only_windows,librc2test_windows,rc2test_windows.h"
onlyWindows : Int -> Int

%foreign "C:rc2test_only_linux,librc2test_linux,rc2test_linux.h"
onlyLinux : Int -> Int

%foreign "C:rc2test_only_other,librc2test_other,rc2test_other.h"
onlyOther : Int -> Int

-- In a CAF.
sep : Int
sep = if isWindows then onlyWindows 0 else onlyOther 0

-- In a function, with a run-time argument.
pick : Int -> Int
pick x = case os of
  "windows" => onlyWindows x
  "Linux" => onlyLinux x
  _ => onlyOther x

main : IO ()
main = do
  args <- getArgs
  printLn (sep + pick (cast (length args)))
