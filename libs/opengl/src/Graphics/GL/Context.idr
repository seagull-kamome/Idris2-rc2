||| Where OpenGL calls may be made: `GL v`, the programs for a context of
||| version `v`.
|||
||| A `GL` program is not an `IO` program and does nothing until the window
||| library runs it, which it does with a context current on the calling
||| thread (`System.SDL3.Window.runGL`). So a call without a context, or one
||| the context is too old for, does not compile.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Graphics.GL.Context

import public Data.So
import System.FFI

%default total

-------------------------------------------------------------------------------
-- Raw FFI

%foreign "CExpr:idris2rc2_gl_setLoader($1),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__setLoader : AnyPtr -> PrimIO ()

%foreign "CExpr:(idris2rc2_gl_contextVersion()),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__contextVersion : PrimIO Int32

-------------------------------------------------------------------------------
-- Versions

||| The versions of the core profile that a program can ask for.
public export
data Version = V3_3 | V4_0 | V4_1 | V4_2 | V4_3 | V4_4 | V4_5 | V4_6

||| Ten times the major version plus the minor.
public export
versionNumber : Version -> Int32
versionNumber V3_3 = 33
versionNumber V4_0 = 40
versionNumber V4_1 = 41
versionNumber V4_2 = 42
versionNumber V4_3 = 43
versionNumber V4_4 = 44
versionNumber V4_5 = 45
versionNumber V4_6 = 46

||| Whether a context of the first version has what came with the second.
public export
atLeast : (context, needed : Version) -> Bool
atLeast context needed = versionNumber context >= versionNumber needed

-------------------------------------------------------------------------------
-- Programs

||| A program that calls OpenGL, for a context of version `context` or newer.
export
record GL (0 context : Version) (a : Type) where
  constructor MkGL
  action : IO a

export %inline
Functor (GL v) where
  map f p = MkGL (map f p.action)

export %inline
Applicative (GL v) where
  pure x = MkGL (pure x)
  f <*> p = MkGL (f.action <*> p.action)

export %inline
Monad (GL v) where
  p >>= f = MkGL (p.action >>= \x => (f x).action)

export %inline
HasIO (GL v) where
  liftIO act = MkGL act

-------------------------------------------------------------------------------
-- For window libraries

||| Makes OpenGL callable. For the library that made the context, which must be
||| current; `getProcAddress` is its lookup function, a
||| `void (*(*)(const char *))(void)` such as `SDL_GL_GetProcAddress`. Fails
||| when the context is older than `version`.
|||
||| Every function looks itself up when it is first called and keeps the
||| address, so one process can use the contexts of one driver only.
export
load : (version : Version) -> (getProcAddress : AnyPtr) -> IO (Either String ())
load version getProcAddress = do
  primIO (prim__setLoader getProcAddress)
  got <- primIO prim__contextVersion
  pure $ if got == 0
            then Left "no OpenGL: glGetIntegerv was not found"
            else if got >= versionNumber version
              then Right ()
              else Left "OpenGL \{shown (versionNumber version)} is needed, the context has \{shown got}"
  where
    shown : Int32 -> String
    shown n = "\{show (n `div` 10)}.\{show (n `mod` 10)}"

||| Runs a program. For a window library, which has to make sure that a context
||| for which `load` has succeeded with this version is current on the calling
||| thread, and stays so until the program is done.
export %inline
unsafeRunGL : GL v a -> IO a
unsafeRunGL p = p.action
