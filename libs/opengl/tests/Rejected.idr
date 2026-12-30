||| Misuse that must not compile. `verify.sh` only checks this module: a
||| `failing` block is an error unless its body fails with that message.
module Rejected

import Graphics.GL
import Graphics.GL.Raw

Colored, Textured : Layout
Colored = [Vec2, Vec3]
Textured = [Vec2, Vec2]

-- The same calls where they are allowed.
allowed : Program Colored -> Mesh Colored 3 -> Uniform Mat4 -> CArray 16 Float32 -> GL V4_3 ()
allowed program mesh transform matrix = do
  _ <- glClear GL_COLOR_BUFFER_BIT
  glDispatchCompute 1 1 1
  setUniform transform matrix
  drawRange program Points mesh 1 2
  ignore $ getInteger GL_MAX_SAMPLES

allowedVertices : CArray 15 Float32 -> GL v (Mesh Colored 3)
allowedVertices vertices = newMesh 3 Colored vertices

failing "Mismatch between: GL ?ctx () and IO ()"
  outsideAContext : IO ()
  outsideAContext = glClear GL_COLOR_BUFFER_BIT

failing "Can't find an implementation for So"
  tooNew : GL V3_3 ()
  tooNew = glDispatchCompute 1 1 1

failing "Can't find an implementation for So"
  tooNewForSome : GL v ()
  tooNewForSome = glDispatchCompute 1 1 1

failing "Mismatch between: FragmentShader and VertexShader"
  swappedShaders : Shader VertexShader -> Shader FragmentShader -> GL v (Either String (Program Colored))
  swappedShaders vertex fragment = linkProgram Colored fragment vertex

failing "Mismatch between: Vec2 and Vec3"
  otherLayout : Program Colored -> Mesh Textured 3 -> GL v ()
  otherLayout program mesh = draw program Triangles mesh

failing "Can't find an implementation for So"
  pastTheEnd : Program Colored -> Mesh Colored 3 -> GL v ()
  pastTheEnd program mesh = drawRange program Triangles mesh 1 3

failing "Can't find an implementation for 14 = mult 3 5"
  missingNumber : CArray 14 Float32 -> GL v (Mesh Colored 3)
  missingNumber vertices = newMesh 3 Colored vertices

failing "Can't find an implementation for So"
  tooManyAttributes : CArray 80 Float32 -> GL v (Mesh [Mat4, Mat4, Mat4, Mat4, Mat4] 1)
  tooManyAttributes vertices = newMesh 1 [Mat4, Mat4, Mat4, Mat4, Mat4] vertices

failing "Can't find an implementation for"
  noSuchVertex : CArray 15 Float32 -> GL v (Maybe (Mesh Colored 3))
  noSuchVertex vertices = newIndexedMesh 3 Colored vertices [0, 1, 3]

failing "Mismatch between"
  vectorForAMatrix : Uniform Mat4 -> GL v ()
  vectorForAMatrix transform = setUniform transform (1.0, 0.0, 0.0, 1.0)

failing "Can't find an implementation for So"
  severalIntegers : GL v Int32
  severalIntegers = getInteger GL_VIEWPORT
