||| OpenGL, with what the types can check checked: shaders, uniforms and
||| vertices as Idris functions instead of numbers and pointers.
|||
||| What is not here is called through `Graphics.GL.Raw`, which holds the
||| functions and constants of the core profile under their C names.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Graphics.GL

import public Data.Fin
import public Graphics.GL.Context
import public Graphics.GL.Float32
import public System.FFI.C.Array
import Data.IORef
import Data.List
import Data.String.RC2
import Graphics.GL.Buffer
import Graphics.GL.Raw
import System.FFI

%default total

-------------------------------------------------------------------------------
-- Raw FFI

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

%foreign "CExpr:(idris2rc2_gl_activeInput($1, $2)),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__activeInput : Bits32 -> Bits32 -> PrimIO Int64

%foreign "CExpr:(idris2rc2_gl_uniformType($1, $2)),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__uniformType : Bits32 -> String -> PrimIO Bits32

%foreign "CExpr:(idris2rc2_gl_UniformMatrix4fv($1, 1, 0, $2)),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__uniformMatrix4 : Int32 -> GCPtr Float32 -> PrimIO ()

%foreign "CExpr:({ int64_t v = 0; idris2rc2_gl_GetBufferParameteri64v($1, 0x8764, &v); v; }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__bufferSize : Bits32 -> PrimIO Int64

%foreign "CExpr:(idris2rc2_gl_DrawElements($1, $2, 0x1405, (const void *)(uintptr_t)$3)),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__drawElements : Bits32 -> Int32 -> Bits64 -> PrimIO ()

%foreign "CExpr:(idris2rc2_gl_readRGBA8($1, $2, $3, $4, $5)),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__readRGBA8 : Int32 -> Int32 -> Int32 -> Int32 -> GCPtr Bits8 -> PrimIO ()

-------------------------------------------------------------------------------
-- State and errors

||| The names for which OpenGL is known to write a single number. Others, such
||| as `GL_VIEWPORT`, write several.
public export
singleIntegers : List Bits32
singleIntegers =
  [ GL_ACTIVE_TEXTURE, GL_ARRAY_BUFFER_BINDING, GL_CONTEXT_FLAGS
  , GL_CURRENT_PROGRAM, GL_DRAW_FRAMEBUFFER_BINDING, GL_MAJOR_VERSION
  , GL_MAX_3D_TEXTURE_SIZE, GL_MAX_ARRAY_TEXTURE_LAYERS
  , GL_MAX_COLOR_ATTACHMENTS, GL_MAX_COMBINED_TEXTURE_IMAGE_UNITS
  , GL_MAX_CUBE_MAP_TEXTURE_SIZE, GL_MAX_DRAW_BUFFERS
  , GL_MAX_FRAGMENT_UNIFORM_COMPONENTS, GL_MAX_RENDERBUFFER_SIZE
  , GL_MAX_SAMPLES, GL_MAX_TEXTURE_IMAGE_UNITS, GL_MAX_TEXTURE_SIZE
  , GL_MAX_UNIFORM_BLOCK_SIZE, GL_MAX_UNIFORM_BUFFER_BINDINGS
  , GL_MAX_VERTEX_ATTRIBS, GL_MAX_VERTEX_UNIFORM_COMPONENTS
  , GL_MINOR_VERSION, GL_NUM_EXTENSIONS, GL_READ_FRAMEBUFFER_BINDING
  , GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT, GL_VERTEX_ARRAY_BINDING ]

public export
isSingleInteger : (name : Bits32) -> Bool
isSingleInteger name = name `elem` singleIntegers

||| `glGetIntegerv` for one of the `singleIntegers`.
export
getInteger : (name : Bits32) -> {auto 0 single : So (isSingleInteger name)} -> GL v Int32
getInteger name = primIO (prim__getInteger name)

||| `glGetString`: `GL_VENDOR`, `GL_RENDERER`, `GL_VERSION` and
||| `GL_SHADING_LANGUAGE_VERSION`.
export
getString : (name : Bits32) -> GL v String
getString name = primIO (prim__getString name)

||| Every error recorded since the last call, oldest first.
export covering
takeErrors : GL v (List Bits32)
takeErrors = do
  e <- glGetError
  if e == GL_NO_ERROR then pure [] else (e ::) <$> takeErrors

-------------------------------------------------------------------------------
-- Types of the shading language

||| The types that a vertex can carry and a uniform can have.
public export
data GLSLType = Float | Vec2 | Vec3 | Vec4 | Mat4

||| How many vertex attributes a value takes, and how many numbers each has.
public export
shape : GLSLType -> (Nat, Nat)
shape Float = (1, 1)
shape Vec2  = (1, 2)
shape Vec3  = (1, 3)
shape Vec4  = (1, 4)
shape Mat4  = (4, 4)

typeEnum : GLSLType -> Bits32
typeEnum Float = GL_FLOAT
typeEnum Vec2  = GL_FLOAT_VEC2
typeEnum Vec3  = GL_FLOAT_VEC3
typeEnum Vec4  = GL_FLOAT_VEC4
typeEnum Mat4  = GL_FLOAT_MAT4

typeName : Bits32 -> String
typeName ty = maybe "another type" snd $ find ((== ty) . fst)
  [ (GL_FLOAT, "float"), (GL_FLOAT_VEC2, "vec2"), (GL_FLOAT_VEC3, "vec3")
  , (GL_FLOAT_VEC4, "vec4"), (GL_FLOAT_MAT4, "mat4"), (GL_INT, "int")
  , (GL_SAMPLER_2D, "sampler2D") ]

||| What each vertex carries: the vertex shader's inputs, from location 0 up.
||| A `Mat4` takes four locations.
public export
Layout : Type
Layout = List GLSLType

||| Numbers in one vertex.
public export
floats : Layout -> Nat
floats [] = 0
floats (ty :: rest) = fst (shape ty) * snd (shape ty) + floats rest

||| Locations that a vertex takes.
public export
locations : Layout -> Nat
locations [] = 0
locations (ty :: rest) = fst (shape ty) + locations rest

-------------------------------------------------------------------------------
-- Shaders

public export
data ShaderStage = VertexShader | FragmentShader | GeometryShader

export
record Shader (stage : ShaderStage) where
  constructor MkShader
  id : Bits32

||| A linked program whose vertex shader reads vertices of this layout.
export
record Program (layout : Layout) where
  constructor MkProgram
  id : Bits32

||| The program's number, for `Graphics.GL.Raw`.
export %inline
programId : Program layout -> Bits32
programId p = p.id

stageEnum : ShaderStage -> Bits32
stageEnum VertexShader   = GL_VERTEX_SHADER
stageEnum FragmentShader = GL_FRAGMENT_SHADER
stageEnum GeometryShader = GL_GEOMETRY_SHADER

-- `len` counts the NUL that GL writes at the end.
readLog : (len : Int32) -> (Int32 -> AnyPtr -> GL v ()) -> GL v String
readLog len get =
  if len <= 1
     then pure ""
     else do
       buf <- malloc (cast len)
       get len buf
       s <- liftIO $ unsafeStringFromBytes buf (cast len - 1)
       free buf
       pure s

||| Compiles a shader, or gives the compiler's log.
export
compileShader : (stage : ShaderStage) -> (source : String) -> GL v (Either String (Shader stage))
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
deleteShader : Shader stage -> GL v ()
deleteShader s = glDeleteShader s.id

-- What the vertex shader reads that the layout does not have.
mismatch : Layout -> (program : Bits32) -> GL v (Maybe String)
mismatch layout program = do
    count <- primIO (prim__getProgram program GL_ACTIVE_ATTRIBUTES)
    check (integerToNat (cast count))
  where
    at : (location : Int32) -> Layout -> Maybe GLSLType
    at _ [] = Nothing
    at 0 (ty :: _) = Just ty
    at n (ty :: rest) = at (n - cast (fst (shape ty))) rest

    check : Nat -> GL v (Maybe String)
    check Z = pure Nothing
    check (S i) = do
      input <- primIO (prim__activeInput program (cast i))
      let location : Int32 = cast (input `div` 0x100000000)
          type : Bits32 = cast input
          given = maybe "nothing" (typeName . typeEnum) (at location layout)
      if location < 0 || (typeEnum <$> at location layout) == Just type
         then check i
         else pure (Just "the vertex shader reads \{typeName type} at location \{show location}, the layout has \{given}")

||| Links shaders into a program, or gives the linker's log. Also fails when
||| the vertex shader reads something at a location where `layout` has nothing
||| or another type. The shaders may be deleted afterwards.
export
linkProgram : (layout : Layout) -> Shader VertexShader -> Shader FragmentShader
           -> {default Nothing geometry : Maybe (Shader GeometryShader)}
           -> GL v (Either String (Program layout))
linkProgram layout vertex fragment = do
    p <- glCreateProgram
    traverse_ (glAttachShader p) ids
    glLinkProgram p
    traverse_ (glDetachShader p) ids
    failure <- problem p
    case failure of
      Nothing => pure (Right (MkProgram p))
      Just message => glDeleteProgram p *> pure (Left message)
  where
    ids : List Bits32
    ids = vertex.id :: fragment.id :: toList (map (.id) geometry)

    problem : Bits32 -> GL v (Maybe String)
    problem p = do
      0 <- primIO (prim__getProgram p GL_LINK_STATUS)
        | _ => mismatch layout p
      len <- primIO (prim__getProgram p GL_INFO_LOG_LENGTH)
      Just <$> readLog len (\n, buf => glGetProgramInfoLog p n prim__getNullAnyPtr buf)

||| `compileShader` for a vertex and a fragment shader, and `linkProgram`.
export
buildProgram : (layout : Layout) -> (vertex : String) -> (fragment : String)
            -> GL v (Either String (Program layout))
buildProgram layout vertex fragment = do
  Right v <- compileShader VertexShader vertex
    | Left e => pure (Left ("vertex shader: " ++ e))
  Right f <- compileShader FragmentShader fragment
    | Left e => deleteShader v *> pure (Left ("fragment shader: " ++ e))
  program <- linkProgram layout v f
  deleteShader v
  deleteShader f
  pure program

||| For a draw through `Graphics.GL.Raw`; `draw` does it itself.
export
useProgram : Program layout -> GL v ()
useProgram p = glUseProgram p.id

export
deleteProgram : Program layout -> GL v ()
deleteProgram p = glDeleteProgram p.id

-------------------------------------------------------------------------------
-- Uniforms

||| A uniform of one program, of this type.
export
record Uniform (type : GLSLType) where
  constructor MkUniform
  program  : Bits32
  location : Int32

||| Finds a uniform by its name in the shaders. Fails when the program has none
||| of that name, which is also so for one that no shader reads, or when it is
||| of another type.
export
uniform : (type : GLSLType) -> Program layout -> (name : String) -> GL v (Either String (Uniform type))
uniform type p name = do
  got <- primIO (prim__uniformType p.id name)
  if got == 0
     then pure (Left "the program has no uniform \{name}")
     else if got == typeEnum type
       then Right . MkUniform p.id <$> glGetUniformLocation p.id name
       else pure (Left "the uniform \{name} is \{typeName got}, not \{typeName (typeEnum type)}")

||| What a uniform of a type is set from. A matrix is 16 numbers, column by
||| column.
public export
0 Value : GLSLType -> Type
Value Float = Double
Value Vec2  = (Double, Double)
Value Vec3  = (Double, Double, Double)
Value Vec4  = (Double, Double, Double, Double)
Value Mat4  = CArray 16 Float32

||| Sets the uniform, for every later draw with its program.
export
setUniform : {type : GLSLType} -> Uniform type -> Value type -> GL v ()
setUniform u value = glUseProgram u.program *> set type value
  where
    set : (ty : GLSLType) -> Value ty -> GL v ()
    set Float x            = glUniform1f u.location x
    set Vec2  (x, y)       = glUniform2f u.location x y
    set Vec3  (x, y, z)    = glUniform3f u.location x y z
    set Vec4  (x, y, z, w) = glUniform4f u.location x y z w
    set Mat4  m            = primIO (prim__uniformMatrix4 u.location m.ptr)

-------------------------------------------------------------------------------
-- Meshes

||| Vertices of this layout that OpenGL keeps, of which a draw uses `n` in order.
export
record Mesh (layout : Layout) (n : Nat) where
  constructor MkMesh
  vertexArray : VertexArray
  vertices, indices : GLBuffer
  indexed : Bool
  ||| `n`, 0 when OpenGL had no memory for it, and `Nothing` once the mesh is
  ||| deleted: OpenGL hands its numbers out again, so they may by then belong
  ||| to a mesh with fewer vertices.
  size : IORef (Maybe Int32)

-- Fills the buffer bound to `target`; whether OpenGL had the memory.
fill : Sizeof a => (target : Bits32) -> CArray n a -> GL v Bool
fill {a} target xs = do
  bufferData target xs GL_STATIC_DRAW
  size <- primIO (prim__bufferSize target)
  pure (size == cast (length xs) * cast (sizeof a))

-- Leaves the vertex array bound, for the indices.
upload : (layout : Layout) -> CArray size Float32 -> GL v (VertexArray, GLBuffer, Bool)
upload layout vertices = do
    array <- newVertexArray
    buffer <- newBuffer
    glBindVertexArray array.id
    glBindBuffer GL_ARRAY_BUFFER buffer.id
    ok <- fill GL_ARRAY_BUFFER vertices
    attributes 0 0 (map shape layout)
    glBindBuffer GL_ARRAY_BUFFER 0
    pure (array, buffer, ok)
  where
    attributes : (location : Bits32) -> (offset : Int) -> List (Nat, Nat) -> GL v ()
    attributes _ _ [] = pure ()
    attributes location offset ((0, _) :: rest) = attributes location offset rest
    attributes location offset ((S more, size) :: rest) = do
      vertexAttrib location (cast size) GL_FLOAT (cast (4 * floats layout)) offset
      attributes (location + 1) (offset + 4 * cast size) ((more, size) :: rest)

||| Uploads `n` vertices. `vertices` holds them one after the other, each with
||| the numbers of the layout in order. When OpenGL has no memory for them
||| that is an error for `takeErrors`, and drawing the mesh does nothing.
export
newMesh : (n : Nat) -> (layout : Layout) -> {auto 0 fits : So (locations layout <= 16)}
       -> (vertices : CArray size Float32) -> {auto 0 whole : size = n * floats layout}
       -> GL v (Mesh layout n)
newMesh n layout vertices = do
  (array, buffer, ok) <- upload layout vertices
  glBindVertexArray 0
  MkMesh array buffer (MkGLBuffer 0) False <$> newIORef (Just (if ok then cast n else 0))

||| `newMesh` with the order in which a draw uses the vertices, so that
||| triangles can share a corner.
export
newIndexedMesh : (n : Nat) -> (layout : Layout) -> {auto 0 fits : So (locations layout <= 16)}
              -> (vertices : CArray size Float32) -> {auto 0 whole : size = n * floats layout}
              -> (indices : List (Fin n))
              -> GL v (Maybe (Mesh layout (length indices)))
newIndexedMesh n layout vertices indices = do
  Just numbers <- liftIO $ fromListBy {ty = Bits32} (cast . finToInteger) indices
    | Nothing => pure Nothing
  (array, buffer, ok) <- upload layout vertices
  order <- newBuffer
  glBindBuffer GL_ELEMENT_ARRAY_BUFFER order.id
  ordered <- fill GL_ELEMENT_ARRAY_BUFFER numbers
  glBindVertexArray 0
  Just . MkMesh array buffer order True <$>
    newIORef (Just (if ok && ordered then cast (length indices) else 0))

||| Frees the mesh. Drawing or deleting it afterwards does nothing.
export
deleteMesh : Mesh layout n -> GL v ()
deleteMesh m = do
  Just _ <- readIORef m.size
    | Nothing => pure ()
  writeIORef m.size Nothing
  deleteVertexArray m.vertexArray
  deleteBuffer m.vertices
  deleteBuffer m.indices

||| What consecutive vertices make up.
public export
data Primitive = Points | Lines | LineStrip | LineLoop
               | Triangles | TriangleStrip | TriangleFan

primitiveEnum : Primitive -> Bits32
primitiveEnum Points        = GL_POINTS
primitiveEnum Lines         = GL_LINES
primitiveEnum LineStrip     = GL_LINE_STRIP
primitiveEnum LineLoop      = GL_LINE_LOOP
primitiveEnum Triangles     = GL_TRIANGLES
primitiveEnum TriangleStrip = GL_TRIANGLE_STRIP
primitiveEnum TriangleFan   = GL_TRIANGLE_FAN

drawPart : Program layout -> Primitive -> Mesh layout n -> (first, number : Int32) -> GL v ()
drawPart p kind m first number = do
  glUseProgram p.id
  glBindVertexArray m.vertexArray.id
  if m.indexed
     then primIO (prim__drawElements (primitiveEnum kind) number (4 * cast first))
     else glDrawArrays (primitiveEnum kind) first number
  glBindVertexArray 0

||| Draws the whole mesh with the program.
export
draw : Program layout -> Primitive -> Mesh layout n -> GL v ()
draw p kind m = do
  Just size <- readIORef m.size
    | Nothing => pure ()
  drawPart p kind m 0 size

||| Draws `number` vertices of the mesh from `first` on.
export
drawRange : Program layout -> Primitive -> Mesh layout n -> (first, number : Nat)
         -> {auto 0 inside : So (natToInteger first + natToInteger number <= natToInteger n)}
         -> GL v ()
drawRange p kind m first number = do
  size <- readIORef m.size
  when (fromMaybe 0 size /= 0) $ drawPart p kind m (cast first) (cast number)

-------------------------------------------------------------------------------
-- Pixels

||| Reads a rectangle of the drawn picture, bottom row first, four bytes (red,
||| green, blue, alpha) to a pixel. `Nothing` when it would not fit in a
||| `CArray` or a side is negative.
export
readRGBA8 : (x, y, width, height : Int32) -> GL v (Maybe (n ** CArray n Bits8))
readRGBA8 x y width height =
  let n : Nat := cast width * cast height * 4 in
  case (width < 0 || height < 0, choose (natToInteger n * cast (sizeof Bits8) <= maxCArrayBytes)) of
    (False, Left fits) => do
      xs <- liftIO $ newCArray {ty = Bits8} n
      primIO (prim__readRGBA8 x y width height xs.ptr)
      pure (Just (n ** xs))
    _ => pure Nothing
