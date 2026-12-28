module Main

-- `getLine` (Prelude.IO.prim__getStr, upstream's `idris2_getStr`) is sent to rc2's own
-- `idris2rc2_getStrFixed` (Compiler.RC2.ForeignDivert, doc/fastpack-fix.md). Upstream hands the
-- caller a malloc'd getline buffer that the generic wrapper copied and never freed (8 KB a call;
-- valgrind finds it as `definitely lost`), and ended the line at a NUL byte.
--
-- What is read: the lines end at the first newline or carriage return, a NUL inside the line is
-- kept (RefC and Chez cut the line there, so this test checks only the saved output), and
-- the end of input gives the empty string, a thousand times over.

%foreign "C:idris2rc2_test196_feed,libc,Test196GetLineOwnership.h"
prim__feed : PrimIO Int

%foreign "C:idris2_getStr, libidris2_support, idris_support.h"
readAlias : PrimIO String

readLines : IO String -> Nat -> IO ()
readLines _ Z = pure ()
readLines read (S k) = do
  l <- read
  putStrLn (show l ++ " " ++ show (length l))
  readLines read k

-- The number of empty lines among `n` reads at the end of input.
emptyReads : Nat -> Nat -> IO Nat
emptyReads Z acc = pure acc
emptyReads (S k) acc = do
  l <- getLine
  emptyReads k (if l == "" then S acc else acc)

main : IO ()
main = do
  ok <- primIO prim__feed
  printLn ok
  readLines getLine 5
  n <- emptyReads 1000 0
  printLn n
  ignore $ primIO prim__feed
  readLines (primIO readAlias) 6
