||| Windows. Main thread only.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module System.SDL3.Window

import Data.Bits
import System.FFI
import System.SDL3.Core

%default total

-------------------------------------------------------------------------------
-- Raw FFI

data RawWindow : Type where [external]

%foreign "CExpr:(SDL_CreateWindow($1, $2, $3, $4)),libSDL3,SDL3/SDL.h"
prim__create : String -> Int32 -> Int32 -> Bits64 -> PrimIO AnyPtr

%foreign "CExpr:SDL_DestroyWindow($1),libSDL3,SDL3/SDL.h"
prim__destroy : Ptr RawWindow -> PrimIO ()

%foreign "CExpr:(SDL_GetWindowID($1)),libSDL3,SDL3/SDL.h"
prim__id : Ptr RawWindow -> PrimIO Bits32

%foreign "CExpr:(SDL_SetWindowTitle($1, $2)),libSDL3,SDL3/SDL.h"
prim__setTitle : Ptr RawWindow -> String -> PrimIO Bits8

%foreign "CExpr:(SDL_GetWindowTitle($1)),libSDL3,SDL3/SDL.h"
prim__title : Ptr RawWindow -> PrimIO String

%foreign "CExpr:(idris2rc2_sdl3_windowSize($1)),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__size : Ptr RawWindow -> PrimIO Int64

%foreign "CExpr:(idris2rc2_sdl3_windowPixelSize($1)),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__pixelSize : Ptr RawWindow -> PrimIO Int64

%foreign "CExpr:(SDL_StartTextInput($1)),libSDL3,SDL3/SDL.h"
prim__startTextInput : Ptr RawWindow -> PrimIO Bits8

%foreign "CExpr:(SDL_StopTextInput($1)),libSDL3,SDL3/SDL.h"
prim__stopTextInput : Ptr RawWindow -> PrimIO Bits8

-------------------------------------------------------------------------------
-- Windows

||| A window. Not to be used after `destroyWindow`.
export
record Window where
  constructor MkWindow
  ptr : Ptr RawWindow

||| The `SDL_Window *`, for calls this package does not cover.
export %inline
windowPtr : Window -> AnyPtr
windowPtr w = prim__forgetPtr w.ptr

public export
data WindowFlag = Fullscreen | OpenGL | Hidden | Borderless | Resizable
                | Minimized | Maximized | HighPixelDensity

flag : WindowFlag -> Bits64
flag Fullscreen       = 0x01
flag OpenGL           = 0x02
flag Hidden           = 0x08
flag Borderless       = 0x10
flag Resizable        = 0x20
flag Minimized        = 0x40
flag Maximized        = 0x80
flag HighPixelDensity = 0x2000

||| Opens a window with a client area of `width` by `height`.
export
createWindow : (title : String) -> (width, height : Int32) -> List WindowFlag
            -> IO (Either SDLError Window)
createWindow title width height flags = do
  p <- primIO (prim__create title width height (foldl (\acc, f => acc .|. flag f) 0 flags))
  if prim__nullAnyPtr p /= 0
     then Left <$> lastError "SDL_CreateWindow"
     else pure (Right (MkWindow (prim__castPtr p)))

export
destroyWindow : Window -> IO ()
destroyWindow w = primIO (prim__destroy w.ptr)

||| Runs `body` with a window that is destroyed afterwards.
export
withWindow : (title : String) -> (width, height : Int32) -> List WindowFlag
          -> (body : Window -> IO (Either SDLError a)) -> IO (Either SDLError a)
withWindow title width height flags body = do
  Right w <- createWindow title width height flags
    | Left e => pure (Left e)
  result <- body w
  destroyWindow w
  pure result

||| The number that events carry for this window.
export
windowID : Window -> IO Bits32
windowID w = primIO (prim__id w.ptr)

export
setWindowTitle : Window -> String -> IO (Either SDLError ())
setWindowTitle w title = checked "SDL_SetWindowTitle" (prim__setTitle w.ptr title)

export
windowTitle : Window -> IO String
windowTitle w = primIO (prim__title w.ptr)

sizeBy : String -> PrimIO Int64 -> IO (Either SDLError (Int32, Int32))
sizeBy operation act = do
  packed <- primIO act
  if packed < 0
     then Left <$> lastError operation
     else pure (Right (cast (packed `shiftR` 32), cast (packed .&. 0xFFFFFFFF)))

||| Width and height in window coordinates, what mouse events use.
export
windowSize : Window -> IO (Either SDLError (Int32, Int32))
windowSize w = sizeBy "SDL_GetWindowSize" (prim__size w.ptr)

||| Width and height in pixels, what `glViewport` wants. Differs from
||| `windowSize` on a high-density display.
export
windowPixelSize : Window -> IO (Either SDLError (Int32, Int32))
windowPixelSize w = sizeBy "SDL_GetWindowSizeInPixels" (prim__pixelSize w.ptr)

||| From here on typing into the window also gives `TextInput` events.
export
startTextInput : Window -> IO (Either SDLError ())
startTextInput w = checked "SDL_StartTextInput" (prim__startTextInput w.ptr)

export
stopTextInput : Window -> IO (Either SDLError ())
stopTextInput w = checked "SDL_StopTextInput" (prim__stopTextInput w.ptr)
