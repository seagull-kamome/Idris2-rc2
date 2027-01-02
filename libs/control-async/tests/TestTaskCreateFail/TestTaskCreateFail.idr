module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Control.Task.Scheduler: when a descriptor of a new scheduler cannot be added to
-- its `epoll`, `newSchedulerWith` gives the error and keeps nothing open. epoll_ctl.h
-- makes the chosen addition fail. A descriptor gets the lowest free number, so one
-- opened after the attempts shows whether they left any open. (verify.sh also runs
-- this under valgrind, which sees the memory they left.)

import Control.Task
import Control.Task.Scheduler
import Data.String
import System.Linux.Eventfd
import System.Posix.Errno
import System.Posix.FileDesc

%default covering

-- The n-th addition to an `epoll` from now fails with ENOSPC.
%foreign "CExpr:(idris2rc2_test_epoll_add_fails_at = $1),libc,sys/epoll.h"
prim__failAt : Int32 -> PrimIO Int32

failAt : Int32 -> IO ()
failAt n = ignore (primIO (prim__failAt n))

lowestFree : IO Int32
lowestFree = do
  Right fd <- eventfd 0 EFD_CLOEXEC
    | Left e => putStrLn ("eventfd: " ++ show e) *> pure (-1)
  ignore (close fd)
  pure fd.rawfd

times : Nat
times = 10

-- Run `attempt` ten times with the n-th addition failing.
leavesNothing : String -> Int32 -> (attempt : IO String) -> IO ()
leavesNothing title n attempt = do
  before <- lowestFree
  results <- for [1 .. times] (\_ => failAt n *> attempt)
  failAt 0
  after <- lowestFree
  putStrLn "\{title}, addition \{show n} fails: \{unwords results}; left open: \{show (after - before)}"

create : (workers : Nat) -> IO String
create workers = do
  Right s <- newSchedulerWith workers
    | Left e => pure (if e == ENOSPC then "ENOSPC" else show e)
  closeScheduler s
  pure "created"

main : IO ()
main = do
  for_ [1, 2, 3] $ \n => leavesNothing "newSchedulerWith 0" n (create 0)
  leavesNothing "newSchedulerWith 2" 3 (create 2)
  leavesNothing "runTask" 1 (maybe "Nothing" show <$> runTask (pure (the Int 5)))
  leavesNothing "newSchedulerWith 0" 4 (create 0)
