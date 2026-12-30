||| The event queue. Main thread only.
|||
||| SDL's `SDL_Event` is a union; `pollEvent` copies what a program needs out
||| of it into an `Event`, so nothing here points into SDL's memory.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module System.SDL3.Event

import public System.SDL3.Scancode
import System.FFI
import System.SDL3.Core
import System.SDL3.Window

%default total

-------------------------------------------------------------------------------
-- Raw FFI

data RawEvent : Type where [external]

%foreign "CExpr:((void *)idris2rc2_sdl3_pollEvent()),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__poll : PrimIO AnyPtr
%foreign "CExpr:((void *)idris2rc2_sdl3_waitEvent($1)),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__wait : Int32 -> PrimIO AnyPtr
%foreign "CExpr:(idris2rc2_sdl3_pushEvent($1)),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__push : Bits32 -> PrimIO Bits8
%foreign "CExpr:(idris2rc2_sdl3_pushKey($1, $2, $3)),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__pushKey : Bits8 -> Int32 -> Bits32 -> PrimIO Bits8

%foreign "CExpr:(idris2rc2_sdl3_isKeyDown($1)),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__isDown : Int32 -> PrimIO Bits8

%foreign "CExpr:(((SDL_Event *)$1)->type),libSDL3,SDL3/SDL.h"
prim__type : Ptr RawEvent -> PrimIO Bits32

%foreign "CExpr:(((SDL_Event *)$1)->window.windowID),libSDL3,SDL3/SDL.h"
prim__windowID : Ptr RawEvent -> PrimIO Bits32
%foreign "CExpr:(((SDL_Event *)$1)->window.data1),libSDL3,SDL3/SDL.h"
prim__windowData1 : Ptr RawEvent -> PrimIO Int32
%foreign "CExpr:(((SDL_Event *)$1)->window.data2),libSDL3,SDL3/SDL.h"
prim__windowData2 : Ptr RawEvent -> PrimIO Int32

%foreign "CExpr:(((SDL_Event *)$1)->key.scancode),libSDL3,SDL3/SDL.h"
prim__keyScancode : Ptr RawEvent -> PrimIO Int32
%foreign "CExpr:(((SDL_Event *)$1)->key.key),libSDL3,SDL3/SDL.h"
prim__keyKey : Ptr RawEvent -> PrimIO Bits32
%foreign "CExpr:(((SDL_Event *)$1)->key.mod),libSDL3,SDL3/SDL.h"
prim__keyMod : Ptr RawEvent -> PrimIO Bits16
%foreign "CExpr:(((SDL_Event *)$1)->key.repeat),libSDL3,SDL3/SDL.h"
prim__keyRepeat : Ptr RawEvent -> PrimIO Bits8

%foreign "CExpr:(((SDL_Event *)$1)->text.text),libSDL3,SDL3/SDL.h"
prim__text : Ptr RawEvent -> PrimIO String

%foreign "CExpr:(((SDL_Event *)$1)->motion.x),libSDL3,SDL3/SDL.h"
prim__motionX : Ptr RawEvent -> PrimIO Double
%foreign "CExpr:(((SDL_Event *)$1)->motion.y),libSDL3,SDL3/SDL.h"
prim__motionY : Ptr RawEvent -> PrimIO Double
%foreign "CExpr:(((SDL_Event *)$1)->motion.xrel),libSDL3,SDL3/SDL.h"
prim__motionDX : Ptr RawEvent -> PrimIO Double
%foreign "CExpr:(((SDL_Event *)$1)->motion.yrel),libSDL3,SDL3/SDL.h"
prim__motionDY : Ptr RawEvent -> PrimIO Double

%foreign "CExpr:(((SDL_Event *)$1)->button.button),libSDL3,SDL3/SDL.h"
prim__button : Ptr RawEvent -> PrimIO Bits8
%foreign "CExpr:(((SDL_Event *)$1)->button.clicks),libSDL3,SDL3/SDL.h"
prim__buttonClicks : Ptr RawEvent -> PrimIO Bits8
%foreign "CExpr:(((SDL_Event *)$1)->button.x),libSDL3,SDL3/SDL.h"
prim__buttonX : Ptr RawEvent -> PrimIO Double
%foreign "CExpr:(((SDL_Event *)$1)->button.y),libSDL3,SDL3/SDL.h"
prim__buttonY : Ptr RawEvent -> PrimIO Double

%foreign "CExpr:(((SDL_Event *)$1)->wheel.x),libSDL3,SDL3/SDL.h"
prim__wheelX : Ptr RawEvent -> PrimIO Double
%foreign "CExpr:(((SDL_Event *)$1)->wheel.y),libSDL3,SDL3/SDL.h"
prim__wheelY : Ptr RawEvent -> PrimIO Double

-------------------------------------------------------------------------------
-- Events

||| A key press or release.
public export
record KeyEvent where
  constructor MkKeyEvent
  ||| Where the key is.
  scancode : Scancode
  ||| What the user's layout has there (`SDL_Keycode`): the character for a
  ||| printing key, so `cast 'q'` is Q.
  key      : Bits32
  ||| `SDL_Keymod` bits.
  mods     : Bits16
  ||| Held down long enough for the system to send it again.
  repeat   : Bool

public export
data MouseButton = LeftButton | MiddleButton | RightButton | ExtraButton Bits8

public export
data WindowChange = Shown | Covered | Exposed
                  | Moved Int32 Int32
                  | ||| New `windowSize`.
                    Resized Int32 Int32
                  | ||| New `windowPixelSize`.
                    PixelSizeChanged Int32 Int32
                  | FocusGained | FocusLost
                  | ||| The user wants to close this window; it stays open
                    ||| until the program destroys it.
                    CloseRequested

public export
data Event
  = ||| The program is asked to end: by the system, or because its last window
    ||| was asked to close.
    Quit
  | ||| The `windowID`, and what happened to it.
    WindowEvent Bits32 WindowChange
  | KeyDown KeyEvent
  | KeyUp KeyEvent
  | ||| What was typed, after the input method. Only after `startTextInput`.
    TextInput String
  | ||| x, y, and how far the pointer moved.
    MouseMotion Double Double Double Double
  | ||| Which button, x, y, and the click count (2 for a double click).
    MouseDown MouseButton Double Double Bits8
  | MouseUp MouseButton Double Double
  | ||| Right and up are positive.
    MouseWheel Double Double
  | ||| An event this module does not decode, with its `SDL_EventType`.
    Other Bits32

toButton : Bits8 -> MouseButton
toButton 1 = LeftButton
toButton 2 = MiddleButton
toButton 3 = RightButton
toButton n = ExtraButton n

-- The numbers are checked against SDL_events.h when support/c is compiled.
decode : Ptr RawEvent -> IO Event
decode p = primIO (prim__type p) >>= \ty => case ty of
    0x100 => pure Quit
    0x202 => window (pure Shown)
    0x203 => window (pure Covered)
    0x204 => window (pure Exposed)
    0x205 => window (Moved <$> primIO (prim__windowData1 p) <*> primIO (prim__windowData2 p))
    0x206 => window (Resized <$> primIO (prim__windowData1 p) <*> primIO (prim__windowData2 p))
    0x207 => window (PixelSizeChanged <$> primIO (prim__windowData1 p) <*> primIO (prim__windowData2 p))
    0x20E => window (pure FocusGained)
    0x20F => window (pure FocusLost)
    0x210 => window (pure CloseRequested)
    0x300 => KeyDown <$> key
    0x301 => KeyUp <$> key
    0x303 => TextInput <$> primIO (prim__text p)
    0x400 => [| MouseMotion (primIO (prim__motionX p)) (primIO (prim__motionY p))
                            (primIO (prim__motionDX p)) (primIO (prim__motionDY p)) |]
    0x401 => [| MouseDown button (primIO (prim__buttonX p)) (primIO (prim__buttonY p))
                          (primIO (prim__buttonClicks p)) |]
    0x402 => [| MouseUp button (primIO (prim__buttonX p)) (primIO (prim__buttonY p)) |]
    0x403 => [| MouseWheel (primIO (prim__wheelX p)) (primIO (prim__wheelY p)) |]
    _ => pure (Other ty)
  where
    window : IO WindowChange -> IO Event
    window change = WindowEvent <$> primIO (prim__windowID p) <*> change

    button : IO MouseButton
    button = toButton <$> primIO (prim__button p)

    key : IO KeyEvent
    key = do
      code <- primIO (prim__keyScancode p)
      k <- primIO (prim__keyKey p)
      mods <- primIO (prim__keyMod p)
      again <- primIO (prim__keyRepeat p)
      pure (MkKeyEvent (toScancode code) k mods (again /= 0))

decodeAt : AnyPtr -> IO (Maybe Event)
decodeAt p = if prim__nullAnyPtr p /= 0
                then pure Nothing
                else Just <$> decode (prim__castPtr p)

-------------------------------------------------------------------------------
-- The queue

||| The next event, or `Nothing` when the queue is empty.
export
pollEvent : SDL windows (Maybe Event)
pollEvent = liftIO $ primIO prim__poll >>= decodeAt

||| Sleeps until there is an event, at most `timeout` milliseconds; a negative
||| timeout waits for ever. For a program that only redraws after input.
export
waitEvent : (timeout : Int32) -> SDL windows (Maybe Event)
waitEvent timeout = liftIO $ primIO (prim__wait timeout) >>= decodeAt

||| Feeds every event that is waiting to `f`, first to last.
export covering
foldEvents : (f : a -> Event -> SDL windows a) -> a -> SDL windows a
foldEvents f acc = do
  Just e <- pollEvent
    | Nothing => pure acc
  f acc e >>= foldEvents f

||| Queues a `Quit`. Any thread may.
export
pushQuit : HasIO io => io (Either SDLError ())
pushQuit = checked "SDL_PushEvent" (prim__push 0x100)

||| Queues a key press (or release), as if typed. Does not change `isKeyDown`.
export
pushKey : HasIO io => (down : Bool) -> Scancode -> (key : Bits32) -> io (Either SDLError ())
pushKey down s key = checked "SDL_PushEvent" (prim__pushKey (if down then 1 else 0) s.code key)

||| Whether the key is held down, as of the last event handled.
export
isKeyDown : Scancode -> SDL windows Bool
isKeyDown s = (/= 0) <$> primIO (prim__isDown s.code)
