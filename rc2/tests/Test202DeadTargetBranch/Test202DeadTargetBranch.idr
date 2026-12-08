module Main

import System
import System.Info

-- Idris has no conditional compilation: code for another backend sits in the branch of a
-- comparison with `codegen`, and calls what rc2 cannot build. Both kinds are here, only in
-- the branch not taken: a `%foreign` with no C implementation, and a C function that does
-- not exist, from a library and a header that do not either. The build only succeeds when every such branch is gone (rc2/doc/static-eval.md,
-- rc2/doc/dead-code-elim.md). `OsBranch.idr` does the same with `os`, for check.sh.

%foreign "scheme:(lambda (x) (+ x 1))"
schemeOnly : Int -> Int

%foreign "C:rc2test_no_such_function,librc2test_no_such_library,rc2test_no_such_header.h"
noSuchFunction : Int -> Int

-- In a CAF.
viaIf : Int
viaIf = if codegen == "rc2" then 1 else schemeOnly 1

viaCase : Int
viaCase = case codegen of
  "rc2" => 2
  _ => noSuchFunction 2

-- In a function, with a run-time argument.
step : Int -> Int
step x = if codegen /= "rc2" then schemeOnly x + noSuchFunction x else x * 10

main : IO ()
main = do
  printLn viaIf
  printLn viaCase
  args <- getArgs
  printLn (step (cast (length args)))
  putStrLn (if codegen == "rc2" then "rc2" else show (schemeOnly 0))
