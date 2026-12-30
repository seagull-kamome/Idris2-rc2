||| A spinning triangle: SDL3 for the window and the input, the package
||| `opengl` for the drawing. Space stops and starts it, Left and Right turn it
||| by hand, Escape or closing the window ends the program.
|||
||| `Triangle 30` draws 30 frames a second instead of 60: over a network each
||| frame is a picture to send.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Triangle

import Data.String
import Graphics.GL
import Graphics.GL.Raw.Core33
import System
import System.SDL3

vertexSource : String
vertexSource = """
  #version 330 core
  layout(location = 0) in vec2 position;
  layout(location = 1) in vec3 color;
  uniform mat4 transform;
  out vec3 vertexColor;
  void main() {
    gl_Position = transform * vec4(position, 0.0, 1.0);
    vertexColor = color;
  }
  """

fragmentSource : String
fragmentSource = """
  #version 330 core
  in vec3 vertexColor;
  out vec4 color;
  void main() { color = vec4(vertexColor, 1.0); }
  """

-- x, y, red, green, blue for each corner
corners : List Double
corners =
  [  0.0,    0.75, 1.0, 0.35, 0.35
  , -0.65, -0.375, 0.35, 1.0, 0.45
  ,  0.65, -0.375, 0.4, 0.5, 1.0 ]

||| A turn by `angle` radians in a window `aspect` times as wide as high,
||| written into `m` column by column.
rotation : CArray 16 Float32 -> (angle, aspect : Double) -> IO ()
rotation m angle aspect = do
  store m 0 (cast (cos angle / aspect))
  store m 1 (cast (sin angle))
  store m 4 (cast (negate (sin angle) / aspect))
  store m 5 (cast (cos angle))
  store m 10 1.0
  store m 15 1.0

record State where
  constructor MkState
  running, spinning : Bool
  angle : Double

onEvent : State -> Event -> IO State
onEvent st Quit = pure ({ running := False } st)
onEvent st (KeyDown k) =
  pure $ if k.scancode == escape then { running := False } st
         else if k.scancode == space && not k.repeat then { spinning $= not } st
         else st
onEvent st (WindowEvent _ (PixelSizeChanged w h)) = glViewport 0 0 w h *> pure st
onEvent st _ = pure st

draw : Window -> Program -> VertexArray -> Int32 -> CArray 16 Float32 -> State -> IO ()
draw window program vertices transform matrix st = do
  Right (w, h) <- windowPixelSize window
    | Left _ => pure ()
  glClearColor 0.09 0.1 0.13 1.0
  glClear GL_COLOR_BUFFER_BIT
  useProgram program
  rotation matrix st.angle (cast w / cast (max h 1))
  uniformMatrix4 transform matrix
  glBindVertexArray vertices.id
  glDrawArrays GL_TRIANGLES 0 3
  ignore $ swapWindow window

loop : (frame : Bits64) -> (State -> IO ()) -> (last : Bits64) -> State -> IO ()
loop frame render last st = do
  st <- foldEvents onEvent st
  when st.running $ do
    now <- ticksNS
    left <- isKeyDown left
    right <- isKeyDown right
    let seconds = cast (now - last) / 1.0e9
        speed : Double = (if st.spinning then 0.8 else 0.0)
                       + (if left then 2.0 else 0.0) - (if right then 2.0 else 0.0)
        st = { angle $= (+ speed * seconds) } st
    render st
    delayUntil (now + frame)
    loop frame render now st

run : (fps : Bits64) -> Window -> IO (Either SDLError ())
run fps window = do
  Right (major, minor) <- load !getProcAddress (3, 3)
    | Left e => pure (Left (MkSDLError "Graphics.GL.load" e))
  putStrLn "OpenGL \{show major}.\{show minor} on \{!(getString GL_RENDERER)}"
  Right program <- buildProgram vertexSource fragmentSource
    | Left e => pure (Left (MkSDLError "buildProgram" e))
  Just transform <- uniformLocation program "transform"
    | Nothing => pure (Left (MkSDLError "uniformLocation" "transform"))
  Just points <- fromListBy {ty = Float32} cast corners
    | Nothing => pure (Left (MkSDLError "fromListBy" "too long"))
  vertices <- newVertexArray
  buffer <- newBuffer
  glBindVertexArray vertices.id
  glBindBuffer GL_ARRAY_BUFFER buffer.id
  bufferData GL_ARRAY_BUFFER points GL_STATIC_DRAW
  vertexAttrib 0 2 GL_FLOAT 20 0
  vertexAttrib 1 3 GL_FLOAT 20 8
  _ <- setSwapInterval VSync
  matrix <- newCArray {ty = Float32} 16
  loop (1000000000 `div` max 1 fps) (draw window program vertices transform matrix)
       !ticksNS (MkState True True 0.0)
  deleteBuffer buffer
  deleteVertexArray vertices
  deleteProgram program
  pure (Right ())

framesPerSecond : List String -> Bits64
framesPerSecond [_, n] = maybe 60 cast (parsePositive {a = Int} n)
framesPerSecond _ = 60

main : IO ()
main = do
  fps <- framesPerSecond <$> getArgs
  r <- withSDL [Video] $
         withGLWindow defaultGLConfig "rc2 + SDL3 + OpenGL" 800 600 [Resizable] $ \window, _ =>
           run fps window
  either (\e => printLn e *> exitFailure) pure r
