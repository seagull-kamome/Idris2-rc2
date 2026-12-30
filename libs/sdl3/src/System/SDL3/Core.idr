||| SDL's errors, its clock, and work between threads: what needs no window and
||| may be called from any thread.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module System.SDL3.Core

%default total

-------------------------------------------------------------------------------
-- Raw FFI

%foreign "CExpr:(SDL_GetError()),libSDL3,SDL3/SDL.h"
prim__getError : PrimIO String

%foreign "CExpr:(SDL_GetVersion()),libSDL3,SDL3/SDL.h"
prim__version : PrimIO Int32

%foreign "CExpr:(SDL_GetTicksNS()),libSDL3,SDL3/SDL.h"
prim__ticksNS : PrimIO Bits64

%foreign "CExpr:SDL_DelayPrecise($1),libSDL3,SDL3/SDL.h"
prim__delayNS : Bits64 -> PrimIO ()

%foreign "CExpr:(idris2rc2_sdl3_runOnMain($1, $2)),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__runOnMain : PrimIO () -> Bits8 -> PrimIO Bits8

%foreign "CExpr:SDL_CleanupTLS(),libSDL3,SDL3/SDL.h"
prim__cleanupTLS : PrimIO ()

-------------------------------------------------------------------------------
-- Errors

||| What failed, and SDL's own message for it.
public export
record SDLError where
  constructor MkSDLError
  operation : String
  message   : String

export
Show SDLError where
  show e = e.operation ++ ": " ++ e.message

||| The error SDL has recorded on this thread, as a failure of `operation`.
export
lastError : HasIO io => (operation : String) -> io SDLError
lastError operation = MkSDLError operation <$> primIO prim__getError

||| Turns the `bool` of an SDL call into an `Either`.
export
checked : HasIO io => (operation : String) -> PrimIO Bits8 -> io (Either SDLError ())
checked operation act = do
  0 <- primIO act
    | _ => pure (Right ())
  Left <$> lastError operation

||| The SDL that is running, which may be newer than the one compiled against.
export
version : HasIO io => io (Int32, Int32, Int32)
version = do
  v <- primIO prim__version
  pure (v `div` 1000000, (v `div` 1000) `mod` 1000, v `mod` 1000)

-------------------------------------------------------------------------------
-- Time

||| Nanoseconds since SDL started.
export
ticksNS : HasIO io => io Bits64
ticksNS = primIO prim__ticksNS

||| Waits this many nanoseconds.
export
delayNS : HasIO io => Bits64 -> io ()
delayNS n = primIO (prim__delayNS n)

||| Waits until `ticksNS` reaches `time`; not at all when it has passed. For a
||| steady frame rate: `swapWindow` waits for nothing under software rendering
||| or on a remote display (doc/sdl3.md, "Frame rate").
export
delayUntil : HasIO io => (time : Bits64) -> io ()
delayUntil time = do
  now <- ticksNS
  when (now < time) $ delayNS (time - now)

-------------------------------------------------------------------------------
-- Threads

||| Has the main thread run `action`, the next time it polls or waits for
||| events; at once when called on the main thread. With `wait` the caller
||| blocks until it has run. `action` cannot reach a window, only leave word for
||| the main thread's `SDL` program, for example in an `IORef` it reads.
export
runOnMain : HasIO io => (wait : Bool) -> (action : IO ()) -> io (Either SDLError ())
runOnMain wait action = liftIO $
  checked "SDL_RunOnMainThread" (prim__runOnMain (toPrim action) (if wait then 1 else 0))

||| Frees what SDL keeps for the calling thread, its last error above all. SDL
||| does this itself only for threads it started: call it last on a `fork`ed
||| thread that has used SDL.
export
leaveThread : HasIO io => io ()
leaveThread = primIO prim__cleanupTLS
