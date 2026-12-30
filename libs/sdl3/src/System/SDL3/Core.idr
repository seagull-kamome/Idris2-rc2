||| Starting and stopping SDL, its errors, and its clock.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module System.SDL3.Core

import Data.Bits

%default total

-------------------------------------------------------------------------------
-- Raw FFI

%foreign "CExpr:(idris2rc2_sdl3_init($1)),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__init : Bits32 -> PrimIO Bits8

%foreign "CExpr:SDL_Quit(),libSDL3,SDL3/SDL.h"
prim__quit : PrimIO ()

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
lastError : (operation : String) -> IO SDLError
lastError operation = MkSDLError operation <$> primIO prim__getError

||| Turns the `bool` of an SDL call into an `Either`.
export
checked : (operation : String) -> PrimIO Bits8 -> IO (Either SDLError ())
checked operation act = do
  0 <- primIO act
    | _ => pure (Right ())
  Left <$> lastError operation

-------------------------------------------------------------------------------
-- Init and quit

||| What `SDL_Init` starts.
public export
data Subsystem = Audio | Video | Joystick | Haptic | Gamepad | Events | Sensor | Camera

flag : Subsystem -> Bits32
flag Audio    = 0x00000010
flag Video    = 0x00000020
flag Joystick = 0x00000200
flag Haptic   = 0x00001000
flag Gamepad  = 0x00002000
flag Events   = 0x00004000
flag Sensor   = 0x00008000
flag Camera   = 0x00010000

||| Starts SDL. The thread that does so is SDL's main thread from then on: it
||| must be the program's own first thread, and windows and events belong to it.
export
init : List Subsystem -> IO (Either SDLError ())
init subsystems = checked "SDL_Init" (prim__init (foldl (\acc, s => acc .|. flag s) 0 subsystems))

||| Stops SDL. Destroy windows and GL contexts first.
export
quit : IO ()
quit = primIO prim__quit

||| Runs `body` between `init` and `quit`.
export
withSDL : List Subsystem -> (body : IO (Either SDLError a)) -> IO (Either SDLError a)
withSDL subsystems body = do
  Right () <- init subsystems
    | Left e => pure (Left e)
  result <- body
  quit
  pure result

||| The SDL that is running, which may be newer than the one compiled against.
export
version : IO (Int32, Int32, Int32)
version = do
  v <- primIO prim__version
  pure (v `div` 1000000, (v `div` 1000) `mod` 1000, v `mod` 1000)

-------------------------------------------------------------------------------
-- Time

||| Nanoseconds since `init`.
export
ticksNS : IO Bits64
ticksNS = primIO prim__ticksNS

||| Waits this many nanoseconds.
export
delayNS : Bits64 -> IO ()
delayNS n = primIO (prim__delayNS n)

||| Waits until `ticksNS` reaches `time`; not at all when it has passed. For a
||| steady frame rate: `swapWindow` waits for nothing under software rendering
||| or on a remote display (doc/sdl3.md, "Frame rate").
export
delayUntil : (time : Bits64) -> IO ()
delayUntil time = do
  now <- ticksNS
  when (now < time) $ delayNS (time - now)

-------------------------------------------------------------------------------
-- Threads

||| Has the main thread run `action`, the next time it polls or waits for
||| events; at once when called on the main thread. With `wait` the caller
||| blocks until it has run. The way for a `fork`ed thread to touch a window.
export
runOnMain : (wait : Bool) -> (action : IO ()) -> IO (Either SDLError ())
runOnMain wait action =
  checked "SDL_RunOnMainThread" (prim__runOnMain (toPrim action) (if wait then 1 else 0))

||| Frees what SDL keeps for the calling thread, its last error above all. SDL
||| does this itself only for threads it started: call it last on a `fork`ed
||| thread that has used SDL.
export
leaveThread : IO ()
leaveThread = primIO prim__cleanupTLS
