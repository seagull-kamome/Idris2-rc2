||| Pixels on a canvas: two to a cell with half blocks. What is set reads back,
||| a pixel of the terminal's own colour leaves the background showing, text
||| drawn in a cell counts as two pixels of its background, and what the
||| frame and the diff show of them.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Main

import Data.List
import Data.String
import TermUI.Canvas
import TermUI.Frame
import TermUI.Node
import TermUI.Output
import TermUI.Style

%default covering

show' : String -> String
show' s = concatMap esc (unpack s)
  where
    esc : Char -> String
    esc '\ESC' = "<ESC>"
    esc c = singleton c

dump : Canvas -> IO ()
dump c = do
  f <- render (the (Node ()) (canvas c)) c.canvasWidth c.canvasHeight
  ls <- frameLines f
  traverse_ (\l => putStrLn ("|" ++ l ++ "|")) ls

-- The pixels as letters: . for the terminal's own colour, r g b for red,
-- green, blue, ? for anything else.
pixelRows : Canvas -> IO ()
pixelRows c =
  traverse_ (\y => do cs <- traverse (\x => letter <$> pixelAt c x y) (span 0 c.canvasWidth)
                      putStrLn (pack cs))
            (span 0 (pixelHeight c))
  where
    letter : Color -> Char
    letter Default = '.'
    letter (RGB 255 0 0) = 'r'
    letter (RGB 0 255 0) = 'g'
    letter (RGB 0 0 255) = 'b'
    letter _ = '?'

r, g, b : Color
r = RGB 255 0 0
g = RGB 0 255 0
b = RGB 0 0 255

main : IO ()
main = do
  putStrLn "-- size"
  c <- newPixelCanvas 4 5
  putStrLn (show (c.canvasWidth, c.canvasHeight, pixelHeight c))
  e <- newPixelCanvas (-1) (-3)
  putStrLn (show (e.canvasWidth, e.canvasHeight, pixelHeight e))

  putStrLn "-- pixels read back"
  setPixel c 0 0 r
  setPixel c 0 1 g
  setPixel c 1 0 b
  setPixel c 2 1 r
  setPixel c 3 5 g
  -- outside: nothing
  setPixel c 4 0 r
  setPixel c 0 6 r
  setPixel c (-1) 0 r
  pixelRows c
  putStrLn (show !(pixelAt c 9 9))

  putStrLn "-- the cells: top and bottom, top only, bottom only"
  traverse_ (\x => do (gl, s) <- cellAt c x 0
                      putStrLn (show (ord gl) ++ " " ++ show s.fg ++ " / " ++ show s.bg)) [0, 1, 2, 3]
  dump c

  putStrLn "-- set back to the terminal's colour"
  setPixel c 0 0 Default
  setPixel c 0 1 Inherit
  (g0, _) <- cellAt c 0 0
  putStrLn (show (ord g0))

  putStrLn "-- a cell with text is two pixels of its background"
  putCell c 0 1 'x' (bgColor b (fgColor r plain))
  putStrLn (show !(pixelAt c 0 2) ++ " " ++ show !(pixelAt c 0 3))
  setPixel c 0 2 g
  putStrLn (show !(pixelAt c 0 2) ++ " " ++ show !(pixelAt c 0 3))

  putStrLn "-- a rectangle, cut at the edges"
  f <- newPixelCanvas 3 4
  fillPixels f 1 1 5 5 b
  fillPixels f (-2) (-2) 3 3 r
  pixelRows f

  putStrLn "-- what the diff writes"
  d <- newPixelCanvas 2 2
  setPixel d 0 0 r
  setPixel d 0 1 b
  setPixel d 1 1 g
  fr <- render (the (Node ()) (canvas d)) 2 1
  out <- diffFramesFor TrueColor Nothing fr
  putStrLn (show' out)
  out16 <- diffFramesFor Ansi16 Nothing fr
  putStrLn (show' out16)
  -- two pixels that come out the same colour at 16 colours stay the same:
  -- they are not text on a background
  p <- newPixelCanvas 1 2
  setPixel p 0 0 (RGB 100 140 220)
  setPixel p 0 1 (RGB 0 0 120)
  fp <- render (the (Node ()) (canvas p)) 1 1
  putStrLn (show' !(diffFramesFor Ansi16 Nothing fp))
