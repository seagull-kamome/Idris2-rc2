||| `Clickable` in a program on a pseudo-terminal: the program has no mouse
||| subscription, yet the runtime turns mouse reporting on because the view has
||| clickables. Clicks on three rows of text pick the row clicked, a click in a
||| clickable inside another goes to the inner one, a clickable sees positions
||| relative to its top left, and a click outside every clickable does nothing.
||| The program's own commands write the mouse reports to its input.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Main

import Data.Bits
import Data.List
import Data.String
import System.Posix.Errno
import System.Posix.File
import System.Posix.FileDesc
import System.Posix.Termios
import TermUI.Input
import TermUI.Node
import TermUI.Program
import TermUI.Style
import TermUI.Terminal
import Text.Encoding.UTF8

%default covering

data Msg = Picked String | At Len Len | Phase Nat | Idle | Stop

-- The tty layer hands output written to the slave to the master
-- asynchronously: read until the marker has arrived.
readUntil : FileDesc -> String -> IO (List Bits8)
readUntil master marker = go []
  where
    want : List Bits8
    want = encode (unpack marker)

    go : List Bits8 -> IO (List Bits8)
    go acc =
      if isSuffixOf want acc
         then pure acc
         else do
           Right more <- readBytes master
             | Left _ => pure acc
           if null more then pure acc else go (acc ++ more)

-- A press of the left button at the cell (x, y), counted from 0, and its release.
click : Nat -> Nat -> String
click x y = "\ESC[<0;" ++ show (x + 1) ++ ";" ++ show (y + 1) ++ "M\ESC[<0;" ++ show (x + 1) ++ ";" ++ show (y + 1) ++ "m"

-- The clicks, in order: the second row, the third row, the inner clickable,
-- the outer one beside it, the position inside the map, then the blank row.
clicks : List String
clicks = [click 1 1, click 2 2, click 6 4, click 1 4, click 3 6, click 0 9]

view : List String -> Node Msg
view _ =
  column []
    [ onClick (Picked "one") (text "one")
    , onClick (Picked "two") (text "two")
    , onClick (Picked "three") (text "three")
    , text "-"
    , onClick (Picked "outer") (row [] [text "outer ", onClick (Picked "inner") (text "inner")])
    , text "-"
    , clickable (\e => case (e.button, e.action) of
                         (LeftButton, ButtonDown) => Just (At e.column e.row)
                         _ => Nothing)
                (box [height (Cells 2)] [text "map row 0", text "map row 1"])
    ]

update : FileDesc -> Msg -> List String -> (List String, Cmd Msg)
update _ (Picked s) seen = (seen ++ [s], NoCmd)
update _ (At c r) seen = (seen ++ ["at " ++ show c ++ "," ++ show r], NoCmd)
update master (Phase n) seen =
  case getAt n clicks of
    Just c => (seen, Perform (ignore (writeString master c) >> pure Idle) `andThen` After 80 (Phase (S n)))
    Nothing => (seen, Perform (ignore (writeString master "q") >> pure Idle))
  where
    andThen : Cmd Msg -> Cmd Msg -> Cmd Msg
    andThen a b = Batch [a, b]
update _ Idle seen = (seen, NoCmd)
update _ Stop seen = (seen, Quit)

subs : List String -> List (Sub Msg)
subs _ = [OnInput (\i => case i of
                           Press (KChar 'q') _ => Just Stop
                           _ => Nothing)]

main : IO ()
main = do
  Right master <- posixOpenpt (2 .|. O_NOCTTY)
    | Left e => putStrLn ("posixOpenpt: " ++ show e)
  _ <- grantpt master
  _ <- unlockpt master
  Right name <- ptsname master
    | Left e => putStrLn ("ptsname: " ++ show e)
  Right slave <- openFile name (2 .|. O_NOCTTY) 0
    | Left e => putStrLn ("open slave: " ++ show e)
  _ <- setWinSize master 20 10
  Right seen <- runProgramOn slave slave (MkProgram ([], After 100 (Phase 0)) (update master) view subs)
    | Left e => putStrLn ("runProgram: " ++ show e)
  out <- readUntil master "\ESC[?1049l"
  let s = pack (decode out)
  putStrLn ("picked: " ++ show seen)
  putStrLn ("mouse reporting turned on: " ++ show (isInfixOf "\ESC[?1002h" s || isInfixOf "\ESC[?1000h" s))
