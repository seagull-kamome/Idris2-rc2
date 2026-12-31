module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Control.Task.Scheduler: a scheduler that was closed is freed, with what the
-- operations it forgot hold. Each case gives something of the scheduler a
-- pointer whose finalizer counts, and looks at the count after the close: one
-- that is still reachable is never finalized. (verify.sh also runs this under
-- valgrind, which sees what no pointer is tied to.)

import Control.Task
import Control.Task.Scheduler
import Control.Task.Source
import Data.Bits
import Data.IORef
import System
import System.FFI
import System.Linux.Epoll
import System.Linux.Eventfd
import System.Posix.Errno
import System.Posix.FileDesc

%default covering

-- A value that adds one to the count when it is freed.
Token : Type
Token = GCAnyPtr

newToken : IORef Nat -> IO Token
newToken freed = do
  p <- malloc 1
  onCollectAny p (\q => free q *> modifyIORef freed S)

touch : Token -> IO ()
touch t = ignore (newIORef t)

-- An operation that never ends, with the token in its completion and in what
-- follows it: `keep` is given the completion, to leave it in the scheduler.
holding : Token -> (Env -> IO () -> IO Cancel) -> Task ()
holding tok keep = Async (\env, done => keep env (touch tok *> done ())) *> Pinned (touch tok)

-- A source that is never taken out: freed with the scheduler, whatever ran.
attached : IORef Nat -> FileDesc -> Task ()
attached freed fd = Async (\env, done => do
  tok <- newToken freed
  _ <- env.addSource (MkSource fd (touch tok))
  done ()
  pure noCancel)

report : String -> IORef Nat -> (expected : Nat) -> IO ()
report title freed expected = do
  n <- readIORef freed
  putStrLn (title ++ ": " ++ show n ++ " of " ++ show expected ++ " freed")

-- Tasks that run to their end, `times` times.
ran : FileDesc -> String -> (Task () -> IO ()) -> Task () -> IO ()
ran fd title runner t = do
  freed <- newIORef 0
  let times = the Nat 10
  for_ [1 .. times] (\_ => runner (attached freed fd *> t))
  report title freed times

-- Close a scheduler that `use` has given something to do, with the token in it.
closedAfter : FileDesc -> String -> (workers : Nat) -> (use : Scheduler -> Token -> IO ()) -> IO ()
closedAfter fd title workers use = do
  freed <- newIORef 0
  start freed
  report title freed 2
  where
    start : IORef Nat -> IO ()
    start freed = do
      Right s <- newSchedulerWith workers
        | Left e => putStrLn ("newSchedulerWith: " ++ show e)
      submit s (attached freed fd)
      ignore (turn s 0)
      newToken freed >>= use s
      closeScheduler s

-- What the task waits for has not come when the scheduler is closed.
closedWaiting : FileDesc -> String -> (Token -> Task ()) -> IO ()
closedWaiting fd title t = closedAfter fd title 0 (\s, tok => submit s (t tok) *> ignore (turn s 0))

-- A handle outlives its scheduler: giving the task up still runs its `finally`
-- and wakes nobody, not even a task that waits for what is given up.
cancelledAfterClose : IORef Nat -> IO ()
cancelledAfterClose freed = do
  Right s <- newScheduler
    | Left e => putStrLn ("newScheduler: " ++ show e)
  tok <- newToken freed
  h <- submitHandle s (do
    p <- fork (finally (\_ => touch tok *> putStrLn "cancelled after the close: released") (sleepFor 60000))
    ignore (waitMaybe p)
    Pinned (touch tok *> putStrLn "went on after the close"))
  ignore (turn s 0)
  closeScheduler s
  putStrLn "cancelled after the close: closed"
  cancelTask h

main : IO ()
main = do
  Right efd <- eventfd 0 (EFD_NONBLOCK .|. EFD_CLOEXEC)
    | Left e => putStrLn ("eventfd: " ++ show e)
  Right other <- eventfd 0 (EFD_NONBLOCK .|. EFD_CLOEXEC)
    | Left e => putStrLn ("eventfd: " ++ show e)
  let waits = ignore (awaitReadable efd)
      far = 9999999999999

  ran other "runTask" (ignore . runTask) (pure ())
  ran other "runTask, a race" (ignore . runTask) (ignore (race waits (sleepFor 1)))
  ran other "runTask, a promise" (ignore . runTask) (fork (sleepFor 1) >>= wait)
  ran other "runTask, Empty" (ignore . runTask) Empty
  ran other "runTaskVirtual" (ignore . runTaskVirtual) (sleepFor 1000)
  ran other "runTaskWith" (ignore . runTaskWith 2) (ignore (both (blocking (pure ())) (blocking (pure ()))))
  ran other "runTaskParallel" (ignore . runTaskParallel 2) (ignore (both (liftIO (pure ())) (liftIO (pure ()))))
  ran other "runTaskFirst" (ignore . runTaskFirst 0) (spawn waits *> spawn (sleepFor 60000))

  closedWaiting other "closed with a timer" (\t => holding t (\env, act => env.addTimer far act))
  closedWaiting other "closed with a descriptor" (\t => holding t (\env, act => env.watchFd efd EPOLLIN (\_ => act)))
  closedWaiting other "closed with a source" (\t => holding t (\env, act =>
    either (const noCancel) id <$> env.addSource (MkSource efd act)))
  closedWaiting other "closed with a cleanup" (\t => holding t (\env, act => pure (MkCancel act)))
  closedWaiting other "closed in a race" (\t => ignore (race waits (holding t (\env, act => pure (MkCancel act)))))
  closedWaiting other "closed with a slot" (\t => holding t (\env, act =>
    noCancel <$ env.slot "value" (pure (Right (act, pure ())))))
  closedWaiting other "closed with a slot to release" (\t => holding t (\env, act =>
    noCancel <$ env.slot "value" (pure (Right ((), act)))))
  closedAfter other "closed with an action posted" 0 (\s, t =>
    submit s (holding t (\env, act => env.post act *> pure noCancel)))
  closedAfter other "closed with a job queued" 1 (\s, t => do
    submit s (blocking (usleep 50000))
    submit s (holding t (\env, act => env.offload act)))
  -- the step that is dropped ends the wait of another task, which has no step to go
  -- on with either: what it was handed is given back, and that ends the next wait
  closedAfter other "closed with steps that make others" 0 (\s, t => do
    end <- newIORef (pure ())
    for_ [the Nat 1 .. 3] $ \i => do
      before <- readIORef end
      submit s (handoff (\env, done => writeIORef end (done t) *> pure noCancel)
                        (\u => touch u *> putStrLn ("handed back " ++ show i) *> before) >>= Pinned . touch)
    submit s (spawnOwning (join (readIORef end)) (pure ())))
  freed <- newIORef 0
  cancelledAfterClose freed
  report "cancelled after the close" freed 1
  ignore (close efd)
  ignore (close other)
