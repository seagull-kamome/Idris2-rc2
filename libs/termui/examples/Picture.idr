||| A picture in a program: as an image where the terminal can show one, as
||| half blocks elsewhere. It says which of them it is, and why if it is not an
||| image, and prints the same when it ends. Space opens a menu over the
||| picture, + and - change its size, n shows the next one and q quits.
|||
||| xterm shows images only when it is started as a terminal that has them:
||| `xterm -ti vt340 -e ./build/exec/picture`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Main

import Data.Maybe
import System
import System.Posix.Errno
import TermUI.Graphics
import TermUI.Input
import TermUI.Node
import TermUI.Picture
import TermUI.Program
import TermUI.Style
import TermUI.Terminal

%default covering

data Msg = Menu | Resize Len | Next | Shown PictureMode | Stop

record Model where
  constructor MkModel
  shown, other : Picture
  cols : Len
  menu : Bool
  mode : PictureMode
  depth : ColorDepth
  xterm : Bool

byte : Double -> Bits8
byte v = cast (the Int (cast (255 * max 0 (min 1 v))))

-- A lit ball over a sky.
ball : Len -> Len -> (Bits8, Bits8, Bits8)
ball px py =
  let x : Double := (cast px - 160) / 90
      y : Double := (cast py - 110) / 90
      d : Double := x * x + y * y
      sky : Double := cast py / 240
  in if d > 1 then (byte (0.25 + 0.6 * sky), byte (0.45 + 0.4 * sky), byte (0.95 - 0.2 * sky))
     else let z : Double := sqrt (1 - d)
              light : Double := max 0.08 (0.68 * z - 0.45 * x - 0.58 * y)
              shine : Double := pow light 24
          in (byte (0.95 * light + shine), byte (0.35 * light + shine), byte (0.25 * light + shine))

-- Every red and green, with blue in squares.
chart : Len -> Len -> (Bits8, Bits8, Bits8)
chart x y = (cast x, cast y, if (x `div` 32 + y `div` 32) `mod` 2 == 0 then 40 else 200)

-- How the pictures are shown, and the reason when they are not images.
report : Model -> List String
report m =
  case m.mode of
    Images (Sixel w h n) =>
      ["Pictures: images, by Sixel (" ++ show n ++ " colours at a time, a cell is " ++ show w ++ " x " ++ show h ++ " pixels)"]
    Images _ => ["Pictures: images, by kitty's protocol"]
    Undecided => [dots, "Why: the terminal has not answered yet"]
    HalfBlocks NotAsked => [dots, "Why: a terminal without colours and the Linux console are not asked for images"]
    HalfBlocks NoCellSize => [dots, "Why: it has Sixel, but does not tell the size of a cell in pixels"]
    HalfBlocks NoProtocol =>
      [dots, "Why: this terminal has neither Sixel nor kitty's protocol"]
        ++ (if m.xterm then ["xterm has Sixel when it is started as: xterm -ti vt340"] else [])
  where
    colours : ColorDepth -> String
    colours TrueColor = "all colours"
    colours Ansi256 = "256 colours"
    colours Ansi16 = "16 colours"
    colours Mono = "no colours"

    dots : String
    dots = "Pictures: no images, half blocks in their place (2 dots to a cell, " ++ colours m.depth ++ ")"

view : Model -> Node Msg
view m =
  let p = m.shown in
  column [padding 1, gap 1] $
    [ styled (withAttr Bold plain) "A picture (space: menu, + -: size, n: next, q: quit)"
    , column [] (map text (report m))
    , row [] [box [border Rounded] [picture m.cols (pictureRows m.cols p) p]]
    , text "Text below the picture."
    ] ++ (if m.menu
            then [box [absolute, top 8, left 8, border Single, paddingXY 2 0] [text "A menu", text "over the picture"]]
            else [])

update : Msg -> Model -> (Model, Cmd Msg)
update Menu m = ({ menu $= not } m, NoCmd)
update (Resize d) m = ({ cols := max 4 (min 120 (m.cols + d)) } m, NoCmd)
update Next m = ({ shown := m.other, other := m.shown } m, NoCmd)
update (Shown mode) m = ({ mode := mode } m, NoCmd)
update Stop m = (m, Quit)

subs : Model -> List (Sub Msg)
subs _ = [OnInput key, OnPictures Shown]
  where
    key : Input -> Maybe Msg
    key (Press (KChar ' ') _) = Just Menu
    key (Press (KChar '+') _) = Just (Resize 4)
    key (Press (KChar '-') _) = Just (Resize (-4))
    key (Press (KChar 'n') _) = Just Next
    key (Press (KChar 'q') _) = Just Stop
    key _ = Nothing

main : IO ()
main = do
  first <- newPicture 320 240 ball
  second <- newPicture 256 256 chart
  depth <- colorDepth
  -- inside tmux it is tmux that answers, and the variable is left from outside
  xterm <- (\v, tmux => isJust v && isNothing tmux) <$> getEnv "XTERM_VERSION" <*> getEnv "TMUX"
  Right end <- runProgram (MkProgram (MkModel first second 40 False Undecided depth xterm, NoCmd) update view subs)
    | Left e => putStrLn ("picture: " ++ show e)
  traverse_ putStrLn (report end)
