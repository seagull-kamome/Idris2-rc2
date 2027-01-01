||| A picture: a rectangle of RGB pixels that the `picture` node shows at a
||| size in cells, as an image where the terminal can show one and as half
||| blocks elsewhere (libs/termui/doc/design.md, "Pictures").
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module TermUI.Picture

import Data.Bits
import Data.Buffer
import Data.IORef
import Data.List
import TermUI.Cell
import TermUI.Len

%default covering

||| A picture does not change once it is made: what it shows is known by
||| `contentKey`. Make one with `newPicture` or `pictureFromRGB`.
public export
record Picture where
  constructor MkPicture
  pictureWidth, pictureHeight : Len
  rgb : Buffer                                  -- 3 bytes a pixel, row by row
  contentKey : Bits32
  scaledCopies : IORef (List ((Len, Len), Buffer))

bytesFor : (w, h : Len) -> Int
bytesFor w h = 3 * cast w * cast h

newPixels : (w, h : Len) -> IO Buffer
newPixels w h = do
  mb <- the (IO (Maybe Buffer)) (if bytesFor w h > 0x7fffffff then pure Nothing else newBuffer (bytesFor w h))
  let Just b = mb
    | Nothing => assert_total (idris_crash "termui: cannot allocate a picture")
  pure b

||| One step of the FNV-1a hash; two inputs that differ in one step differ.
export
mixKey : Bits32 -> Bits32 -> Bits32
mixKey h x = (h `xor` x) * 16777619

keep : (w, h : Len) -> Buffer -> IO Picture
keep w h b = MkPicture w h b <$> hash 0 2166136261 <*> newIORef []
  where
    hash : Int -> Bits32 -> IO Bits32
    hash i acc =
      if i >= bytesFor w h then pure (mixKey (mixKey acc (cast w)) (cast h)) else do
        v <- getBits8 b i
        hash (i + 1) (mixKey acc (cast v))

||| A picture of `w` x `h` pixels from the red, green and blue of each pixel
||| (x, y), counted from the top left. A negative size is 0.
export
newPicture : (w, h : Len) -> (Len -> Len -> (Bits8, Bits8, Bits8)) -> IO Picture
newPicture w0 h0 at = do
  let w = nonneg w0
      h = nonneg h0
  b <- newPixels w h
  traverse_ (\y => traverse_ (\x => store b (3 * (cast y * cast w + cast x)) (at x y)) (span 0 w)) (span 0 h)
  keep w h b
  where
    store : Buffer -> Int -> (Bits8, Bits8, Bits8) -> IO ()
    store b i (r, g, bl) = setBits8 b i r >> setBits8 b (i + 1) g >> setBits8 b (i + 2) bl

||| A picture of `w` x `h` pixels from a buffer of them: red, green and blue, a
||| byte each, row by row from the top. The buffer is copied; pixels it is too
||| short for are black.
export
pictureFromRGB : (w, h : Len) -> Buffer -> IO Picture
pictureFromRGB w0 h0 src = do
  let w = nonneg w0
      h = nonneg h0
  b <- newPixels w h
  have <- rawSize src
  copyData src 0 (min have (bytesFor w h)) b 0
  keep w h b

||| The rows a picture needs to fill `cols` columns without being distorted,
||| taking a cell to be twice as high as wide.
export
pictureRows : (cols : Len) -> Picture -> Len
pictureRows cols p =
  if p.pictureWidth <= 0 || cols <= 0 then 0
  else let (w, h) = (cast {to = Int} p.pictureWidth, cast {to = Int} p.pictureHeight)
       in cast ((h * cast cols + 2 * w - 1) `div` (2 * w))

||| The largest size that fits in `w` x `h` and keeps the proportions of the
||| picture; (0, 0) when there is nothing to show.
export
fitIn : Picture -> (w, h : Len) -> (Len, Len)
fitIn p w h =
  let (pw, ph) = (cast {to = Int} p.pictureWidth, cast {to = Int} p.pictureHeight)
      (bw, bh) = (cast {to = Int} w, cast {to = Int} h)
  in if pw <= 0 || ph <= 0 || bw <= 0 || bh <= 0 then (0, 0)
     else if pw * bh >= ph * bw then (w, cast (max 1 (ph * bw `div` pw)))
     else (cast (max 1 (pw * bh `div` ph)), h)

-- The sizes of a picture that are kept at a time.
copiesKept : Nat
copiesKept = 4

||| The pixels of the picture at another size, laid out as `rgb`: each is the
||| mean of the pixels it stands for, or the nearest one when enlarged.
export
scaledTo : Picture -> (w, h : Len) -> IO Buffer
scaledTo p w h =
  if w == p.pictureWidth && h == p.pictureHeight then pure p.rgb else do
    copies <- readIORef p.scaledCopies
    case lookup (w, h) copies of
      Just b => pure b
      Nothing => do
        b <- newPixels w h
        traverse_ (\y => traverse_ (pixel b y) (span 0 w)) (span 0 h)
        writeIORef p.scaledCopies (take copiesKept (((w, h), b) :: copies))
        pure b
  where
    -- The source pixels from `lo` up to `hi` that pixel `i` of `n` stands for.
    range : (size, n, i : Len) -> (Int, Int)
    range size n i =
      let (s, m, k) = (cast {to = Int} size, cast {to = Int} n, cast {to = Int} i)
          lo = k * s `div` m
      in (lo, max (lo + 1) ((k + 1) * s `div` m))

    sumRow : (at, to : Int) -> (r, g, b : Int) -> IO (Int, Int, Int)
    sumRow at to r g b =
      if at >= to then pure (r, g, b) else do
        r' <- getBits8 p.rgb at
        g' <- getBits8 p.rgb (at + 1)
        b' <- getBits8 p.rgb (at + 2)
        sumRow (at + 3) to (r + cast r') (g + cast g') (b + cast b')

    sumRows : (x0, x1, y, y1 : Int) -> (r, g, b : Int) -> IO (Int, Int, Int)
    sumRows x0 x1 y y1 r g b =
      if y >= y1 then pure (r, g, b) else do
        let row = y * cast p.pictureWidth
        (r', g', b') <- sumRow (3 * (row + x0)) (3 * (row + x1)) r g b
        sumRows x0 x1 (y + 1) y1 r' g' b'

    pixel : Buffer -> Len -> Len -> IO ()
    pixel dst y x = do
      let (x0, x1) = range p.pictureWidth w x
          (y0, y1) = range p.pictureHeight h y
          n = (x1 - x0) * (y1 - y0)
          at = 3 * (cast y * cast w + cast x)
      (r, g, b) <- sumRows x0 x1 y0 y1 0 0 0
      setBits8 dst at (cast (r `div` n))
      setBits8 dst (at + 1) (cast (g `div` n))
      setBits8 dst (at + 2) (cast (b `div` n))
