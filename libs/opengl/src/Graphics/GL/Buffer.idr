||| Buffers and vertex arrays by hand, for what `Mesh` does not do: other
||| types than floats, instancing, data that changes.
|||
||| Nothing checks that a draw stays inside such a buffer: it goes through
||| `glDrawArrays` and `glDrawElements` of `Graphics.GL.Raw`, and reading past
||| the end is undefined.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Graphics.GL.Buffer

import Graphics.GL.Raw
import System.FFI
import System.FFI.C.Array

%default total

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

forgetGC : GCPtr a -> GCAnyPtr
forgetGC = believe_me

public export
record GLBuffer where
  constructor MkGLBuffer
  id : Bits32

public export
record VertexArray where
  constructor MkVertexArray
  id : Bits32

export
newBuffer : GL v GLBuffer
newBuffer = MkGLBuffer <$> primIO prim__genBuffer

export
deleteBuffer : GLBuffer -> GL v ()
deleteBuffer b = primIO (prim__deleteBuffer b.id)

export
newVertexArray : GL v VertexArray
newVertexArray = MkVertexArray <$> primIO prim__genVertexArray

export
deleteVertexArray : VertexArray -> GL v ()
deleteVertexArray v = primIO (prim__deleteVertexArray v.id)

||| Copies a whole array into the buffer bound to `target`. OpenGL has its own
||| copy when this returns, so the array may be reused or dropped.
export
bufferData : Sizeof a => (target : Bits32) -> CArray n a -> (usage : Bits32) -> GL v ()
bufferData target xs usage =
  primIO (prim__bufferData target (cast xs.len * cast (sizeof a)) (forgetGC xs.ptr) usage)

||| `glVertexAttribPointer` into the bound `GL_ARRAY_BUFFER`: `offset` and
||| `stride` are in bytes.
export
vertexAttrib : (index : Bits32) -> (components : Int32) -> (type : Bits32)
            -> (stride : Int32) -> (offset : Int) -> GL v ()
vertexAttrib index components type stride offset = do
  primIO (prim__vertexAttribPointer index components type GL_FALSE stride offset)
  glEnableVertexAttribArray index
