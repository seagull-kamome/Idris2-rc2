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
import Graphics.GL.Raw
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

||| What a corner has: its position and its color.
Corner : Layout
Corner = [Vec2, Vec3]

corners : List Double
corners =
  [  0.0,    0.75, 1.0, 0.35, 0.35
  , -0.65, -0.375, 0.35, 1.0, 0.45
  ,  0.65, -0.375, 0.4, 0.5, 1.0 ]

||| What to draw. `matrix` is the storage for `transform`.
record Scene where
  constructor MkScene
  program : Program Corner
  transform : Uniform Mat4
  triangle : Mesh Corner 3
  matrix : CArray 16 Float32

newScene : GL v (Either String Scene)
newScene = do
  Right program <- buildProgram Corner vertexSource fragmentSource
    | Left e => pure (Left e)
  Right transform <- uniform Mat4 program "transform"
    | Left e => pure (Left e)
  Just points <- liftIO $ fromListBy {ty = Float32} cast corners
    | Nothing => pure (Left "too many corners")
  triangle <- newMesh 3 Corner points
  matrix <- liftIO $ newCArray 16
  pure (Right (MkScene program transform triangle matrix))

deleteScene : Scene -> GL v ()
deleteScene scene = deleteMesh scene.triangle *> deleteProgram scene.program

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

render : Scene -> (width, height : Int32) -> (angle : Double) -> GL v ()
render scene width height angle = do
  glViewport 0 0 width height
  glClearColor 0.09 0.1 0.13 1.0
  glClear GL_COLOR_BUFFER_BIT
  liftIO $ rotation scene.matrix angle (cast width / cast (max height 1))
  setUniform scene.transform scene.matrix
  draw scene.program Triangles scene.triangle

record State where
  constructor MkState
  running, spinning : Bool
  angle : Double

onEvent : State -> Event -> State
onEvent st Quit = { running := False } st
onEvent st (KeyDown k) =
  if k.scancode == escape then { running := False } st
  else if k.scancode == space && not k.repeat then { spinning $= not } st
  else st
onEvent st _ = st

loop : (frame : Bits64) -> Scene -> (last : Bits64) -> State -> SDL (OpenGL v :: ws) (Either SDLError ())
loop frame scene last st = do
  st <- foldEvents (\st, e => pure (onEvent st e)) st
  True <- pure st.running
    | False => pure (Right ())
  now <- ticksNS
  left <- isKeyDown left
  right <- isKeyDown right
  let seconds = cast (now - last) / 1.0e9
      speed : Double = (if st.spinning then 0.8 else 0.0)
                     + (if left then 2.0 else 0.0) - (if right then 2.0 else 0.0)
      st = { angle $= (+ speed * seconds) } st
  Right (width, height) <- windowPixelSize
    | Left e => pure (Left e)
  runGL $ render scene width height st.angle
  Right () <- swapWindow
    | Left e => pure (Left e)
  delayUntil (now + frame)
  loop frame scene now st

program : (fps : Bits64) -> SDL [OpenGL V3_3] (Either SDLError ())
program fps = do
  version <- runGL (getString GL_VERSION)
  renderer <- runGL (getString GL_RENDERER)
  putStrLn "OpenGL \{version} on \{renderer}"
  Right scene <- runGL newScene
    | Left e => pure (Left (MkSDLError "newScene" e))
  ignore $ setSwapInterval VSync
  result <- loop (1000000000 `div` max 1 fps) scene !ticksNS (MkState True True 0.0)
  runGL $ deleteScene scene
  pure result

framesPerSecond : List String -> Bits64
framesPerSecond [_, n] = maybe 60 cast (parsePositive {a = Int} n)
framesPerSecond _ = 60

main : IO ()
main = do
  fps <- framesPerSecond <$> getArgs
  r <- withSDL $ withGLWindow defaultGLConfig "rc2 + SDL3 + OpenGL" 800 600 [Resizable] $ program fps
  either (\e => printLn e *> exitFailure) pure r
