||| Draws with OpenGL and reads the pixels back. Needs a driver but no
||| display: `verify.sh` runs it on SDL's `offscreen` video driver. The output
||| is compared with TestGL.expected, so it names no driver and no version.
module TestGL

import Graphics.GL
import Graphics.GL.Raw.Core33
import System
import System.SDL3

vertexSource : String
vertexSource = """
  #version 330 core
  layout(location = 0) in vec2 position;
  uniform mat4 transform;
  void main() { gl_Position = transform * vec4(position, 0.0, 1.0); }
  """

fragmentSource : String
fragmentSource = """
  #version 330 core
  uniform vec4 fill;
  out vec4 color;
  void main() { color = fill; }
  """

-- One triangle over the lower left half of the window.
corners : List Double
corners = [-1.0, -1.0, 1.0, -1.0, -1.0, 1.0]

pixel : (width : Nat) -> (x, y : Nat) -> (n ** CArray n Bits8) -> IO (List Bits8)
pixel width x y (n ** xs) = for [0, 1, 2, 3] $ \i =>
  maybe (pure 0) (fetch xs) (natToFin ((y * width + x) * 4 + i) n)

failed : String -> String -> Either SDLError a
failed what why = Left (MkSDLError what why)

covering
test : Window -> IO (Either SDLError ())
test window = do
  get <- getProcAddress
  Left _ <- load get (9, 0)
    | Right _ => pure (failed "load" "accepted OpenGL 9.0")
  Right _ <- load get (3, 3)
    | Left e => pure (failed "load" e)
  putStrLn "loaded"

  Left noShader <- compileShader FragmentShader "#version 330 core\nvoid main() { nonsense }"
    | Right _ => pure (failed "compileShader" "accepted nonsense")
  putStrLn "a bad shader has a log: \{show (noShader /= "")}"
  Right program <- buildProgram vertexSource fragmentSource
    | Left e => pure (failed "buildProgram" e)
  Just transform <- uniformLocation program "transform"
    | Nothing => pure (failed "uniformLocation" "transform")
  Just fill <- uniformLocation program "fill"
    | Nothing => pure (failed "uniformLocation" "fill")
  Nothing <- uniformLocation program "missing"
    | Just _ => pure (failed "uniformLocation" "found a uniform that is not there")

  Just points <- fromListBy {ty = Float32} cast corners
    | Nothing => pure (failed "fromListBy" "too long")
  vertices <- newVertexArray
  buffer <- newBuffer
  glBindVertexArray vertices.id
  glBindBuffer GL_ARRAY_BUFFER buffer.id
  bufferData GL_ARRAY_BUFFER points GL_STATIC_DRAW
  vertexAttrib 0 2 GL_FLOAT 8 0

  glViewport 0 0 64 64
  glClearColor 0.0 0.0 1.0 1.0
  glClear GL_COLOR_BUFFER_BIT
  useProgram program
  identity <- newCArray {ty = Float32} 16
  for_ (the (List (Fin 16)) [0, 5, 10, 15]) $ \i => store identity i 1.0
  uniformMatrix4 transform identity
  glUniform4f fill 1.0 0.2 0.0 1.0
  glDrawArrays GL_TRIANGLES 0 3
  Just pixels <- readRGBA8 0 0 64 64
    | Nothing => pure (failed "readRGBA8" "too large")
  putStrLn "inside: \{show !(pixel 64 10 10 pixels)}"
  putStrLn "outside: \{show !(pixel 64 53 53 pixels)}"
  putStrLn "errors: \{show !takeErrors}"

  glEnable GL_TRIANGLES
  putStrLn "a wrong call is an error: \{show (!takeErrors == [GL_INVALID_ENUM])}"
  Right () <- swapWindow window
    | Left e => pure (Left e)

  deleteBuffer buffer
  deleteVertexArray vertices
  deleteProgram program
  pure (Right ())

covering
main : IO ()
main = do
  [_, "before"] <- getArgs
    | _ => run
  -- calls OpenGL with no loader set: a message and an abort, not a jump to 0
  glClear GL_COLOR_BUFFER_BIT
 where
  covering
  run : IO ()
  run = do
    r <- withSDL [Video] $ withGLWindow defaultGLConfig "test" 64 64 [Hidden] $ \w, _ => test w
    case r of
      Right () => putStrLn "done"
      Left e => printLn e *> exitFailure
