||| Everything of `System.SDL3` that works without a display: run with
||| `SDL_VIDEO_DRIVER=dummy`. The output is compared with TestSDL3.expected.
module TestSDL3

import System.Concurrency.RC2
import System.SDL3

showEvent : Bits32 -> Event -> Maybe String
showEvent _ Quit = Just "quit"
showEvent _ (KeyDown k) = Just "down \{show k.scancode} \{show k.key} \{show k.repeat}"
showEvent _ (KeyUp k) = Just "up \{show k.scancode} \{show k.key}"
showEvent w (WindowEvent from (Resized x y)) = Just "resized \{show x} \{show y}, own window \{show (from == w)}"
showEvent _ _ = Nothing

report : (label : String) -> Either SDLError () -> IO ()
report label (Right ()) = putStrLn "\{label}: ok"
report label (Left e) = putStrLn "\{label}: \{show e}"

printEvents : Bits32 -> IO ()
printEvents own = foldEvents (\_, e => maybe (pure ()) putStrLn (showEvent own e)) ()

covering
test : Window -> IO (Either SDLError ())
test w = do
  own <- windowID w
  putStrLn "title: \{!(windowTitle w)}"
  Right (width, height) <- windowSize w
    | Left e => pure (Left e)
  putStrLn "size: \{show width} \{show height}"
  report "set title" !(setWindowTitle w "日本語の題")
  putStrLn "title: \{!(windowTitle w)}"
  printEvents own

  putStrLn "-- pushed events"
  report "press" !(pushKey True Scancode.keyA (cast 'a'))
  report "release" !(pushKey False Scancode.keyA (cast 'a'))
  report "quit" !pushQuit
  printEvents own
  putStrLn "nothing left: \{show (isNothing' !pollEvent)}"
  putStrLn "nothing to wait for: \{show (isNothing' !(waitEvent 1))}"
  putStrLn "a is held: \{show !(isKeyDown Scancode.keyA)}"
  putStrLn "scancodes that do not exist: \{show !(traverse (isKeyDown . MkScancode) [-1, 512, 2147483647])}"

  putStrLn "-- another thread"
  report "at once" !(runOnMain True (putStrLn "on the main thread already"))
  worker <- forkJoin $ do
    r <- runOnMain True (ignore $ setWindowTitle w "set by a worker")
    polled <- pollEvent
    e <- lastError "pollEvent"
    leaveThread
    pure (r, isNothing' polled, e)
  -- handles events until the worker's action has run
  let wait : IO ()
      wait = do
        t <- windowTitle w
        ignore $ waitEvent 1
        if t == "日本語の題" then wait else putStrLn "title: \{t}"
  wait
  (r, none, e) <- join worker
  report "from a worker" r
  putStrLn "polling there gives nothing: \{show none}, \{show e}"

  putStrLn "-- failures"
  Left noGL <- createWindow "gl" 10 10 [OpenGL]
    | Right _ => pure (Left (MkSDLError "test" "the dummy driver has OpenGL?"))
  putStrLn noGL.operation
  pure (Right ())
 where
  isNothing' : Maybe a -> Bool
  isNothing' Nothing = True
  isNothing' _ = False

covering
main : IO ()
main = do
  (major, _, _) <- version
  putStrLn "SDL \{show major}"
  r <- withSDL [Video, Events] $ withWindow "first title" 320 200 [Resizable] test
  report "done" r
