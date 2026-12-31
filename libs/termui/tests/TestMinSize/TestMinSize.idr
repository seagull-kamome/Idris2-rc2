||| `MinSize` in a program on a pseudo-terminal: the terminal starts smaller
||| than the program needs, so the notice is drawn in place of the view and the
||| view is not built; a key still reaches the subscriptions. Then the
||| terminal is made large enough, and the view is drawn. The program's own
||| commands resize the pty and raise SIGWINCH, then write "q" to its input.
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
import System.Posix.Signal
import System.Posix.Termios
import TermUI.Input
import TermUI.Node
import TermUI.Program
import TermUI.Style
import TermUI.Terminal
import Text.Encoding.UTF8

%default covering

record Model where
  constructor MkModel
  sizes : List (Len, Len)
  keys : String
  took : String

data Msg = Resized Len Len | Typed Char | Took String | Phase Nat | Idle | Stop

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

program : FileDesc -> Program Model Msg
program master =
  MkProgram (MkModel [] "" "", After 100 (Phase 0)) update view subs
  where
    -- a widget that shows whether it has the focus and takes the key "z"
    widget : Model -> String -> Node Msg
    widget m k =
      keyed k (focusable (\f => text ((if f then "*" else " ") ++ k ++ " keys " ++ m.keys))
                         (\i => case i of
                                  Press (KChar 'z') _ => Just (Took k)
                                  _ => Nothing))

    view : Model -> Node Msg
    view m = column [] [widget m "a", widget m "b"]

    resize : Bits32 -> Bits32 -> Nat -> Cmd Msg
    resize c r next = Perform (do _ <- setWinSize master c r
                                  _ <- raise SIGWINCH
                                  pure (Phase next))

    write : String -> Nat -> Cmd Msg
    write s next = Perform (ignore (writeString master s) >> pure (Phase next))

    update : Msg -> Model -> (Model, Cmd Msg)
    update (Resized c r) m = ({ sizes $= ((c, r) ::) } m, NoCmd)
    update (Typed c) m = ({ keys $= (++ singleton c) } m, NoCmd)
    update (Took k) m = ({ took $= (++ k) } m, NoCmd)
    update (Phase 0) m = (m, write "\t" 1)
    update (Phase 1) m = (m, After 100 (Phase 2))
    update (Phase 2) m = (m, resize 20 4 3)
    update (Phase 3) m = (m, After 100 (Phase 4))
    update (Phase 4) m = (m, write "k" 5)
    update (Phase 5) m = (m, After 100 (Phase 6))
    update (Phase 6) m = (m, resize 30 6 7)
    update (Phase 7) m = (m, After 100 (Phase 8))
    update (Phase 8) m = (m, write "z" 9)
    update (Phase 9) m = (m, After 100 (Phase 10))
    update (Phase _) m = (m, Perform (ignore (writeString master "q") >> pure Idle))
    update Idle m = (m, NoCmd)
    update Stop m = (m, Quit)

    subs : Model -> List (Sub Msg)
    subs _ =
      [ MinSize 24 5 (sizeNotice 24 5)
      , OnResize Resized
      , OnInput (\i => case i of
                         Press (KChar 'q') _ => Just Stop
                         Press (KChar c) _ => Just (Typed c)
                         _ => Nothing) ]

-- What `viewAt` shows at a size: the view "v" or the notice "n".
shownAt : Len -> Len -> List (Sub ()) -> String
shownAt c r subs =
  case viewAt c r subs (text "v") of
    Text _ _ str => str
    _ => "?"

guard : List (Sub ())
guard = [MinSize 24 5 (\_, _ => text "n")]

-- The text of the frames: every escape sequence (cursor moves over the
-- blanks between words among them) read as one space, runs of spaces as one.
plain : List Char -> String
plain cs = unwords (words (pack (go cs)))
  where
    go : List Char -> List Char
    go ('\ESC' :: '[' :: rest) = ' ' :: go (drop 1 (dropWhile (\c => not (isAlpha c)) rest))
    go (c :: rest) = c :: go rest
    go [] = []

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
  _ <- setWinSize master 30 6
  Right m <- runProgramOn slave slave (program master)
    | Left e => putStrLn ("runProgram: " ++ show e)
  out <- readUntil master "\ESC[?1049l"
  let s = plain (decode out)
      noticeAt = isInfixOf "too small (20 x 4)" s
      viewAt' = isInfixOf "*b keys k" s
  putStrLn ("sizes=" ++ show (reverse m.sizes) ++ " keys=" ++ show m.keys ++ " taken by " ++ show m.took)
  putStrLn ("the notice at 20 x 4: " ++ show noticeAt)
  putStrLn ("the view again, the focus on b, with the key typed behind the notice: " ++ show viewAt')
  -- pure checks of the choice itself
  putStrLn ("23x5 " ++ shownAt 23 5 guard ++ ", 24x4 " ++ shownAt 24 4 guard ++ ", 24x5 " ++ shownAt 24 5 guard
            ++ ", no MinSize " ++ shownAt 1 1 [])
