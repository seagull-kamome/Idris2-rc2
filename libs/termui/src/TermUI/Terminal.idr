||| The terminal as a device: raw mode, alternate screen, size, and raw
||| byte I/O. `closeTerminal` restores the terminal as it was found.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module TermUI.Terminal

import Data.Bits
import Data.Buffer
import Data.List
import Data.String
import TermUI.Len
import TermUI.Style
import System
import System.Console.Xterm
import System.Posix.Errno
import System.Posix.File
import System.Posix.FileDesc
import System.Posix.Termios
import Text.Encoding.UTF8

%default covering

-------------------------------------------------------------------------------
-- Terminal

||| A terminal in raw mode on an input and an output descriptor.
public export
record Terminal where
  constructor MkTerminal
  input, output : FileDesc
  saved : Termios       -- the attributes found, restored at the end
  raw : Termios         -- the attributes the program runs with, set again after a stop

-- Alternate screen, hidden cursor, bracketed paste.
enterSequence, leaveSequence : String
enterSequence = alternateScreen True ++ cursorVisible False ++ bracketedPaste True ++ "\ESC[2J"
leaveSequence = "\ESC[0m" ++ mouseButtonTracking False ++ mouseSgr False ++ bracketedPaste False
                ++ cursorVisible True ++ alternateScreen False

||| Write all the bytes, retrying after a partial write.
export
writeBytes : FileDesc -> List Bits8 -> IO (Either Errno ())
writeBytes _ [] = pure (Right ())
writeBytes fd bytes = do
  let n = length bytes
  Just buf <- newBuffer (cast n)
    | Nothing => pure (Left (MkErrno 12))
  traverse_ (\(i, b) => setBits8 buf (cast i) b) (zip (the (List Nat) [0 .. n `minus` 1]) bytes)
  r <- write fd buf
  case r of
       Left e => if e == EINTR then writeBytes fd bytes else pure (Left e)
       Right written => writeBytes fd (drop written bytes)

||| Write a string as UTF-8.
export
writeString : FileDesc -> String -> IO (Either Errno ())
writeString fd s = writeBytes fd (encode (unpack s))

||| Write all of a buffer, going on after a partial write.
export
writeBuffer : FileDesc -> Buffer -> IO (Either Errno ())
writeBuffer fd b = do
  size <- rawSize b
  if size == 0 then pure (Right ()) else do
    r <- write fd b
    case r of
      Left e => if e == EINTR then writeBuffer fd b else pure (Left e)
      Right n =>
        let left = size - cast n in
        if left <= 0 then pure (Right ()) else do
          Just rest <- newBuffer left
            | Nothing => pure (Left (MkErrno 12))
          copyData b (cast n) left rest 0
          writeBuffer fd rest

||| Read what is available (at most 4096 bytes). Blocks if nothing is; call it
||| when the descriptor was reported readable. An empty result is end of file.
export
readBytes : FileDesc -> IO (Either Errno (List Bits8))
readBytes fd = do
  Just buf <- newBuffer 4096
    | Nothing => pure (Left (MkErrno 12))
  r <- read fd buf
  case r of
       Left e => pure (Left e)
       Right n => Right <$> traverse (getBits8 buf) (map cast (the (List Nat) (if n == 0 then [] else [0 .. n `minus` 1])))

||| Put the terminal in raw mode and switch to the alternate screen.
||| `Left ENOTTY` when the input is not a terminal.
export
openTerminal : (input : FileDesc) -> (output : FileDesc) -> IO (Either Errno Terminal)
openTerminal input output = do
  True <- isatty output
    | False => pure (Left ENOTTY)
  Right saved <- tcgetattr input
    | Left e => pure (Left e)
  Right raw <- tcgetattr input
    | Left e => pure (Left e)
  cfmakeraw raw
  setCc raw VMIN 1
  setCc raw VTIME 0
  Right () <- tcsetattr input TCSADRAIN raw
    | Left e => pure (Left e)
  Right () <- writeString output enterSequence
    | Left e => ignore (tcsetattr input TCSANOW saved) >> pure (Left e)
  pure (Right (MkTerminal input output saved raw))

||| Leave the alternate screen and restore the terminal attributes.
export
closeTerminal : Terminal -> IO ()
closeTerminal t = do
  _ <- writeString t.output leaveSequence
  _ <- tcsetattr t.input TCSADRAIN t.saved
  pure ()

||| Put the terminal back in raw mode on the alternate screen after
||| `closeTerminal`, for instance when the program is continued after a stop.
export
resumeTerminal : Terminal -> IO ()
resumeTerminal t = do
  _ <- tcsetattr t.input TCSADRAIN t.raw
  _ <- writeString t.output enterSequence
  pure ()

||| The size in cells (columns, rows) of the terminal on `output`; 80 x 24
||| when it does not say.
export
outputSize : (output : FileDesc) -> IO (Len, Len)
outputSize output = do
  r <- getWinSize output
  pure $ case r of
    Right (c, r') => if c == 0 || r' == 0 then (80, 24) else (cast c, cast r')
    Left _ => (80, 24)

||| The size in cells (columns, rows); 80 x 24 when the terminal does not say.
export
terminalSize : Terminal -> IO (Len, Len)
terminalSize t = outputSize t.output

||| The width and height of a cell in pixels, if the terminal tells its size in
||| pixels. A border that it counts is less than a pixel a cell.
export
cellPixels : Terminal -> IO (Maybe (Len, Len))
cellPixels t = do
  Right (w, h) <- getWinSizePixels t.output
    | Left _ => pure Nothing
  (cols, rows) <- terminalSize t
  let (cw, ch) = (cast w `div` cols, cast h `div` rows)
  pure (if cw > 0 && ch > 0 then Just (cw, ch) else Nothing)

||| Whether the terminal may be asked what it can do: not one without colours,
||| and not the Linux console, some versions of which show the question.
export
answersQuestions : ColorDepth -> IO Bool
answersQuestions depth = (\t => depth /= Mono && t /= Just "linux") <$> getEnv "TERM"

||| Whether the program runs in tmux, also one on the near side of an ssh. It
||| may call itself `screen`; the real one shows no pictures anyway.
export
inTmux : IO Bool
inTmux = do
  tmux <- getEnv "TMUX"
  term <- getEnv "TERM"
  pure (isJust tmux || maybe False (\t => isPrefixOf "tmux" t || isPrefixOf "screen" t) term)

||| Ask the terminal to report mouse buttons, drags and the wheel (SGR
||| encoding), or stop doing so. Mouse reporting takes the mouse away from
||| the terminal's own text selection, so it is on only while asked for.
export
setMouseReporting : (output : FileDesc) -> Bool -> IO ()
setMouseReporting output on =
  ignore (writeString output (mouseButtonTracking on ++ mouseSgr on))

-------------------------------------------------------------------------------
-- Colour depth

||| The colour depth the environment tells of, read through `env` (a lookup of
||| environment variables), with the usual conventions:
||| - `NO_COLOR` set and not empty: `Mono`;
||| - `COLORTERM` `truecolor` or `24bit`: `TrueColor`;
||| - `TERM` `dumb`: `Mono`; ending in `-direct`, or `xterm-kitty`: `TrueColor`;
|||   with `256color` in it: `Ansi256`;
||| - anything else: `Ansi16`, which every colour terminal has.
export
depthFrom : (env : String -> Maybe String) -> ColorDepth
depthFrom env =
  let term = fromMaybe "" (env "TERM")
      colorterm = toLower (fromMaybe "" (env "COLORTERM"))
  in if maybe False (/= "") (env "NO_COLOR") then Mono
     else if colorterm == "truecolor" || colorterm == "24bit" then TrueColor
     else if term == "dumb" then Mono
     else if isSuffixOf "-direct" term || term == "xterm-kitty" then TrueColor
     else if isInfixOf "256color" term then Ansi256
     else Ansi16

||| `depthFrom` the environment of the process. `runProgram` writes the
||| colours of a program as the nearest ones of this depth.
export
colorDepth : IO ColorDepth
colorDepth = do
  vars <- traverse (\k => do v <- getEnv k; pure (k, v)) ["NO_COLOR", "COLORTERM", "TERM"]
  pure (depthFrom (\k => join (lookup k vars)))
