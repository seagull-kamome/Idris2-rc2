||| OpenGL: loading it, and the calls that need C memory (shader sources and
||| logs, uploads, reading pixels) as ordinary Idris functions.
|||
||| Everything else is called through `Graphics.GL.Raw.Core33` to `Core46`,
||| which hold the functions and constants of one version of the core profile
||| under their C names. Import the version the program asks its context for,
||| and a call to a newer function does not compile.
|||
||| All of it belongs to the thread the context is current on.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Graphics.GL

import public Data.Fin
import public Graphics.GL.Float32
import public System.FFI.C.Array
import Data.List
import Data.So
import Data.String.RC2
import Graphics.GL.Raw.Core33
import System.FFI

%default total

-------------------------------------------------------------------------------
-- Raw FFI

%foreign "CExpr:idris2rc2_gl_setLoader($1),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__setLoader : AnyPtr -> PrimIO ()

%foreign "CExpr:(idris2rc2_gl_lookup($1)),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__lookup : String -> PrimIO AnyPtr

%foreign "CExpr:({ int32_t v = 0; idris2rc2_gl_GetIntegerv($1, &v); v; }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__getInteger : Bits32 -> PrimIO Int32

%foreign "CExpr:({ const uint8_t *s = idris2rc2_gl_GetString($1); s ? (const char *)s : \"\"; }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__getString : Bits32 -> PrimIO String

%foreign "CExpr:({ const char *s = $2; idris2rc2_gl_ShaderSource($1, 1, &s, 0); }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__shaderSource : Bits32 -> String -> PrimIO ()

%foreign "CExpr:({ int32_t v = 0; idris2rc2_gl_GetShaderiv($1, $2, &v); v; }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__getShader : Bits32 -> Bits32 -> PrimIO Int32

%foreign "CExpr:({ int32_t v = 0; idris2rc2_gl_GetProgramiv($1, $2, &v); v; }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__getProgram : Bits32 -> Bits32 -> PrimIO Int32

%foreign "CExpr:({ uint32_t v = 0; idris2rc2_gl_GenBuffers(1, &v); v; }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__genBuffer : PrimIO Bits32
%foreign "CExpr:({ uint32_t v = $1; idris2rc2_gl_DeleteBuffers(1, &v); }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__deleteBuffer : Bits32 -> PrimIO ()

%foreign "CExpr:({ uint32_t v = 0; idris2rc2_gl_GenVertexArrays(1, &v); v; }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__genVertexArray : PrimIO Bits32
%foreign "CExpr:({ uint32_t v = $1; idris2rc2_gl_DeleteVertexArrays(1, &v); }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__deleteVertexArray : Bits32 -> PrimIO ()

%foreign "CExpr:(idris2rc2_gl_BufferData($1, $2, $3, $4)),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__bufferData : Bits32 -> Int -> GCAnyPtr -> Bits32 -> PrimIO ()

%foreign "CExpr:(idris2rc2_gl_VertexAttribPointer($1, $2, $3, $4, $5, (const void *)(intptr_t)$6)),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__vertexAttribPointer : Bits32 -> Int32 -> Bits32 -> Bits8 -> Int32 -> Int -> PrimIO ()

%foreign "CExpr:(idris2rc2_gl_ReadPixels($1, $2, $3, $4, 0x1908, 0x1401, $5)),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__readRGBA8 : Int32 -> Int32 -> Int32 -> Int32 -> GCPtr Bits8 -> PrimIO ()

%foreign "CExpr:(idris2rc2_gl_UniformMatrix4fv($1, 1, 0, $2)),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__uniformMatrix4 : Int32 -> GCPtr Float32 -> PrimIO ()

forgetGC : GCPtr a -> GCAnyPtr
forgetGC = believe_me

-------------------------------------------------------------------------------
-- Loading and errors

||| Makes OpenGL callable. `getProcAddress` is the lookup function of the
||| library that made the context: a `void (*(*)(const char *))(void)`, such as
||| what `System.SDL3.GL.getProcAddress` gives. The context must be current.
||| Gives the version of the context, or what is wrong when that is older than
||| `atLeast`.
|||
||| Every function looks itself up when it is first called and keeps the
||| address, so one process can use the contexts of one driver only.
export
load : (getProcAddress : AnyPtr) -> (atLeast : (Int32, Int32)) -> IO (Either String (Int32, Int32))
load getProcAddress atLeast = do
  primIO (prim__setLoader getProcAddress)
  found <- primIO (prim__lookup "glGetIntegerv")
  if prim__nullAnyPtr found /= 0
     then pure (Left "no OpenGL: glGetIntegerv was not found")
     else do
       got <- [| MkPair (primIO (prim__getInteger GL_MAJOR_VERSION))
                        (primIO (prim__getInteger GL_MINOR_VERSION)) |]
       pure (if got >= atLeast
                then Right got
                else Left "OpenGL \{showVersion atLeast} is needed, the context has \{showVersion got}")
  where
    showVersion : (Int32, Int32) -> String
    showVersion (major, minor) = "\{show major}.\{show minor}"

||| `glGetIntegerv` for a value that is a single number.
export
getInteger : (name : Bits32) -> IO Int32
getInteger name = primIO (prim__getInteger name)

||| `glGetString`: `GL_VENDOR`, `GL_RENDERER`, `GL_VERSION` and
||| `GL_SHADING_LANGUAGE_VERSION`.
export
getString : (name : Bits32) -> IO String
getString name = primIO (prim__getString name)

||| Every error recorded since the last call, oldest first.
export covering
takeErrors : IO (List Bits32)
takeErrors = do
  e <- glGetError
  if e == GL_NO_ERROR then pure [] else (e ::) <$> takeErrors

-------------------------------------------------------------------------------
-- Shaders

public export
data ShaderStage = VertexShader | FragmentShader | GeometryShader

public export
record Shader where
  constructor MkShader
  id : Bits32

public export
record Program where
  constructor MkProgram
  id : Bits32

stageEnum : ShaderStage -> Bits32
stageEnum VertexShader   = GL_VERTEX_SHADER
stageEnum FragmentShader = GL_FRAGMENT_SHADER
stageEnum GeometryShader = GL_GEOMETRY_SHADER

-- `len` counts the NUL that GL writes at the end.
readLog : (len : Int32) -> (Int32 -> AnyPtr -> IO ()) -> IO String
readLog len get =
  if len <= 1
     then pure ""
     else do
       buf <- malloc (cast len)
       get len buf
       s <- unsafeStringFromBytes buf (cast len - 1)
       free buf
       pure s

||| Compiles a shader, or gives the compiler's log.
export
compileShader : ShaderStage -> (source : String) -> IO (Either String Shader)
compileShader stage source = do
  s <- glCreateShader (stageEnum stage)
  primIO (prim__shaderSource s source)
  glCompileShader s
  0 <- primIO (prim__getShader s GL_COMPILE_STATUS)
    | _ => pure (Right (MkShader s))
  len <- primIO (prim__getShader s GL_INFO_LOG_LENGTH)
  message <- readLog len (\n, buf => glGetShaderInfoLog s n prim__getNullAnyPtr buf)
  glDeleteShader s
  pure (Left message)

export
deleteShader : Shader -> IO ()
deleteShader s = glDeleteShader s.id

||| Links shaders into a program, or gives the linker's log. The shaders may be
||| deleted afterwards.
export
linkProgram : List Shader -> IO (Either String Program)
linkProgram shaders = do
  p <- glCreateProgram
  traverse_ (\s => glAttachShader p s.id) shaders
  glLinkProgram p
  traverse_ (\s => glDetachShader p s.id) shaders
  0 <- primIO (prim__getProgram p GL_LINK_STATUS)
    | _ => pure (Right (MkProgram p))
  len <- primIO (prim__getProgram p GL_INFO_LOG_LENGTH)
  message <- readLog len (\n, buf => glGetProgramInfoLog p n prim__getNullAnyPtr buf)
  glDeleteProgram p
  pure (Left message)

||| `compileShader` for a vertex and a fragment shader, and `linkProgram`.
export
buildProgram : (vertex : String) -> (fragment : String) -> IO (Either String Program)
buildProgram vertex fragment = do
  Right v <- compileShader VertexShader vertex
    | Left e => pure (Left ("vertex shader: " ++ e))
  Right f <- compileShader FragmentShader fragment
    | Left e => deleteShader v *> pure (Left ("fragment shader: " ++ e))
  program <- linkProgram [v, f]
  deleteShader v
  deleteShader f
  pure program

export
useProgram : Program -> IO ()
useProgram p = glUseProgram p.id

export
deleteProgram : Program -> IO ()
deleteProgram p = glDeleteProgram p.id

||| Where a uniform is, or `Nothing` when the linked program has none of that
||| name (one that no shader reads is left out).
export
uniformLocation : Program -> String -> IO (Maybe Int32)
uniformLocation p name = do
  at <- glGetUniformLocation p.id name
  pure (if at < 0 then Nothing else Just at)

||| Sets a `mat4` of the program in use, from 16 numbers column by column.
export
uniformMatrix4 : (location : Int32) -> CArray 16 Float32 -> IO ()
uniformMatrix4 location m = primIO (prim__uniformMatrix4 location m.ptr)

-------------------------------------------------------------------------------
-- Buffers and vertex arrays

public export
record GLBuffer where
  constructor MkGLBuffer
  id : Bits32

public export
record VertexArray where
  constructor MkVertexArray
  id : Bits32

export
newBuffer : IO GLBuffer
newBuffer = MkGLBuffer <$> primIO prim__genBuffer

export
deleteBuffer : GLBuffer -> IO ()
deleteBuffer b = primIO (prim__deleteBuffer b.id)

export
newVertexArray : IO VertexArray
newVertexArray = MkVertexArray <$> primIO prim__genVertexArray

export
deleteVertexArray : VertexArray -> IO ()
deleteVertexArray v = primIO (prim__deleteVertexArray v.id)

||| Copies a whole array into the buffer bound to `target`. OpenGL has its own
||| copy when this returns, so the array may be reused or dropped.
export
bufferData : Sizeof a => (target : Bits32) -> CArray n a -> (usage : Bits32) -> IO ()
bufferData target xs usage =
  primIO (prim__bufferData target (cast xs.len * cast (sizeof a)) (forgetGC xs.ptr) usage)

||| `glVertexAttribPointer` into the bound `GL_ARRAY_BUFFER`: `offset` and
||| `stride` are in bytes.
export
vertexAttrib : (index : Bits32) -> (components : Int32) -> (type : Bits32)
            -> (stride : Int32) -> (offset : Int) -> IO ()
vertexAttrib index components type stride offset = do
  primIO (prim__vertexAttribPointer index components type GL_FALSE stride offset)
  glEnableVertexAttribArray index

-------------------------------------------------------------------------------
-- Pixels

||| Reads a rectangle of the drawn picture, bottom row first, four bytes (red,
||| green, blue, alpha) to a pixel. `Nothing` when it would not fit in a
||| `CArray` or a side is negative.
export
readRGBA8 : (x, y, width, height : Int32) -> IO (Maybe (n ** CArray n Bits8))
readRGBA8 x y width height =
  let n : Nat := cast width * cast height * 4 in
  case (width < 0 || height < 0, choose (natToInteger n * cast (sizeof Bits8) <= maxCArrayBytes)) of
    (False, Left fits) => do
      xs <- newCArray {ty = Bits8} n
      primIO (prim__readRGBA8 x y width height xs.ptr)
      pure (Just (n ** xs))
    _ => pure Nothing
