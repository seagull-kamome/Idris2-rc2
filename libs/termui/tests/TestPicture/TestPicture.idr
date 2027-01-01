||| Pictures without a terminal: their size in cells, the scaling, the half
||| blocks and the cells of a picture in a frame (cut, covered by a menu, on
||| the last row), the rectangles that a change is drawn by, the bytes of both
||| protocols, and the answers of a terminal told apart from keys.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Main

import Data.Buffer
import Data.IORef
import Data.List
import Data.List1
import Data.String
import TermUI.Frame
import TermUI.Graphics
import TermUI.Input
import TermUI.Layout
import TermUI.Node
import TermUI.Output
import TermUI.Picture
import TermUI.Style

%default covering

visible : String -> String
visible s = concatMap esc (unpack s)
  where
    esc : Char -> String
    esc '\ESC' = "<ESC>"
    esc c = if ord c > 126 then "<" ++ show (ord c) ++ ">" else singleton c

bytesShown : Bytes -> IO String
bytesShown o = do
  b <- contents o
  size <- rawSize b
  cs <- traverse (\i => chr . cast <$> getBits8 b i) (if size == 0 then [] else [0 .. size - 1])
  pure (pack cs)

-- Red, green, blue and white quarters.
quarters : (w, h : Len) -> IO Picture
quarters w h = newPicture w h (\x, y => case (2 * x < w, 2 * y < h) of
                                          (True, True) => (255, 0, 0)
                                          (False, True) => (0, 255, 0)
                                          (True, False) => (0, 0, 255)
                                          (False, False) => (255, 255, 255))

-- A frame as letters: the two dots of a half block, '#' for a cell of a
-- picture, the glyph otherwise.
letters : Frame -> IO ()
letters f = traverse_ line (span 0 f.frameHeight)
  where
    dot : Color -> Char
    dot (RGB 255 0 0) = 'r'
    dot (RGB 0 255 0) = 'g'
    dot (RGB 0 0 255) = 'b'
    dot (RGB 255 255 255) = 'w'
    dot Default = '.'
    dot _ = '?'

    cell : Len -> Len -> IO String
    cell y x = do
      c <- getCell f x y
      pc <- pictureCellAt f x y
      pure $ case (pc, c.glyph) of
        (Just _, _) => "##"
        (_, '\x2580') => pack [dot c.style.fg, dot c.style.bg]
        (_, '\x2584') => pack [dot c.style.bg, dot c.style.fg]
        (_, g) => pack [g, g]

    line : Len -> IO ()
    line y = do
      cs <- traverse (cell y) (span 0 f.frameWidth)
      putStrLn ("|" ++ joinBy " " cs ++ "|")

view : Picture -> Bool -> Node ()
view p menu =
  column [] ([picture 6 3 p] ++ (if menu then [box [absolute, top 1, left 2] [text "ab"]] else []))

showPatch : Patch -> String
showPatch p =
  let c = p.corner in
  show p.w ++ "x" ++ show p.h ++ " at " ++ show c.x ++ "," ++ show c.y ++ " from " ++ show c.col ++ "," ++ show c.row

bytesOf : String -> List Bits8
bytesOf = map (cast . ord) . unpack

answers : String -> IO ()
answers s =
  let (found, rest) = parseTerminal False (bytesOf s)
      (keys, _) = parseInput False (bytesOf s)
  in putStrLn (visible s ++ " -> " ++ joinBy ", " (map (either show show) found)
               ++ (if null rest then "" else " +" ++ show (length rest) ++ " waiting") ++ "; keys: " ++ show (length keys))

-- What two reads give that divide the bytes after the first `n`.
inTwo : Nat -> String -> List String
inTwo n s =
  let (first, rest) = parseTerminal False (take n (bytesOf s))
      (second, left) = parseTerminal False (rest ++ drop n (bytesOf s))
  in map (either show show) (first ++ second) ++ map show left

main : IO ()
main = do
  putStrLn "-- size"
  p <- quarters 8 8
  wide <- quarters 20 4
  putStrLn (show (map (\c => (c, pictureRows c p, pictureRows c wide)) [0, 1, 4, 10]))
  putStrLn (show (fitIn p 12 4, fitIn p 3 9, fitIn wide 10 10, fitIn wide 0 10))
  none <- quarters (-1) 3
  putStrLn (show (none.pictureWidth, pictureRows 5 none, fitIn none 5 5))

  putStrLn "-- scaling: means when smaller, the nearest when larger"
  ramp <- newPicture 4 2 (\x, y => (cast (10 * x), cast (100 * y), 7))
  traverse_ (\(w, h) => do b <- scaledTo ramp w h
                           vs <- traverse (getBits8 b) [0 .. cast (3 * w * h) - 1]
                           putStrLn (show (w, h) ++ " " ++ show vs))
            [(2, 1), (1, 2), (8, 1)]

  putStrLn "-- the same pixels have the same key"
  again <- quarters 8 8
  raw <- pictureFromRGB 8 8 p.rgb
  putStrLn (show (p.contentKey == again.contentKey, p.contentKey == raw.contentKey, p.contentKey == ramp.contentKey))
  putStrLn (show ((placedAt 6 3 p).key == (placedAt 3 6 p).key))

  putStrLn "-- dots, in the middle of 6 x 3 cells"
  letters !(render (view p False) 7 4)
  putStrLn "-- dots on a coloured box: what the picture leaves keeps its background"
  letters !(render (the (Node ()) (box [style (bgColor (RGB 0 0 255) plain)] [picture 4 1 p])) 4 1)

  let sixel = Sixel 2 4 1000
      cells = Placeholders 2 4
      frameFor : Graphics -> Node () -> IO Frame := \g, n => fst <$> renderLaidFor g n 7 4
  putStrLn "-- cells of a picture, with a menu over it"
  letters !(frameFor sixel (view p True))
  putStrLn "-- Sixel leaves the last row of the screen to dots, kitty does not"
  letters !(fst <$> renderLaidFor sixel (view p False) 7 3)
  letters !(fst <$> renderLaidFor cells (view p False) 7 3)

  putStrLn "-- what is drawn: all of it, nothing, what the menu covered"
  plainFrame <- frameFor sixel (view p False)
  menuFrame <- frameFor sixel (view p True)
  let drawn = \a, b => do u <- frameUpdate False sixel TrueColor a b
                          putStrLn (show (map showPatch (patches u.pictured)))
  drawn Nothing plainFrame
  drawn Nothing menuFrame
  drawn (Just plainFrame) plainFrame
  drawn (Just menuFrame) plainFrame
  other <- frameFor sixel (view wide False)
  drawn (Just plainFrame) other

  putStrLn "-- in tmux: nothing, all of it around the menu and again when the menu is gone, nothing for the text beside it"
  let inside = \a, b => do u <- frameUpdate True sixel TrueColor (Just a) b
                           putStrLn (show (map showPatch (patchesDown u.pictured)))
  inside plainFrame plainFrame
  inside plainFrame menuFrame
  inside menuFrame plainFrame
  let beside : String -> Node () := \s => column [] [picture 6 3 p, text s]
  inside !(frameFor sixel (beside "a")) !(frameFor sixel (beside "b"))

  putStrLn "-- a cell of kitty's: the character, its row, its column, the rest of the key"
  u <- frameUpdate False cells Ansi16 Nothing !(fst <$> renderLaidFor cells (the (Node ()) (picture 2 1 p)) 3 1)
  let key = (placedAt 2 1 p).key
      expected = "\ESC[1;1H" ++ sgr (fgColor (keyColor key) plain)
                 ++ pack (placeholder key 0 0) ++ pack (placeholder key 1 0) ++ "\ESC[0m"
  putStrLn (show (u.cells == expected))
  putStrLn (visible (pack (placeholder 0x02000000 1 0)) ++ " " ++ visible (pack (placeholder 0 296 296)))

  putStrLn "-- a picture sent to kitty"
  tiny <- quarters 2 2
  o <- newBytes
  sendPicture o 10 20 ({ key := 7 } (placedAt 2 1 tiny))
  putStrLn (visible !(bytesShown o))
  big <- quarters 60 40
  o <- newBytes
  sendPicture o 10 20 ({ key := 7 } (placedAt 6 2 big))
  s <- bytesShown o
  let parts = filter (/= "") (map (pack . drop 1 . dropWhile (/= ';') . unpack) (forget (split (== '\ESC') s)))
  putStrLn (show (map length parts) ++ " of " ++ show (60 * 40 * 4))
  o <- newBytes
  sendPicture o 10 20 ({ key := 7 } (placedAt 3 1 big))
  putStrLn (visible (pack (takeWhile (/= ';') (unpack !(bytesShown o)))))
  putStrLn (visible (forgetPictures [7, 8]))

  putStrLn "-- Sixel: a whole picture, then its lower right cell"
  eight <- quarters 4 8
  let placed = placedAt 2 2 eight
  o <- newBytes
  drawPatch o False 2 4 1000 placed (MkPatch (MkPictureCell 3 1 placed.key 0 0) 2 2)
  putStrLn (visible !(bytesShown o))
  o <- newBytes
  drawPatch o False 2 4 1000 placed (MkPatch (MkPictureCell 4 2 placed.key 1 1) 1 1)
  putStrLn (visible !(bytesShown o))
  putStrLn "-- Sixel: half grey with 8 colours is every other dot"
  grey <- newPicture 8 6 (\_, _ => (128, 128, 128))
  let placed = placedAt 1 1 grey
  o <- newBytes
  drawPatch o False 8 6 16 placed (MkPatch (MkPictureCell 0 0 placed.key 0 0) 1 1)
  putStrLn (visible !(bytesShown o))
  putStrLn "-- Sixel in tmux: every register is defined, and the image ends at a multiple of six pixels"
  grey <- newPicture 8 15 (\_, _ => (128, 128, 128))
  let placed = placedAt 1 1 grey
  o <- newBytes
  drawPatch o True 8 15 16 placed (MkPatch (MkPictureCell 0 0 placed.key 0 0) 1 1)
  putStrLn (visible !(bytesShown o))
  putStrLn "-- and where the size of a cell is the one tmux makes up, the dots are 2 x 2"
  grey <- newPicture 16 32 (\_, _ => (128, 128, 128))
  let placed = placedAt 1 1 grey
  o <- newBytes
  drawPatch o True 16 32 16 placed (MkPatch (MkPictureCell 0 0 placed.key 0 0) 1 1)
  putStrLn (visible !(bytesShown o))
  putStrLn "-- Sixel: a side over 1000 pixels is cut in two"
  long <- newPicture 1200 6 (\_, _ => (0, 0, 0))
  let placed = placedAt 120 1 long
  o <- newBytes
  drawPatch o False 10 6 1000 placed (MkPatch (MkPictureCell 0 0 placed.key 0 0) 120 1)
  putStrLn (visible !(bytesShown o))

  putStrLn "-- answers"
  answers "\ESC_Gi=31;OK\ESC\\"
  answers "\ESC_Gi=31;EINVAL:bad\ESC\\x"
  answers "\ESC[6;18;9t\ESC[?1;0;256S\ESC[?62;4;22c"
  answers "\ESC[?1;3Sq"
  answers "\ESC_Gi=31;O"
  answers "\ESC_x"
  putStrLn "-- answers cut in two at every place by the reads"
  let whole = "\ESC_Gi=31;OK\ESC\\\ESC[6;18;9t\ESC[?1;0;256S\ESC[?62;4;22c"
  putStrLn (show (filter (\n => inTwo n whole /= inTwo 0 whole) [0 .. length whole]))
  putStrLn "-- a lone Alt+_, once nothing has followed it"
  putStrLn (show (map (either show show) (fst (parseTerminal True (bytesOf "\ESC_")))))
