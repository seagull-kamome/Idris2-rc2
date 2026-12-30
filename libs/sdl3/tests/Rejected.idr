||| Misuse that must not compile. `verify.sh` only checks this module: a
||| `failing` block is an error unless its body fails with that message.
module Rejected

import System.Concurrency
import System.SDL3


-- The same calls where they are allowed.
allowed : SDL [Plain, OpenGL V3_3] (Either SDLError ())
allowed = ignore windowTitle *> outer swapWindow

failing "Mismatch between: ?kind :: ?windows and []"
  noWindow : IO (Either SDLError ())
  noWindow = withSDL $ setWindowTitle "title"

failing "Mismatch between: OpenGL ?v and Plain"
  noContextToShow : SDL [Plain] (Either SDLError ())
  noContextToShow = swapWindow

failing "Mismatch between: OpenGL V3_3 and Plain"
  noContextToDrawIn : GL V3_3 () -> SDL [Plain] ()
  noContextToDrawIn program = runGL program

failing "Mismatch between: V4_3 and V3_3"
  tooOldAContext : GL V4_3 () -> SDL [OpenGL V3_3] ()
  tooOldAContext program = runGL program

failing "Mismatch between"
  noSuchOuterWindow : SDL [Plain] String
  noSuchOuterWindow = outer windowTitle

failing "Mismatch between: SDL"
  onAnotherThread : SDL [Plain] ThreadID
  onAnotherThread = liftIO $ fork $ ignore $ setWindowTitle "title"

failing "Mismatch between: SDL"
  eventsWithoutSDL : IO ()
  eventsWithoutSDL = ignore pollEvent

failing "Can't find an implementation for So"
  noSuchKey : SDL ws Bool
  noSuchKey = isKeyDown (MkScancode 512)

failing "Can't find an implementation for So"
  negativeKey : SDL ws Bool
  negativeKey = isKeyDown (MkScancode (-1))
