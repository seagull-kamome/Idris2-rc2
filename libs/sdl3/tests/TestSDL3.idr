||| Everything of `System.SDL3` that works without a display: run with
||| `SDL_VIDEO_DRIVER=dummy`. The output is compared with TestSDL3.expected.
module TestSDL3

import Data.IORef
import System.Concurrency.RC2
import System.SDL3

showEvent : Bits32 -> Event -> Maybe String
showEvent _ Quit = Just "quit"
showEvent _ (KeyDown k) = Just "down \{show k.scancode} \{show k.key} \{show k.repeat}"
showEvent _ (KeyUp k) = Just "up \{show k.scancode} \{show k.key}"
showEvent w (WindowEvent from (Resized x y)) = Just "resized \{show x} \{show y}, own window \{show (from == w)}"
showEvent _ _ = Nothing

report : HasIO io => (label : String) -> Either SDLError () -> io ()
report label (Right ()) = putStrLn "\{label}: ok"
report label (Left e) = putStrLn "\{label}: \{show e}"

covering
printEvents : Bits32 -> SDL ws ()
printEvents own = foldEvents (\_, e => maybe (pure ()) putStrLn (showEvent own e)) ()

none : Maybe a -> Bool
none Nothing = True
none _ = False

covering
threads : SDL (kind :: ws) ()
threads = do
  report "at once" !(runOnMain True (putStrLn "on the main thread already"))
  -- the window stays with the main thread; the worker leaves word for it
  wanted <- newIORef Nothing
  worker <- liftIO $ forkJoin $ do
    left <- runOnMain True (writeIORef wanted (Just "set for a worker"))
    started <- withSDL (pure (Right ()))
    leaveThread
    pure (left, started)
  title <- waitFor wanted
  ignore $ setWindowTitle title
  putStrLn "title: \{!windowTitle}"
  (left, started) <- liftIO $ join worker
  report "from the worker" left
  report "SDL there" started
 where
  -- handles events until the worker's action has run
  waitFor : IORef (Maybe String) -> SDL (kind :: ws) String
  waitFor wanted = do
    Nothing <- readIORef wanted
      | Just title => pure title
    ignore $ waitEvent 1
    waitFor wanted

windows : SDL (kind :: ws) ()
windows = do
  own <- windowID
  ignore $ setWindowTitle "the first"
  r <- withWindow "the second" 30 20 [] $ do
    second <- windowID
    putStrLn "\{!windowTitle} in \{!(outer windowTitle)}, one window: \{show (own == second)}"
    ignore $ outer $ setWindowTitle "the first, from the second"
    pure (Right ())
  report "two windows" r
  putStrLn "title: \{!windowTitle}"
  report "a withSDL of its own" !(liftIO $ withSDL $ withWindow "the third" 10 10 [] $ pure (Right ()))
  putStrLn "still open: \{!windowTitle}"

covering
test : SDL [Plain] (Either SDLError ())
test = do
  own <- windowID
  putStrLn "title: \{!windowTitle}"
  Right (width, height) <- windowSize
    | Left e => pure (Left e)
  putStrLn "size: \{show width} \{show height}"
  report "set title" !(setWindowTitle "日本語の題")
  putStrLn "title: \{!windowTitle}"
  printEvents own

  putStrLn "-- pushed events"
  report "press" !(pushKey True Scancode.keyA (cast 'a'))
  report "release" !(pushKey False Scancode.keyA (cast 'a'))
  report "quit" !pushQuit
  printEvents own
  putStrLn "nothing left: \{show (none !pollEvent)}"
  putStrLn "nothing to wait for: \{show (none !(waitEvent 1))}"
  putStrLn "a is held: \{show !(isKeyDown Scancode.keyA)}"
  putStrLn "the last scancode is held: \{show !(isKeyDown (MkScancode 511))}"
  putStrLn "numbers that are no scancode: \{show (map toScancode [-1, 512, 2147483647])}"

  putStrLn "-- another thread"
  threads
  putStrLn "-- more windows"
  windows

  putStrLn "-- failures"
  Left noGL <- withGLWindow defaultGLConfig "gl" 10 10 [] (pure (Right ()))
    | Right _ => pure (Left (MkSDLError "test" "the dummy driver has OpenGL?"))
  putStrLn noGL.operation
  pure (Right ())

covering
main : IO ()
main = do
  (major, _, _) <- version
  putStrLn "SDL \{show major}"
  report "done" !(withSDL $ withWindow "first title" 320 200 [Resizable] test)
