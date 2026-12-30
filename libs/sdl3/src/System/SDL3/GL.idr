||| OpenGL contexts for SDL windows. Main thread only.
|||
||| The OpenGL functions themselves are not here: hand `getProcAddress` to an
||| OpenGL binding, such as `Graphics.GL.load` of the package `opengl`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module System.SDL3.GL

import System.FFI
import System.SDL3.Core
import System.SDL3.Window

%default total

-------------------------------------------------------------------------------
-- Raw FFI

data RawContext : Type where [external]

%foreign "CExpr:(SDL_GL_SetAttribute((SDL_GLAttr)$1, $2)),libSDL3,SDL3/SDL.h"
prim__setAttribute : Int32 -> Int32 -> PrimIO Bits8

%foreign "CExpr:(idris2rc2_sdl3_glGetAttribute($1)),libidris2rc2_sdl3;libSDL3,idris2rc2_sdl3_util.h"
prim__getAttribute : Int32 -> PrimIO Int32

%foreign "CExpr:((void *)SDL_GL_CreateContext($1)),libSDL3,SDL3/SDL.h"
prim__createContext : AnyPtr -> PrimIO AnyPtr

%foreign "CExpr:(SDL_GL_DestroyContext($1)),libSDL3,SDL3/SDL.h"
prim__destroyContext : Ptr RawContext -> PrimIO Bits8

%foreign "CExpr:(SDL_GL_MakeCurrent($1, $2)),libSDL3,SDL3/SDL.h"
prim__makeCurrent : AnyPtr -> Ptr RawContext -> PrimIO Bits8

%foreign "CExpr:(SDL_GL_SwapWindow($1)),libSDL3,SDL3/SDL.h"
prim__swapWindow : AnyPtr -> PrimIO Bits8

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
-- Contexts

public export
data Profile = Core | Compatibility | ES

||| The context to ask for. The driver may give a newer version, and more
||| depth, stencil and sample bits.
public export
record GLConfig where
  constructor MkGLConfig
  version     : (Int32, Int32)
  profile     : Profile
  depthBits   : Int32
  stencilBits : Int32
  ||| Samples per pixel for anti-aliasing; 0 for none.
  samples     : Int32
  ||| Asks for a context that reports errors through `glGetDebugMessageLog`.
  debug       : Bool

||| OpenGL 3.3 core with a 24-bit depth buffer.
public export
defaultGLConfig : GLConfig
defaultGLConfig = MkGLConfig (3, 3) Core 24 0 0 False

||| An OpenGL context. Not to be used after `destroyGLContext`.
export
record GLContext where
  constructor MkGLContext
  ptr : Ptr RawContext

||| Sets what the next window made with the flag `OpenGL` and the next context
||| are to have. Call it before `createWindow`.
export
setGLConfig : GLConfig -> IO (Either SDLError ())
setGLConfig cfg = set
    [ (attrMajorVersion, fst cfg.version), (attrMinorVersion, snd cfg.version)
    , (attrProfileMask, case cfg.profile of { Core => 1; Compatibility => 2; ES => 4 })
    , (attrFlags, if cfg.debug then 1 else 0)
    , (attrDoubleBuffer, 1)
    , (attrDepthSize, cfg.depthBits), (attrStencilSize, cfg.stencilBits)
    , (attrMultisampleBuffers, if cfg.samples > 0 then 1 else 0)
    , (attrMultisampleSamples, cfg.samples) ]
  where
    set : List (Int32, Int32) -> IO (Either SDLError ())
    set [] = pure (Right ())
    set ((attr, value) :: rest) = do
      Right () <- checked "SDL_GL_SetAttribute" (prim__setAttribute attr value)
        | Left e => pure (Left e)
      set rest

||| Makes a context for the window and makes it current on this thread. The
||| window needs the flag `OpenGL`.
export
createGLContext : Window -> IO (Either SDLError GLContext)
createGLContext w = do
  p <- primIO (prim__createContext (windowPtr w))
  if prim__nullAnyPtr p /= 0
     then Left <$> lastError "SDL_GL_CreateContext"
     else pure (Right (MkGLContext (prim__castPtr p)))

||| Destroys the context. Do it before its window is destroyed.
export
destroyGLContext : GLContext -> IO ()
destroyGLContext c = ignore $ primIO (prim__destroyContext c.ptr)

||| Runs `body` with a window and its current OpenGL context, both destroyed
||| afterwards. The flag `OpenGL` is added.
export
withGLWindow : GLConfig -> (title : String) -> (width, height : Int32) -> List WindowFlag
            -> (body : Window -> GLContext -> IO (Either SDLError a)) -> IO (Either SDLError a)
withGLWindow cfg title width height flags body = do
  Right () <- setGLConfig cfg
    | Left e => pure (Left e)
  withWindow title width height (OpenGL :: flags) $ \w => do
    Right c <- createGLContext w
      | Left e => pure (Left e)
    result <- body w c
    destroyGLContext c
    pure result

||| Makes the context the one that GL calls on this thread draw with, into the
||| window.
export
makeCurrent : Window -> GLContext -> IO (Either SDLError ())
makeCurrent w c = checked "SDL_GL_MakeCurrent" (prim__makeCurrent (windowPtr w) c.ptr)

||| Shows what has been drawn.
export
swapWindow : Window -> IO (Either SDLError ())
swapWindow w = checked "SDL_GL_SwapWindow" (prim__swapWindow (windowPtr w))

public export
data SwapInterval = Immediate | VSync | AdaptiveVSync

||| Whether `swapWindow` waits for the display. Fails where the driver has no
||| such mode; `AdaptiveVSync` often does.
export
setSwapInterval : SwapInterval -> IO (Either SDLError ())
setSwapInterval i = checked "SDL_GL_SetSwapInterval" $ prim__setSwapInterval $ case i of
  Immediate => 0
  VSync => 1
  AdaptiveVSync => -1

||| Bits of the depth buffer the current context really has.
export
currentDepthBits : IO Int32
currentDepthBits = primIO (prim__getAttribute attrDepthSize)

||| The address of SDL's function that looks up OpenGL functions: a
||| `void (*(*)(const char *))(void)`. Use it while a context is current.
export
getProcAddress : IO AnyPtr
getProcAddress = primIO prim__getProcAddress
