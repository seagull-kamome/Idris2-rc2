||| Starting SDL, windows, and OpenGL in them.
|||
||| `SDL windows` are the programs that run while these windows are open. There
||| is no window value: a call works on the innermost window, `withWindow` opens
||| one around the program that needs it, and nothing else can. So a window
||| cannot be used too early or too late, be forgotten, or end up on another
||| thread. See doc/sdl3.md, "Lifetimes".
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module System.SDL3.Window

import public Graphics.GL.Context
import Data.Bits
import System.FFI
import System.SDL3.Core

%default total

-------------------------------------------------------------------------------
-- Raw FFI

data RawWindow : Type where [external]

%foreign "CExpr:(idris2rc2_sdl3_start()),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__start : PrimIO Bits8

%foreign "CExpr:idris2rc2_sdl3_stop(),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__stop : PrimIO ()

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

%foreign "CExpr:(SDL_GL_ResetAttributes()),libSDL3,SDL3/SDL.h"
prim__resetAttributes : PrimIO ()

%foreign "CExpr:(SDL_GL_SetAttribute((SDL_GLAttr)$1, $2)),libSDL3,SDL3/SDL.h"
prim__setAttribute : Int32 -> Int32 -> PrimIO Bits8

%foreign "CExpr:(idris2rc2_sdl3_glGetAttribute($1)),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__getAttribute : Int32 -> PrimIO Int32

%foreign "CExpr:((void *)SDL_GL_CreateContext($1)),libSDL3,SDL3/SDL.h"
prim__createContext : Ptr RawWindow -> PrimIO AnyPtr

%foreign "CExpr:(SDL_GL_DestroyContext($1)),libSDL3,SDL3/SDL.h"
prim__destroyContext : AnyPtr -> PrimIO Bits8

%foreign "CExpr:(idris2rc2_sdl3_makeCurrent($1, $2)),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__makeCurrent : Ptr RawWindow -> AnyPtr -> PrimIO ()

%foreign "CExpr:(SDL_GL_SwapWindow($1)),libSDL3,SDL3/SDL.h"
prim__swapWindow : Ptr RawWindow -> PrimIO Bits8

%foreign "CExpr:(SDL_GL_SetSwapInterval($1)),libSDL3,SDL3/SDL.h"
prim__setSwapInterval : Int32 -> PrimIO Bits8

%foreign "CExpr:((void *)SDL_GL_GetProcAddress),libSDL3,SDL3/SDL.h"
prim__getProcAddress : PrimIO AnyPtr

%foreign "CExpr:(SDL_GL_DOUBLEBUFFER),libSDL3,SDL3/SDL.h"
attrDoubleBuffer : Int32
%foreign "CExpr:(SDL_GL_DEPTH_SIZE),libSDL3,SDL3/SDL.h"
attrDepthSize : Int32
%foreign "CExpr:(SDL_GL_STENCIL_SIZE),libSDL3,SDL3/SDL.h"
attrStencilSize : Int32
%foreign "CExpr:(SDL_GL_MULTISAMPLEBUFFERS),libSDL3,SDL3/SDL.h"
attrMultisampleBuffers : Int32
%foreign "CExpr:(SDL_GL_MULTISAMPLESAMPLES),libSDL3,SDL3/SDL.h"
attrMultisampleSamples : Int32
%foreign "CExpr:(SDL_GL_CONTEXT_MAJOR_VERSION),libSDL3,SDL3/SDL.h"
attrMajorVersion : Int32
%foreign "CExpr:(SDL_GL_CONTEXT_MINOR_VERSION),libSDL3,SDL3/SDL.h"
attrMinorVersion : Int32
%foreign "CExpr:(SDL_GL_CONTEXT_FLAGS),libSDL3,SDL3/SDL.h"
attrFlags : Int32
%foreign "CExpr:(SDL_GL_CONTEXT_PROFILE_MASK),libSDL3,SDL3/SDL.h"
attrProfileMask : Int32

-------------------------------------------------------------------------------
-- Programs

||| What a window can show: `OpenGL v` has a context of version `v` or newer.
public export
data WindowKind = Plain | OpenGL Version

-- The open windows, innermost first.
data Open : List WindowKind -> Type where
  Nil  : Open []
  -- The context is NULL when there is none.
  (::) : (Ptr RawWindow, AnyPtr) -> Open windows -> Open (kind :: windows)

||| A program that runs on the main thread, with SDL started and windows of
||| these kinds open, innermost first.
export
record SDL (0 windows : List WindowKind) (a : Type) where
  constructor MkSDL
  action : Open windows -> IO a

export %inline
Functor (SDL ws) where
  map f p = MkSDL $ \ws => map f (p.action ws)

export %inline
Applicative (SDL ws) where
  pure x = MkSDL $ \_ => pure x
  f <*> p = MkSDL $ \ws => f.action ws <*> p.action ws

export %inline
Monad (SDL ws) where
  p >>= f = MkSDL $ \ws => p.action ws >>= \x => (f x).action ws

export %inline
HasIO (SDL ws) where
  liftIO act = MkSDL $ \_ => act

||| Starts SDL, runs `program` and stops SDL. For the program's own first
||| thread; fails on another.
export
withSDL : (program : SDL [] (Either SDLError a)) -> IO (Either SDLError a)
withSDL program = do
  Right () <- checked "SDL_Init" prim__start
    | Left e => pure (Left e)
  result <- program.action []
  primIO prim__stop
  pure result

||| Runs a program on the windows around the innermost one.
export
outer : SDL windows a -> SDL (kind :: windows) a
outer p = MkSDL $ \(_ :: ws) => p.action ws

-------------------------------------------------------------------------------
-- Windows

||| Runs `f` on the innermost window's `SDL_Window *`, for calls this package
||| does not cover. The pointer must not outlive `f`.
export
withWindowPtr : (f : AnyPtr -> IO a) -> SDL (kind :: windows) a
withWindowPtr f = MkSDL $ \((w, _) :: _) => f (prim__forgetPtr w)

here : (Ptr RawWindow -> IO a) -> SDL (kind :: windows) a
here f = MkSDL $ \((w, _) :: _) => f w

public export
data WindowFlag = Fullscreen | Hidden | Borderless | Resizable
                | Minimized | Maximized | HighPixelDensity

flag : WindowFlag -> Bits64
flag Fullscreen       = 0x01
flag Hidden           = 0x08
flag Borderless       = 0x10
flag Resizable        = 0x20
flag Minimized        = 0x40
flag Maximized        = 0x80
flag HighPixelDensity = 0x2000

-- Opens a window with `flags` and `more` around `body`.
withRaw : String -> (width, height : Int32) -> (flags : Bits64) -> List WindowFlag
       -> (body : Ptr RawWindow -> IO (Either SDLError a)) -> IO (Either SDLError a)
withRaw title width height flags more body = do
  p <- primIO (prim__create title width height (foldl (\acc, f => acc .|. flag f) flags more))
  if prim__nullAnyPtr p /= 0
     then Left <$> lastError "SDL_CreateWindow"
     else do
       let w = prim__castPtr p
       result <- body w
       primIO (prim__destroy w)
       pure result

||| Opens a window with a client area of `width` by `height`, runs `program`
||| in it and destroys it.
export
withWindow : (title : String) -> (width, height : Int32) -> List WindowFlag
          -> (program : SDL (Plain :: windows) (Either SDLError a))
          -> SDL windows (Either SDLError a)
withWindow title width height flags program = MkSDL $ \ws =>
  withRaw title width height 0 flags $ \w => program.action ((w, prim__getNullAnyPtr) :: ws)

||| The number that events carry for this window.
export
windowID : SDL (kind :: windows) Bits32
windowID = here $ \w => primIO (prim__id w)

export
setWindowTitle : String -> SDL (kind :: windows) (Either SDLError ())
setWindowTitle title = here $ \w => checked "SDL_SetWindowTitle" (prim__setTitle w title)

export
windowTitle : SDL (kind :: windows) String
windowTitle = here $ \w => primIO (prim__title w)

sizeBy : String -> PrimIO Int64 -> IO (Either SDLError (Int32, Int32))
sizeBy operation act = do
  packed <- primIO act
  if packed < 0
     then Left <$> lastError operation
     else pure (Right (cast (packed `shiftR` 32), cast (packed .&. 0xFFFFFFFF)))

||| Width and height in window coordinates, what mouse events use.
export
windowSize : SDL (kind :: windows) (Either SDLError (Int32, Int32))
windowSize = here $ \w => sizeBy "SDL_GetWindowSize" (prim__size w)

||| Width and height in pixels, what `glViewport` wants. Differs from
||| `windowSize` on a high-density display.
export
windowPixelSize : SDL (kind :: windows) (Either SDLError (Int32, Int32))
windowPixelSize = here $ \w => sizeBy "SDL_GetWindowSizeInPixels" (prim__pixelSize w)

||| From here on typing into the window also gives `TextInput` events.
export
startTextInput : SDL (kind :: windows) (Either SDLError ())
startTextInput = here $ \w => checked "SDL_StartTextInput" (prim__startTextInput w)

export
stopTextInput : SDL (kind :: windows) (Either SDLError ())
stopTextInput = here $ \w => checked "SDL_StopTextInput" (prim__stopTextInput w)

-------------------------------------------------------------------------------
-- OpenGL

||| The core profile context to ask for. The driver may give a newer version,
||| and more depth, stencil and sample bits.
public export
record GLConfig where
  constructor MkGLConfig
  version     : Version
  depthBits   : Bits8
  stencilBits : Bits8
  ||| Samples per pixel for anti-aliasing; 0 for none.
  samples     : Bits8
  ||| Asks for a context that reports errors through `glGetDebugMessageLog`.
  debug       : Bool

||| OpenGL 3.3 with a 24-bit depth buffer.
public export
defaultGLConfig : GLConfig
defaultGLConfig = MkGLConfig V3_3 24 0 0 False

-- For the next window and the next context.
setGLConfig : GLConfig -> IO (Either SDLError ())
setGLConfig cfg = primIO prim__resetAttributes *> set
    [ (attrMajorVersion, versionNumber cfg.version `div` 10)
    , (attrMinorVersion, versionNumber cfg.version `mod` 10)
    , (attrProfileMask, 1)
    , (attrFlags, if cfg.debug then 1 else 0)
    , (attrDoubleBuffer, 1)
    , (attrDepthSize, cast cfg.depthBits), (attrStencilSize, cast cfg.stencilBits)
    , (attrMultisampleBuffers, if cfg.samples > 0 then 1 else 0)
    , (attrMultisampleSamples, cast cfg.samples) ]
  where
    set : List (Int32, Int32) -> IO (Either SDLError ())
    set [] = pure (Right ())
    set ((attr, value) :: rest) = do
      Right () <- checked "SDL_GL_SetAttribute" (prim__setAttribute attr value)
        | Left e => pure (Left e)
      set rest

||| `withWindow` for a window with an OpenGL context.
export
withGLWindow : (config : GLConfig) -> (title : String) -> (width, height : Int32) -> List WindowFlag
            -> (program : SDL (OpenGL config.version :: windows) (Either SDLError a))
            -> SDL windows (Either SDLError a)
withGLWindow config title width height flags program = MkSDL $ \ws => do
  Right () <- setGLConfig config
    | Left e => pure (Left e)
  withRaw title width height 0x02 flags $ \w => do
    c <- primIO (prim__createContext w)
    if prim__nullAnyPtr c /= 0
       then Left <$> lastError "SDL_GL_CreateContext"
       else do
         loaded <- load config.version !(primIO prim__getProcAddress)
         result <- case loaded of
           Right () => program.action ((w, c) :: ws)
           Left e => pure (Left (MkSDLError "Graphics.GL.Context.load" e))
         ignore $ primIO (prim__destroyContext c)
         pure result

inContext : (Ptr RawWindow -> IO a) -> SDL (OpenGL v :: windows) a
inContext f = MkSDL $ \((w, c) :: _) => primIO (prim__makeCurrent w c) *> f w

||| Runs an OpenGL program in the innermost window's context. Ends the whole
||| process with a message in the case that the driver refuses the context.
export
runGL : GL v a -> SDL (OpenGL v :: windows) a
runGL program = inContext $ \_ => unsafeRunGL program

||| Shows what has been drawn.
export
swapWindow : SDL (OpenGL v :: windows) (Either SDLError ())
swapWindow = inContext $ \w => checked "SDL_GL_SwapWindow" (prim__swapWindow w)

public export
data SwapInterval = Immediate | VSync | AdaptiveVSync

||| Whether `swapWindow` waits for the display. Fails where the driver has no
||| such mode; `AdaptiveVSync` often does.
export
setSwapInterval : SwapInterval -> SDL (OpenGL v :: windows) (Either SDLError ())
setSwapInterval interval = inContext $ \_ => checked "SDL_GL_SetSwapInterval" $
  prim__setSwapInterval $ case interval of
    Immediate => 0
    VSync => 1
    AdaptiveVSync => -1

||| Bits of the depth buffer that the window really has.
export
currentDepthBits : SDL (OpenGL v :: windows) Int32
currentDepthBits = inContext $ \_ => primIO (prim__getAttribute attrDepthSize)
