module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- idris2rc2_force finds a cell already being evaluated on this thread at
-- any nesting depth (rc2/doc/lazy-memoization.md, "`Force`"). LazyCaf leaves
-- no Idris program that reaches it, so the cells are built in C
-- (LazyForceFramesSupport.c). A chain of nested cells, across 64 deep,
-- evaluates each thunk once and a second force enters none; a cycle of 257
-- cells stops the program with the lazy-cycle message.

%cg rc2 extraRuntime=Test209LazyForceFrames/LazyForceFramesSupport.c

%foreign "C:idris2rc2_test209_chain"
prim__chain : Int -> PrimIO Int

%foreign "C:idris2rc2_test209_cycle"
prim__cycle : Int -> PrimIO Int

main : IO ()
main = do
  for_ [1, 64, 65, 1024] $ \n => printLn !(primIO (prim__chain n))
  ignore (primIO (prim__cycle 257))
