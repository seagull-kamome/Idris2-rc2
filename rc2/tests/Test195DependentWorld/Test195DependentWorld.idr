module Main

import Data.IORef

data Mode = TextArg | WorldArg

Arg : Mode -> Type
Arg TextArg = String
Arg WorldArg = %World

Result : Mode -> Type
Result TextArg = String
Result WorldArg = IORes Int

%foreign "C:idris2_getPID,libidris2_support,idris_support.h"
getPid : (1 w : %World) -> IORes Int

pick : (m : Mode) -> (1 arg : Arg m) -> Result m
pick TextArg x = x
pick WorldArg w = getPid w

main : IO ()
main = do
  ref <- newIORef (the ((m : Mode) -> (1 x : Arg m) -> Result m) pick)
  choose <- readIORef ref
  putStrLn $ choose TextArg "reachable text"
  p <- fromPrim (choose WorldArg)
  printLn (p > 0)
