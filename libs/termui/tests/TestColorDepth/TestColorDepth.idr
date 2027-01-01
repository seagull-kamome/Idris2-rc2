||| Colour depth: what the environment says a terminal shows, how colours are
||| reduced to the nearest ones it has, what the diff then writes, and that a
||| program on a pseudo-terminal is written with the depth of its environment.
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
import System.Posix.Termios
import TermUI.Frame
import TermUI.Node
import TermUI.Output
import TermUI.Program
import TermUI.Style
import TermUI.Terminal
import Text.Encoding.UTF8

%default covering

show' : String -> String
show' s = concatMap esc (unpack s)
  where
    esc : Char -> String
    esc '\ESC' = "<ESC>"
    esc c = singleton c

envOf : List (String, String) -> String -> Maybe String
envOf vars k = lookup k vars

depths : List (List (String, String))
depths =
  [ []
  , [("TERM", "xterm")]
  , [("TERM", "xterm-256color")]
  , [("TERM", "screen-256color"), ("COLORTERM", "truecolor")]
  , [("TERM", "xterm"), ("COLORTERM", "24BIT")]
  , [("TERM", "xterm-direct")]
  , [("TERM", "xterm-kitty")]
  , [("TERM", "dumb")]
  , [("TERM", "xterm-256color"), ("COLORTERM", "truecolor"), ("NO_COLOR", "1")]
  , [("TERM", "xterm-256color"), ("NO_COLOR", "")]
  , [("TERM", "linux")]
  ]

colors : List Color
colors =
  [ Default, Inherit, Indexed 1, Indexed 9, Indexed 196, Indexed 232, Indexed 250
  , RGB 255 0 0, RGB 0 0 0, RGB 255 255 255, RGB 128 128 128, RGB 95 135 175
  , RGB 250 128 114, RGB 20 20 90 ]

line : ColorDepth -> String
line d = show d ++ ": " ++ joinBy ", " (map (show . reduceColor d) colors)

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

-- What a program that shows a salmon word on a blue background writes to a
-- pseudo-terminal, from its start to its end.
programOutput : IO String
programOutput = do
  Right master <- posixOpenpt (2 .|. O_NOCTTY)
    | Left e => pure ("posixOpenpt: " ++ show e)
  _ <- grantpt master
  _ <- unlockpt master
  Right name <- ptsname master
    | Left e => pure ("ptsname: " ++ show e)
  Right slave <- openFile name (2 .|. O_NOCTTY) 0
    | Left e => pure ("open slave: " ++ show e)
  _ <- setWinSize master 10 2
  let view = \_ => the (Node ()) (Text (fgColor (RGB 250 128 114) (bgColor (RGB 0 0 200) plain)) Truncate "salmon")
  Right () <- runProgramOn slave slave (MkProgram ((), After 100 ()) (\_, _ => ((), Quit)) view (const []))
    | Left e => pure ("runProgram: " ++ show e)
  out <- readUntil master "\ESC[?1049l"
  _ <- close slave
  _ <- close master
  pure (pack (decode out))

-- The SGR sequence the program wrote the word with: what follows the last
-- escape before it.
wordStyle : String -> String
wordStyle s =
  case before [] (unpack s) of
    Just pre => show' (pack (reverse (takeWhile (/= '\ESC') (reverse pre))))
    Nothing => "(not found)"
  where
    before : List Char -> List Char -> Maybe (List Char)
    before _ [] = Nothing
    before acc cs@(c :: rest) =
      if isPrefixOf (unpack "salmon") cs then Just (reverse acc) else before (c :: acc) rest

main : IO ()
main = do
  putStrLn "-- the depth the environment tells of"
  traverse_ (\vs => putStrLn (show vs ++ " => " ++ show (depthFrom (envOf vs)))) depths
  putStrLn (show (sort [TrueColor, Mono, Ansi256, Ansi16]))

  putStrLn "-- the process environment"
  ignore (setEnv "TERM" "xterm-256color" True)
  ignore (unsetEnv "COLORTERM")
  ignore (unsetEnv "NO_COLOR")
  putStrLn (show !colorDepth)
  ignore (setEnv "NO_COLOR" "yes" True)
  putStrLn (show !colorDepth)

  putStrLn "-- colours reduced"
  traverse_ (putStrLn . line) [TrueColor, Ansi256, Ansi16, Mono]

  putStrLn "-- a coloured background shows as inverse without colours"
  putStrLn (show (reduceStyle Mono (bgColor (Indexed 4) (fgColor white plain))))
  putStrLn (show (reduceStyle Mono (fgColor red (withAttr Bold plain))))
  putStrLn (show (reduceStyle Ansi16 (bgColor (RGB 0 0 200) plain)))

  putStrLn "-- text that would be the colour of its background, at 16 colours"
  let pairs = [ (RGB 100 140 220, RGB 0 0 120)    -- light blue on dark blue: both blue
              , (RGB 255 80 80, RGB 255 0 0)      -- both bright red
              , (RGB 20 20 20, RGB 0 0 0)         -- both black
              , (RGB 200 200 200, RGB 180 180 180) -- both grey 7
              , (Indexed 21, Indexed 12)          -- both bright blue
              , (RGB 0 0 120, RGB 0 0 120)        -- the same colour to begin with
              , (Indexed 4, RGB 0 0 120)          -- an ANSI colour on one that reduces to it
              , (RGB 100 140 220, Default) ]      -- on the terminal's own background
  traverse_ (\(f, b) => putStrLn (show f ++ " on " ++ show b ++ " => "
                                  ++ show (reduceStyle Ansi16 (fgColor f (bgColor b plain)))))
            pairs
  -- at 256 colours the two keep what they reduce to
  putStrLn (show (reduceStyle Ansi256 (fgColor (RGB 100 140 220) (bgColor (RGB 0 0 120) plain))))

  putStrLn "-- what the diff writes"
  let v = the (Node ()) $ row [] [ Text (fgColor (RGB 250 128 114) plain) Truncate "a"
                 , Text (bgColor (Indexed 24) plain) Truncate "b"
                 , Text (fgColor red plain) Truncate "c" ]
  f <- render v 3 1
  traverse_ (\d => do out <- diffFramesFor d Nothing f
                      putStrLn (show d ++ ": " ++ show' out)) [TrueColor, Ansi256, Ansi16, Mono]
  -- colours that reduce to the same one are written once
  let same = the (Node ()) $ row [] [ Text (fgColor (RGB 255 0 0) plain) Truncate "x"
                    , Text (fgColor (RGB 250 5 5) plain) Truncate "y" ]
  fs <- render same 2 1
  out <- diffFramesFor Ansi16 Nothing fs
  putStrLn (show' out)

  putStrLn "-- a program is written with the depth of its environment"
  ignore (unsetEnv "NO_COLOR")
  ignore (setEnv "COLORTERM" "truecolor" True)
  putStrLn ("truecolor: " ++ wordStyle !programOutput)
  ignore (unsetEnv "COLORTERM")
  ignore (setEnv "TERM" "xterm-256color" True)
  putStrLn ("xterm-256color: " ++ wordStyle !programOutput)
  ignore (setEnv "TERM" "xterm" True)
  putStrLn ("xterm: " ++ wordStyle !programOutput)
  ignore (setEnv "NO_COLOR" "1" True)
  putStrLn ("NO_COLOR: " ++ wordStyle !programOutput)
