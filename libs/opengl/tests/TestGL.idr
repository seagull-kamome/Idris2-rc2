||| Draws with OpenGL and reads the pixels back. Needs a driver but no
||| display: `verify.sh` runs it on SDL's `offscreen` video driver. The output
||| is compared with TestGL.expected, so it names no driver and no version.
module TestGL

import Graphics.GL
import Graphics.GL.Buffer
import Graphics.GL.Raw
import System
import System.SDL3

vertexSource : String
vertexSource = """
  #version 330 core
  layout(location = 0) in vec2 position;
  layout(location = 1) in vec4 color;
  uniform mat4 transform;
  uniform float strength;
  out vec4 vertexColor;
  void main() {
    gl_Position = transform * vec4(position, 0.0, 1.0);
    vertexColor = strength * color + float(gl_VertexID) * 0.0;
  }
  """

fragmentSource : String
fragmentSource = """
  #version 330 core
  uniform vec4 extra;
  in vec4 vertexColor;
  out vec4 color;
  void main() { color = vertexColor + extra; }
  """

Vertex : Layout
Vertex = [Vec2, Vec4]

-- The corners of the window, from the lower left one counterclockwise.
corners : List Double
corners =
  [ -1.0, -1.0, 1.0, 0.0, 0.0, 1.0
  ,  1.0, -1.0, 1.0, 0.0, 0.0, 1.0
  ,  1.0,  1.0, 1.0, 0.0, 0.0, 1.0
  , -1.0,  1.0, 1.0, 0.0, 0.0, 1.0 ]

-- How many numbers `glGetIntegerv` writes for a name.
%foreign "CExpr:({ int32_t v[512]; int n = 0; for (int i = 0; i < 512; ++i) v[i] = 0x5A5A5A5A; idris2rc2_gl_GetIntegerv($1, v); for (int i = 0; i < 512; ++i) n += v[i] != 0x5A5A5A5A; n; }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__written : Bits32 -> PrimIO Int32

%foreign "CExpr:({ int32_t v = 0; idris2rc2_gl_GetIntegerv(0x0D02, &v); v; }),libidris2rc2_opengl,idris2rc2_opengl_gl.h"
prim__packRowLength : PrimIO Int32

pixel : (x, y : Nat) -> GL v (List Bits8)
pixel x y = do
  Just (n ** xs) <- readRGBA8 0 0 64 64
    | Nothing => pure []
  liftIO $ for (the (List Nat) [0, 1, 2, 3]) $ \i =>
    maybe (pure 0) (fetch xs) (natToFin ((y * 64 + x) * 4 + i) n)

lowerRight, upperLeft : GL v (List Bits8)
lowerRight = pixel 53 10
upperLeft = pixel 10 53

clear : GL v ()
clear = glClearColor 0.0 0.0 1.0 1.0 *> glClear GL_COLOR_BUFFER_BIT

failsWith : (label : String) -> Either String a -> GL v ()
failsWith label (Left e) = putStrLn "\{label}: \{e}"
failsWith label (Right _) = putStrLn "\{label}: accepted"

shaders : GL v ()
shaders = do
  Left log <- compileShader FragmentShader "#version 330 core\nvoid main() { nonsense }"
    | Right _ => putStrLn "accepted nonsense"
  putStrLn "a bad shader has a log: \{show (log /= "")}"
  failsWith "short layout" !(buildProgram [Vec2] vertexSource fragmentSource)
  failsWith "wrong layout" !(buildProgram [Vec2, Vec3] vertexSource fragmentSource)
  failsWith "shifted layout" !(buildProgram [Mat4, Vec4] vertexSource fragmentSource)

uniforms : Program Vertex -> GL v ()
uniforms program = do
  failsWith "missing" !(uniform Mat4 program "missing")
  failsWith "another type" !(uniform Vec3 program "extra")

-- Reading pixels must not go by what the program has set up for itself.
pixelStore : GL v ()
pixelStore = do
  glPixelStorei GL_PACK_ROW_LENGTH 100000
  glPixelStorei GL_PACK_ALIGNMENT 8
  other <- newBuffer
  glBindBuffer GL_PIXEL_PACK_BUFFER other.id
  putStrLn "read whatever is set: \{show !upperLeft}"
  putStrLn "which stays set: \{show !(primIO prim__packRowLength)}"
  glPixelStorei GL_PACK_ROW_LENGTH 0
  deleteBuffer other

integers : GL v ()
integers = do
  written <- traverse (primIO . prim__written) singleIntegers
  putStrLn "each single integer is one: \{show (all (== 1) written)}"
  putStrLn "the viewport is \{show !(primIO (prim__written GL_VIEWPORT))}"
  putStrLn "at least 16 vertex attributes: \{show (!(getInteger GL_MAX_VERTEX_ATTRIBS) >= 16)}"

covering
drawing : Program Vertex -> GL v (Either String ())
drawing program = do
  Right transform <- uniform Mat4 program "transform"
    | Left e => pure (Left e)
  Right strength <- uniform Float program "strength"
    | Left e => pure (Left e)
  Right extra <- uniform Vec4 program "extra"
    | Left e => pure (Left e)
  identity <- liftIO $ newCArray {ty = Float32} 16
  liftIO $ for_ (the (List (Fin 16)) [0, 5, 10, 15]) $ \i => store identity i 1.0
  setUniform transform identity
  setUniform strength 1.0
  setUniform extra (0.0, 0.2, 0.0, 0.0)

  Just points <- liftIO $ fromListBy {ty = Float32} cast corners
    | Nothing => pure (Left "too many corners")
  fan <- newMesh 4 Vertex points
  Just shared <- newIndexedMesh 4 Vertex points [0, 1, 2, 2, 3, 0]
    | Nothing => pure (Left "too many indices")
  glViewport 0 0 64 64
  clear
  draw program TriangleFan fan
  putStrLn "whole: \{show !lowerRight} \{show !upperLeft}"
  clear
  drawRange program Triangles fan 0 3
  putStrLn "first triangle: \{show !lowerRight} \{show !upperLeft}"
  clear
  draw program Triangles shared
  putStrLn "indexed: \{show !lowerRight} \{show !upperLeft}"
  clear
  drawRange program Triangles shared 3 3
  putStrLn "second triangle: \{show !lowerRight} \{show !upperLeft}"
  setUniform extra (0.0, 1.0, 1.0, 0.0)
  setUniform strength 0.0
  draw program Triangles shared
  putStrLn "other uniforms: \{show !lowerRight}"
  pixelStore

  deleteMesh fan
  clear
  setUniform strength 1.0
  -- gets the numbers that OpenGL knew `fan` by
  next <- newMesh 4 Vertex points
  deleteMesh fan
  draw program TriangleFan fan
  drawRange program TriangleFan fan 0 4
  putStrLn "a deleted mesh: \{show !lowerRight}"
  draw program TriangleFan next
  putStrLn "the next one: \{show !lowerRight}"
  deleteMesh next
  deleteMesh shared
  putStrLn "errors: \{show !takeErrors}"
  glEnable GL_TRIANGLES
  putStrLn "a wrong call is an error: \{show (!takeErrors == [GL_INVALID_ENUM])}"
  pure (Right ())

covering
test : SDL [OpenGL V3_3] (Either SDLError ())
test = do
  runGL shaders
  Right program <- runGL (buildProgram Vertex vertexSource fragmentSource)
    | Left e => pure (Left (MkSDLError "buildProgram" e))
  runGL $ uniforms program *> integers
  Right () <- runGL (drawing program)
    | Left e => pure (Left (MkSDLError "drawing" e))
  -- each window has its own context, and `runGL` finds it
  runGL $ glClearColor 1.0 1.0 1.0 1.0 *> glClear GL_COLOR_BUFFER_BIT
  Right () <- withGLWindow ({ version := V4_1 } defaultGLConfig) "second" 64 64 [Hidden] $ do
      runGL clear
      white <- outer (runGL upperLeft)
      blue <- runGL upperLeft
      putStrLn "the outer window: \{show white}, the inner one: \{show blue}"
      swapWindow
    | Left e => pure (Left e)
  runGL (deleteProgram program)
  swapWindow

covering
main : IO ()
main = do
  [_, "before"] <- getArgs
    | _ => do
        r <- withSDL $ withGLWindow defaultGLConfig "test" 64 64 [Hidden] test
        case r of
          Right () => putStrLn "done"
          Left e => printLn e *> exitFailure
  -- what a window library that forgets `load` gets: a message and an abort,
  -- not a jump to 0
  unsafeRunGL {v = V3_3} (glClear GL_COLOR_BUFFER_BIT)
