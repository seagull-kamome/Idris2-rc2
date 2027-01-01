module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- idris2rc2_force finds a cell already being evaluated on this thread at
-- any nesting depth (rc2/doc/lazy-memoization.md, "`Force`"). LazyCaf leaves
-- no Idris program that reaches it, so the cells are built in C
-- (LazyForceFramesSupport.c). A chain of nested cells evaluates each thunk
-- once and a second force enters none. Cells that lead into a cycle stop the
-- program before any of them is entered twice, also when each is reached
-- through a cell built on the way: some shapes in child processes (exit
-- status 1), and last a cycle of 257 cells with the lazy-cycle message.

%cg rc2 extraRuntime=Test209LazyForceFrames/LazyForceFramesSupport.c

%foreign "C:idris2rc2_test209_chain"
prim__chain : Int -> PrimIO Int

%foreign "C:idris2rc2_test209_cycle"
prim__cycle : Int -> Int -> Int -> PrimIO Int

%foreign "C:idris2rc2_test209_cycleStatus"
prim__cycleStatus : Int -> Int -> Int -> PrimIO Int

main : IO ()
main = do
  for_ [1, 64, 65, 1024, 10000] $ \n => printLn !(primIO (prim__chain n))
  for_ [(0, 1), (0, 2), (1, 1), (5, 3), (999, 1), (1, 1000)] $ \(before, around) => do
    direct <- primIO (prim__cycleStatus before around 0)
    fresh <- primIO (prim__cycleStatus before around 1)
    printLn (before, around, direct, fresh)
  ignore (primIO (prim__cycle 0 257 0))
