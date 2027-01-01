||| A canvas: a grid of cells that a program draws into with `putCell`,
||| `putString` and `fillRect` and shows with the `canvas` node, for a game or
||| anything else that paints single cells. It keeps what was drawn between
||| views, so only the changes need to be drawn. Cells are packed as in a
||| `Frame` (libs/termui/doc/design.md, "Canvas"); a canvas has no combining
||| marks, and its colours are the terminal's own where `Default`. A canvas
||| also holds pixels, two to a cell (`newPixelCanvas`, `setPixel`).
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module TermUI.Canvas

import Data.Bits
import Data.Buffer
import Data.List
import TermUI.Cell
import TermUI.Len
import TermUI.Style
import TermUI.Width

%default covering

public export
record Canvas where
  constructor MkCanvas
  canvasWidth, canvasHeight : Len
  canvasBuf : Buffer

||| A blank canvas; a negative size is 0.
export
newCanvas : Len -> Len -> IO Canvas
newCanvas w h = do
  let w' = nonneg w
      h' = nonneg h
  MkCanvas w' h' <$> newGrid w' h'

-- A cell of the canvas; nothing outside it.
store : Canvas -> Len -> Len -> Char -> Style -> IO ()
store c x y g s =
  storeCell c.canvasBuf (const (pure ())) c.canvasWidth c.canvasHeight x y g
            (packColor s.fg) (packColor s.bg) (cast s.attrs)

||| Draw a character in a cell. A wide one takes the next cell too, and is
||| a blank if that is outside the canvas. A zero-width one is not drawn.
export
putCell : Canvas -> Len -> Len -> Char -> Style -> IO ()
putCell c x y g s =
  case charWidth g of
    0 => pure ()
    2 => if x + 1 < c.canvasWidth && x >= 0
            then store c x y g s >> store c (x + 1) y continuation s
            else store c (max 0 x) y ' ' s
    _ => store c x y g s

||| Draw a string from (x, y) to the right, cut at the edges of the canvas.
export
putString : Canvas -> Len -> Len -> Style -> String -> IO ()
putString c x y s str = go x (unpack str)
  where
    go : Len -> List Char -> IO ()
    go _ [] = pure ()
    go xx (g :: rest) = putCell c xx y g s >> go (xx + charWidth g) rest

||| Fill the rectangle with its top left cell at (x, y), cut at the edges of
||| the canvas, with one character. A wide one is drawn as many times as
||| fit, a blank where one cell is left.
export
fillRect : Canvas -> (x, y, w, h : Len) -> Char -> Style -> IO ()
fillRect c x y w h g s =
  traverse_ (\yy => row yy (max 0 x)) (span (max 0 y) (min c.canvasHeight (y + h)))
  where
    right : Len
    right = min c.canvasWidth (x + w)

    row : Len -> Len -> IO ()
    row yy xx =
      when (xx < right) $
        if charWidth g == 2 && xx + 1 >= right
           then putCell c xx yy ' ' s
           else putCell c xx yy g s >> row yy (xx + max 1 (charWidth g))

||| Every cell becomes a blank in the style.
export
clear : Canvas -> Style -> IO ()
clear c = fillRect c 0 0 c.canvasWidth c.canvasHeight ' '

||| The character and style of a cell; a blank default one outside the canvas.
||| The second cell of a wide character reads as `continuation`.
export
cellAt : Canvas -> Len -> Len -> IO (Char, Style)
cellAt c x y =
  if inGrid c.canvasWidth c.canvasHeight x y
     then do
       let at = cellOffset c.canvasWidth x y
       g <- getBits32 c.canvasBuf at
       fg <- getBits32 c.canvasBuf (at + 4)
       bg <- getBits32 c.canvasBuf (at + 8)
       a <- getBits32 c.canvasBuf (at + 12)
       pure (unpackGlyph g, unpackStyle fg bg a)
     else pure (' ', settle plain)

-------------------------------------------------------------------------------
-- Pixels

-- Each cell of a canvas holds two pixels, one above the other, drawn with the
-- upper half block: its foreground is the top pixel and its background the
-- bottom one. A pixel of the terminal's own colour (`Default`) is left to the
-- background, so the cell uses the lower half block, or a blank, instead.

export
upperHalf, lowerHalf : Char
upperHalf = '\x2580'
lowerHalf = '\x2584'

||| A canvas of `w` x `h` pixels: `w` cells wide and half as many rows as
||| pixels (rounded up).
export
newPixelCanvas : (w, h : Len) -> IO Canvas
newPixelCanvas w h = newCanvas w ((nonneg h + 1) `div` 2)

||| The height of a canvas in pixels, twice its height in cells.
export
pixelHeight : Canvas -> Len
pixelHeight c = 2 * c.canvasHeight

-- The top and the bottom pixel of a cell. A cell that is not a half block (a
-- blank, or anything drawn with `putCell`) is two pixels of its background.
pixelsOf : Char -> Style -> (Color, Color)
pixelsOf g s =
  if g == upperHalf then (s.fg, s.bg)
  else if g == lowerHalf then (s.bg, s.fg)
  else (s.bg, s.bg)

-- The cell that shows the two pixels.
storePixels : Canvas -> Len -> Len -> (top, bottom : Color) -> IO ()
storePixels c x y Default Default = store c x y ' ' (MkStyle Default Default 0 0)
storePixels c x y Default b = store c x y lowerHalf (MkStyle b Default 0 0)
storePixels c x y t b = store c x y upperHalf (MkStyle t b 0 0)

||| Colour the pixel (x, y), counted in pixels from the top left; nothing
||| outside the canvas. `Default` is the terminal's own background, and
||| `Inherit` is taken as `Default`.
export
setPixel : Canvas -> (x, y : Len) -> Color -> IO ()
setPixel c x y col =
  when (inGrid c.canvasWidth (pixelHeight c) x y) $ do
    let cy = y `div` 2
        col' = if col == Inherit then Default else col
    (g, s) <- cellAt c x cy
    let (t, b) = pixelsOf g s
    if y `mod` 2 == 0 then storePixels c x cy col' b else storePixels c x cy t col'

||| The colour of the pixel (x, y); `Default` outside the canvas.
export
pixelAt : Canvas -> (x, y : Len) -> IO Color
pixelAt c x y =
  if inGrid c.canvasWidth (pixelHeight c) x y
     then do
       (g, s) <- cellAt c x (y `div` 2)
       let (t, b) = pixelsOf g s
       pure (if y `mod` 2 == 0 then t else b)
     else pure Default

||| Colour every pixel of the rectangle with its top left pixel at (x, y), cut
||| at the edges of the canvas.
export
fillPixels : Canvas -> (x, y, w, h : Len) -> Color -> IO ()
fillPixels c x y w h col =
  traverse_ (\yy => traverse_ (\xx => setPixel c xx yy col) (span (max 0 x) (min c.canvasWidth (x + w))))
            (span (max 0 y) (min (pixelHeight c) (y + h)))
