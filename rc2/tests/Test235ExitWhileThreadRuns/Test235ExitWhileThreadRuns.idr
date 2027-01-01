module Main

-- main ends while a `fork`ed thread still reads a top-level value
-- (rc2/doc/runtime-lifecycle.md, "When a thread is still running"). Nothing
-- waits for the thread, so the program has to end normally under it.

import System

table : List String
table = map (\i => "entry " ++ show i) [the Int 1 .. 200000]

-- Reads the whole table again and again, for longer than main lives.
%noinline
busy : Int -> Int -> Int
busy 0 acc = acc
busy k acc = busy (k - 1) (acc + cast (foldl (\a, s => a + length s) 0 table))

main : IO ()
main = do
  printLn (length table)
  _ <- fork (printLn (busy 1000000 0))
  usleep 50000
  putStrLn "main ends"
