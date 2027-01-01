||| A picture in a program: as an image where the terminal can show one, as
||| half blocks elsewhere. Space opens a menu over it, + and - change its
||| size, n shows the next picture and q quits.
|||
||| xterm shows images only when it is started as a terminal that has them:
||| `xterm -ti vt340 -e ./build/exec/picture`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Main

import System.Posix.Errno
import TermUI.Input
import TermUI.Node
import TermUI.Picture
import TermUI.Program
import TermUI.Style

%default covering

data Msg = Menu | Resize Len | Next | Stop

record Model where
  constructor MkModel
  shown, other : Picture
  cols : Len
  menu : Bool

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

view : Model -> Node Msg
view m =
  let p = m.shown in
  column [padding 1, gap 1] $
    [ styled (withAttr Bold plain) "A picture (space: menu, + -: size, n: next, q: quit)"
    , row [] [box [border Rounded] [picture m.cols (pictureRows m.cols p) p]]
    , text "Text below the picture."
    ] ++ (if m.menu
            then [box [absolute, top 5, left 8, border Single, paddingXY 2 0] [text "A menu", text "over the picture"]]
            else [])

update : Msg -> Model -> (Model, Cmd Msg)
update Menu m = ({ menu $= not } m, NoCmd)
update (Resize d) m = ({ cols := max 4 (min 120 (m.cols + d)) } m, NoCmd)
update Next m = ({ shown := m.other, other := m.shown } m, NoCmd)
update Stop m = (m, Quit)

subs : Model -> List (Sub Msg)
subs _ = [OnInput key]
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
  Right _ <- runProgram (MkProgram (MkModel first second 40 False, NoCmd) update view subs)
    | Left e => putStrLn ("picture: " ++ show e)
  pure ()
