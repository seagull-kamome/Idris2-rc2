||| Pictures in a program on a pseudo-terminal, with the test as the terminal:
||| it answers the question the runtime asks when a view has its first
||| picture, as a terminal with Sixel, one with kitty's pictures, one with both
||| and one with neither would, and looks at how the picture is drawn then and
||| at what the program is told of it. A program without a picture asks nothing,
||| and one that ends before the answers leaves none of them to the shell.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Main

import Data.Bits
import Data.List
import Data.String
import System
import System.Posix.Errno
import System.Posix.File
import System.Posix.FileDesc
import System.Posix.Poll
import System.Posix.Termios
import TermUI.Graphics
import TermUI.Input
import TermUI.Node
import TermUI.Picture
import TermUI.Program
import TermUI.Terminal
import Text.Encoding.UTF8

%default covering

data Msg = Say String | Idle | Hide | Told PictureMode | Leave

-- The tty layer hands output written to the slave to the master
-- asynchronously: read until the marker has arrived.
readUntil : FileDesc -> String -> IO (List Bits8)
readUntil master marker = go []
  where
    want : List Bits8
    want = reverse (encode (unpack marker))

    go : List Bits8 -> IO (List Bits8)
    go acc =
      if isPrefixOf want acc
         then pure (reverse acc)
         else do
           Right more <- readBytes master
             | Left _ => pure (reverse acc)
           if null more then pure (reverse acc) else go (reverse more ++ acc)

-- The terminal answers after the first view, then the picture is hidden, and
-- the program ends.
program : FileDesc -> (pictures : Bool) -> Picture -> (answer : String) -> Program (Bool, List PictureMode) Msg
program master pictures p answer =
  MkProgram ((pictures, []), Batch [After 60 (Say answer), After 160 Hide, After 220 Leave]) update view (const [OnPictures Told])
  where
    update : Msg -> (Bool, List PictureMode) -> ((Bool, List PictureMode), Cmd Msg)
    update (Say s) m = (m, Perform (ignore (writeString master s) >> pure Idle))
    update Idle m = (m, NoCmd)
    update Hide (_, told) = ((False, told), NoCmd)
    update (Told mode) (shown, told) = ((shown, told ++ [mode]), NoCmd)
    update Leave m = (m, Quit)

    view : (Bool, List PictureMode) -> Node Msg
    view (shown, _) = column [] (text "top" :: (if shown then [picture 4 2 p] else []))

showMode : PictureMode -> String
showMode Undecided = "undecided"
showMode (HalfBlocks NotAsked) = "half blocks, not asked"
showMode (HalfBlocks NoProtocol) = "half blocks, no protocol"
showMode (HalfBlocks NoCellSize) = "half blocks, no size of a cell"
showMode (Images Dots) = "?"
showMode (Images (Sixel w h n)) = "Sixel " ++ show w ++ "x" ++ show h ++ " " ++ show n
showMode (Images (Placeholders w h)) = "kitty " ++ show w ++ "x" ++ show h

run : Picture -> (name : String) -> (pictures : Bool) -> (answer : String) -> IO ()
run p name pictures answer = do
  Right master <- posixOpenpt (2 .|. O_NOCTTY)
    | Left e => putStrLn ("posixOpenpt: " ++ show e)
  _ <- grantpt master
  _ <- unlockpt master
  Right tty <- ptsname master
    | Left e => putStrLn ("ptsname: " ++ show e)
  Right slave <- openFile tty (2 .|. O_NOCTTY) 0
    | Left e => putStrLn ("open slave: " ++ show e)
  _ <- setWinSize master 20 10
  Right (_, told) <- runProgramOn slave slave (program master pictures p answer)
    | Left e => putStrLn ("runProgram: " ++ show e)
  s <- pack . decode <$> readUntil master "\ESC[?1049l"
  let found : List (String, String) :=
        [ ("asked", graphicsQuery True), ("about kitty too", graphicsQuery False), ("half blocks", "\x2580"), ("Sixel", "\ESCP0;1;0q")
        , ("sent to kitty", "\ESC_Ga=T,U=1"), ("kitty's characters", "\x10EEEE"), ("forgotten", "\ESC_Ga=d,d=I") ]
  putStrLn (name ++ ": " ++ joinBy ", " (map fst (filter (\f => isInfixOf (snd f) s) found)))
  putStrLn ("  told: " ++ joinBy ", then " (map showMode told))
  _ <- close master
  _ <- close slave
  pure ()

-- The program ends while the answers are on their way: another process sends
-- them, as the runtime is waiting for them by then.
early : Picture -> IO ()
early p = do
  Right master <- posixOpenpt (2 .|. O_NOCTTY)
    | Left e => putStrLn ("posixOpenpt: " ++ show e)
  _ <- grantpt master
  _ <- unlockpt master
  Right tty <- ptsname master
    | Left e => putStrLn ("ptsname: " ++ show e)
  Right slave <- openFile tty (2 .|. O_NOCTTY) 0
    | Left e => putStrLn ("open slave: " ++ show e)
  _ <- setWinSize master 20 10
  -- a shell's line editor reads byte by byte, and so is anything left seen
  Right raw <- tcgetattr slave
    | Left e => putStrLn ("tcgetattr: " ++ show e)
  cfmakeraw raw
  _ <- tcsetattr slave TCSANOW raw
  _ <- system ("(sleep 0.1; printf '\\033_Gi=31;OK\\033'; sleep 0.1; printf '\\\\\\033[6;20;10t\\033[?62;4c') >&" ++ show master.rawfd ++ " &")
  Right _ <- runProgramOn slave slave leaving
    | Left e => putStrLn ("runProgram: " ++ show e)
  left <- pollOne slave POLLIN 300
  putStrLn ("ended before the answers: " ++ (case left of
                                                Right 0 => "nothing left"
                                                Right _ => "answers left to the shell"
                                                Left e => show e))
  _ <- close master
  _ <- close slave
  pure ()
  where
    leaving : Program () ()
    leaving = MkProgram ((), After 20 ()) (\_, m => (m, Quit)) (\_ => picture 4 2 p) (const [])

main : IO ()
main = do
  _ <- setEnv "TERM" "xterm-256color" True
  _ <- setEnv "COLORTERM" "truecolor" True
  _ <- unsetEnv "NO_COLOR"
  _ <- unsetEnv "TMUX"
  p <- newPicture 16 16 (\x, y => (cast (x * 15), cast (y * 15), 90))
  let kitty = "\ESC_Gi=31;OK\ESC\\"
      size = "\ESC[6;20;10t"
      registers = "\ESC[?1;0;256S"
  run p "Sixel" True (size ++ registers ++ "\ESC[?63;4;22c")
  run p "kitty" True (kitty ++ size ++ "\ESC[?62;c")
  run p "both" True (kitty ++ size ++ registers ++ "\ESC[?65;4;6c")
  run p "Sixel, the size of a cell unknown" True (registers ++ "\ESC[?63;4c")
  run p "neither" True "\ESC[?64;1;2c"
  run p "no answer" True ""
  run p "no picture" False "\ESC[?63;4c"
  early p
  _ <- setEnv "TERM" "tmux-256color" True
  run p "tmux" True (size ++ "\ESC[?1;0;1024S\ESC[?1;2;4c")
  _ <- setEnv "TERM" "linux" True
  run p "the Linux console" True ""
