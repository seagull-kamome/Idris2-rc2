||| How a terminal is told to show a picture: what it can do (`Graphics`), the
||| question that finds out, and the bytes of the two protocols used, Sixel
||| and kitty's with Unicode placeholders. Why these two, and how they fit the
||| cells of a frame, is in libs/termui/doc/design.md ("Pictures").
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module TermUI.Graphics

import Data.Bits
import Data.Buffer
import Data.IORef
import Data.List
import TermUI.Cell
import TermUI.Len
import TermUI.Picture
import TermUI.Style

%default covering

||| How the terminal shows pictures. `cellW` and `cellH` are the size of a cell
||| in pixels.
public export
data Graphics : Type where
  ||| As half blocks, which any terminal shows.
  Dots : Graphics
  ||| As Sixel images, each with at most `registers` colours.
  Sixel : (cellW, cellH : Len) -> (registers : Nat) -> Graphics
  ||| By kitty's protocol, with characters that stand for the cells of a picture.
  Placeholders : (cellW, cellH : Len) -> Graphics

export
Eq Graphics where
  Dots == Dots = True
  Sixel w h n == Sixel w' h' n' = w == w' && h == h' && n == n'
  Placeholders w h == Placeholders w' h' = w == w' && h == h'
  _ == _ = False

||| Why pictures are half blocks.
public export
data NoImages
  = NotAsked       -- the terminal has no colours, or is the Linux console, which is not asked
  | NoProtocol     -- it has neither Sixel nor kitty's protocol
  | NoCellSize     -- it has Sixel, but does not tell how many pixels a cell has

||| How the pictures of a program are shown, as `OnPictures` tells it.
public export
data PictureMode
  = Undecided                 -- half blocks: no picture yet, or the terminal has not answered
  | HalfBlocks NoImages
  | Images Graphics           -- never `Dots`

export
Eq NoImages where
  NotAsked == NotAsked = True
  NoProtocol == NoProtocol = True
  NoCellSize == NoCellSize = True
  _ == _ = False

export
Eq PictureMode where
  Undecided == Undecided = True
  HalfBlocks a == HalfBlocks b = a == b
  Images a == Images b = a == b
  _ == _ = False

||| A picture in a frame: the one whose cells carry `key`, `cols` x `rows` of them.
public export
record Placed where
  constructor MkPlaced
  key : Bits32
  cols, rows : Len
  shown : Picture

||| What the cells of a picture shown at a size carry, and the number kitty
||| knows it by, which may not be 0.
export
placedAt : (cols, rows : Len) -> Picture -> Placed
placedAt c r p =
  let k = mixKey (mixKey p.contentKey (cast c)) (cast r)
  in MkPlaced (if k == 0 then 1 else k) c r p

||| The place of a picture inside its box of `w` x `h` pixels (or other units),
||| as large as fits and centred: left, top, width and height.
export
placeIn : Picture -> (w, h : Len) -> (Len, Len, Len, Len)
placeIn p w h =
  let (fw, fh) = fitIn p w h in ((w - fw) `div` 2, (h - fh) `div` 2, fw, fh)

-------------------------------------------------------------------------------
-- Bytes: output that grows. A picture is too long for a `String` that is
-- turned into a list on its way out.

export
record Bytes where
  constructor MkBytes
  store : IORef Buffer
  used : IORef Int

allocate : Int -> IO Buffer
allocate n = do
  Just b <- newBuffer n
    | Nothing => assert_total (idris_crash "termui: cannot allocate the output of a picture")
  pure b

export
newBytes : IO Bytes
newBytes = MkBytes <$> (allocate 4096 >>= newIORef) <*> newIORef 0

byte : Bytes -> Bits8 -> IO ()
byte o v = do
  n <- readIORef o.used
  b <- readIORef o.store
  size <- rawSize b
  if n < size then setBits8 b n v else do
    b' <- allocate (2 * size)
    copyData b 0 n b' 0
    setBits8 b' n v
    writeIORef o.store b'
  writeIORef o.used (n + 1)

||| Append ASCII characters.
export
ascii : Bytes -> String -> IO ()
ascii o s = traverse_ (byte o . cast . ord) (unpack s)

||| What has been appended, in a buffer of that size.
export
contents : Bytes -> IO Buffer
contents o = do
  n <- readIORef o.used
  b <- readIORef o.store
  out <- allocate n
  copyData b 0 n out 0
  pure out

-------------------------------------------------------------------------------
-- Asking the terminal

||| Asks what the terminal can do: whether it knows kitty's protocol, the
||| pixels of a cell, the colour registers of Sixel and the device attributes.
||| Every terminal answers the last one, so what has not been answered by then
||| is not there. tmux is not asked about kitty's protocol: it takes that
||| question for the title of its window.
export
graphicsQuery : (tmux : Bool) -> String
graphicsQuery tmux =
  (if tmux then "" else "\ESC_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\ESC\\") ++ "\ESC[16t\ESC[?1;1;0S\ESC[c"

||| The attribute by which a terminal says that it has Sixel.
export
sixelAttribute : Nat
sixelAttribute = 4

-------------------------------------------------------------------------------
-- Kitty's protocol

-- The marks that number the rows and columns of a placeholder, from 0
-- (rowcolumn-diacritics.txt of the protocol), as inclusive ranges.
numberMarks : List (Int, Int)
numberMarks =
  [ (0x0305, 0x0305), (0x030D, 0x030E), (0x0310, 0x0310), (0x0312, 0x0312), (0x033D, 0x033F)
  , (0x0346, 0x0346), (0x034A, 0x034C), (0x0350, 0x0352), (0x0357, 0x0357), (0x035B, 0x035B)
  , (0x0363, 0x036F), (0x0483, 0x0487), (0x0592, 0x0595), (0x0597, 0x0599), (0x059C, 0x05A1)
  , (0x05A8, 0x05A9), (0x05AB, 0x05AC), (0x05AF, 0x05AF), (0x05C4, 0x05C4), (0x0610, 0x0617)
  , (0x0657, 0x065B), (0x065D, 0x065E), (0x06D6, 0x06DC), (0x06DF, 0x06E2), (0x06E4, 0x06E4)
  , (0x06E7, 0x06E8), (0x06EB, 0x06EC), (0x0730, 0x0730), (0x0732, 0x0733), (0x0735, 0x0736)
  , (0x073A, 0x073A), (0x073D, 0x073D), (0x073F, 0x0741), (0x0743, 0x0743), (0x0745, 0x0745)
  , (0x0747, 0x0747), (0x0749, 0x074A), (0x07EB, 0x07F1), (0x07F3, 0x07F3), (0x0816, 0x0819)
  , (0x081B, 0x0823), (0x0825, 0x0827), (0x0829, 0x082D), (0x0951, 0x0951), (0x0953, 0x0954)
  , (0x0F82, 0x0F83), (0x0F86, 0x0F87), (0x135D, 0x135F), (0x17DD, 0x17DD), (0x193A, 0x193A)
  , (0x1A17, 0x1A17), (0x1A75, 0x1A7C), (0x1B6B, 0x1B6B), (0x1B6D, 0x1B73), (0x1CD0, 0x1CD2)
  , (0x1CDA, 0x1CDB), (0x1CE0, 0x1CE0), (0x1DC0, 0x1DC1), (0x1DC3, 0x1DC9), (0x1DCB, 0x1DCC)
  , (0x1DD1, 0x1DE6), (0x1DFE, 0x1DFE), (0x20D0, 0x20D1), (0x20D4, 0x20D7), (0x20DB, 0x20DC)
  , (0x20E1, 0x20E1), (0x20E7, 0x20E7), (0x20E9, 0x20E9), (0x20F0, 0x20F0), (0x2CEF, 0x2CF1)
  , (0x2DE0, 0x2DFF), (0xA66F, 0xA66F), (0xA67C, 0xA67D), (0xA6F0, 0xA6F1), (0xA8E0, 0xA8F1)
  , (0xAAB0, 0xAAB0), (0xAAB2, 0xAAB3), (0xAAB7, 0xAAB8), (0xAABE, 0xAABF), (0xAAC1, 0xAAC1)
  , (0xFE20, 0xFE26), (0x10A0F, 0x10A0F), (0x10A38, 0x10A38), (0x1D185, 0x1D189)
  , (0x1D1AA, 0x1D1AD), (0x1D242, 0x1D244) ]

||| The most rows or columns a picture can have: as many as there are marks.
public export
maxPictureCells : Len
maxPictureCells = 297

numberMark : Int -> Char
numberMark = go numberMarks
  where
    go : List (Int, Int) -> Int -> Char
    go [] _ = ' '
    go ((lo, hi) :: rest) n = if n <= hi - lo then chr (lo + n) else go rest (n - (hi - lo + 1))

||| The foreground colour of the cells of a picture, which carries the lower
||| three bytes of its key and so must reach the terminal as it is.
export
keyColor : Bits32 -> Color
keyColor key = RGB (cast (shiftR key 16)) (cast (shiftR key 8)) (cast key)

||| The characters that show one cell of a picture, in the colour `keyColor`.
export
placeholder : (key : Bits32) -> (col, row : Len) -> List Char
placeholder key col row =
  ['\x10EEEE', numberMark (cast row), numberMark (cast col), numberMark (cast (shiftR key 24))]

base64Digit : Bits32 -> Bits8
base64Digit v =
  let n = cast {to = Bits8} (v .&. 63) in
  if n < 26 then n + 65
  else if n < 52 then n + 71
  else if n < 62 then n - 4
  else if n == 62 then 43 else 47

||| Give the terminal a picture for the cells that carry its key. It is sent no
||| larger than the cells show it.
export
sendPicture : Bytes -> (cellW, cellH : Len) -> Placed -> IO ()
sendPicture o cw ch pl = do
  let p = pl.shown
      (_, _, fw, fh) = placeIn p (pl.cols * cw) (pl.rows * ch)
      (w, h) = if fw < p.pictureWidth then (fw, fh) else (p.pictureWidth, p.pictureHeight)
  when (w > 0 && h > 0) $ do
    px <- scaledTo p w h
    ascii o ("\ESC_Ga=T,U=1,q=2,i=" ++ show pl.key ++ ",f=24,s=" ++ show w ++ ",v=" ++ show h
             ++ ",c=" ++ show pl.cols ++ ",r=" ++ show pl.rows ++ ",")
    chunks px 0 (3 * cast w * cast h)
  where
    -- 3072 bytes make the 4096 characters a chunk may have.
    chunkBytes : Int
    chunkBytes = 3072

    -- Three bytes, a pixel, make four characters.
    encode : Buffer -> (at, to : Int) -> IO ()
    encode b at to =
      when (at < to) $ do
        r <- getBits8 b at
        g <- getBits8 b (at + 1)
        bl <- getBits8 b (at + 2)
        let v = shiftL (cast {to = Bits32} r) 16 .|. shiftL (cast g) 8 .|. cast bl
        byte o (base64Digit (shiftR v 18))
        byte o (base64Digit (shiftR v 12))
        byte o (base64Digit (shiftR v 6))
        byte o (base64Digit v)
        encode b (at + 3) to

    chunks : Buffer -> (at, size : Int) -> IO ()
    chunks b at size = do
      let to = min size (at + chunkBytes)
          more = to < size
      when (at > 0) $ ascii o "\ESC_G"
      ascii o (if more then "m=1;" else "m=0;")
      encode b at to
      ascii o "\ESC\\"
      when more $ chunks b to size

||| Let the terminal forget pictures it was given.
export
forgetPictures : List Bits32 -> String
forgetPictures = concatMap (\k => "\ESC_Ga=d,d=I,q=2,i=" ++ show k ++ "\ESC\\")

-------------------------------------------------------------------------------
-- Sixel

||| A cell of the screen that shows cell (`col`, `row`) of a picture.
public export
record PictureCell where
  constructor MkPictureCell
  x, y : Len
  key : Bits32
  col, row : Len

||| A rectangle of `w` x `h` such cells; the record of its top left one.
public export
record Patch where
  constructor MkPatch
  corner : PictureCell
  w, h : Len

||| The cells as few rectangles; they come row by row, from the left.
export
patches : List PictureCell -> List Patch
patches = stack [] . runs
  where
    runs : List PictureCell -> List Patch
    runs = foldr join []
      where
        join : PictureCell -> List Patch -> List Patch
        join c ps@(p :: rest) =
          let d = p.corner in
          if d.y == c.y && d.x == c.x + 1 && d.key == c.key && d.row == c.row && d.col == c.col + 1
             then MkPatch c (p.w + 1) 1 :: rest
             else MkPatch c 1 1 :: ps
        join c [] = [MkPatch c 1 1]

    below : Patch -> Patch -> Bool
    below r p =
      let (c, d) = (p.corner, r.corner) in
      d.y == c.y + p.h && d.x == c.x && r.w == p.w && d.key == c.key
        && d.col == c.col && d.row == c.row + p.h

    -- Put each run under the patch it goes on with.
    stack : List Patch -> List Patch -> List Patch
    stack done [] = done
    stack done (r :: rest) = stack (add done) rest
      where
        add : List Patch -> List Patch
        add [] = [r]
        add (p :: ps) = if below r p then { h := p.h + 1 } p :: ps else p :: add ps

||| The cells as few rectangles that go on down as far as they can: in tmux, where
||| a few lines of dots can be missing at the lower end of each.
export
patchesDown : List PictureCell -> List Patch
patchesDown = map (\p => MkPatch (turn p.corner) p.h p.w) . patches . sortBy (\a, b => compare (a.y, a.x) (b.y, b.x)) . map turn
  where
    turn : PictureCell -> PictureCell
    turn c = MkPictureCell c.y c.x c.key c.row c.col

||| The registers used in tmux. It says that it has 1024, but the terminal
||| around it gets the image, and many have 256 and take the numbers modulo that.
export
tmuxRegisters : Num a => a
tmuxRegisters = 256

-- xterm draws no larger image by default (its resource maxGraphicSize).
maxSide : Len
maxSide = 1000

||| Draw a patch of a picture where it is on the screen. Each colour channel
||| has as many levels as the registers allow for all three, and the levels
||| between are dithered by position, so that patches drawn at different
||| times meet without a seam.
|||
||| tmux takes an image to end at a multiple of six pixels and may fill the
||| rest of the row of cells it ends in, so there it ends at the last multiple.
export
drawPatch : Bytes -> (tmux : Bool) -> (cellW, cellH : Len) -> (registers : Nat) -> Placed -> Patch -> IO ()
drawPatch o tmux cw ch registers pl patch = do
  let (left, top, fw, fh) = placeIn pl.shown (pl.cols * cw) (pl.rows * ch)
  when (fw > 0 && fh > 0) $ do
    px <- scaledTo pl.shown fw fh
    bayer <- thresholds
    traverse_ (\(dx, w) => traverse_ (\(dy, h) => tile px bayer left top fw fh dx dy w h)
                                     (pieces patch.h rows))
              (pieces patch.w (max 1 (maxSide `div` cw)))
  where
    -- as many as end at a multiple of six pixels
    rows : Len
    rows = let most = maxSide `div` ch in if most >= 6 then most - most `mod` 6 else max 1 most

    -- A cell of 16 x 32 is what tmux says when it does not know. It makes the
    -- image about half as wide and high then by leaving dots out, which would
    -- tear the pattern of single dots to stripes.
    grain : Int
    grain = if tmux && cw == 16 && ch == 32 then 2 else 1

    pieces : (size, most : Len) -> List (Len, Len)
    pieces size most = go 0
      where
        go : Len -> List (Len, Len)
        go at = if at >= size then [] else (at, min most (size - at)) :: go (at + most)

    levels : Int
    levels = go 10
      where
        go : Int -> Int
        go n = if n <= 2 || n * n * n <= cast registers then n else go (n - 1)

    -- The 8 x 8 Bayer matrix.
    thresholds : IO Buffer
    thresholds = do
      b <- allocate 64
      traverse_ (\i => setBits8 b i (value (i .&. 7) (shiftR i 3))) [0 .. 63]
      pure b
      where
        value : Int -> Int -> Bits8
        value x y =
          let d = x `xor` y
              bit = \v, n => (v `div` n) `mod` 2
          in cast (bit d 1 * 32 + bit y 1 * 16 + bit d 2 * 8 + bit y 2 * 4 + bit d 4 * 2 + bit y 4)

    tile : (px, bayer : Buffer) -> (left, top, fw, fh : Len) -> (dx, dy, w, h : Len) -> IO ()
    tile px bayer left top fw fh dx dy tw th = do
      let n = levels
          wide = cast {to = Int} (tw * cw)
          whole = cast {to = Int} (th * ch)
          high = if tmux && whole >= 6 then whole - whole `mod` 6 else whole
          -- where the tile begins in the fitted picture
          x0 = cast {to = Int} ((patch.corner.col + dx) * cw - left)
          y0 = cast {to = Int} ((patch.corner.row + dy) * ch - top)
      -- for each colour, the six dots below each other at each column of a band
      masks <- allocate (n * n * n * wide)
      defined <- allocate (n * n * n)
      ascii o ("\ESC[" ++ show (patch.corner.y + dy + 1) ++ ";" ++ show (patch.corner.x + dx + 1) ++ "H"
               ++ "\ESCP0;1;0q\"1;1;" ++ show wide ++ ";" ++ show high)
      -- tmux passes a register left out on with a colour that makes xterm refuse the image
      when (n * n * n <= tmuxRegisters) $ traverse_ (\c => define n c >> setBits8 defined c 2) [0 .. n * n * n - 1]
      bands n wide high x0 y0 masks defined 0
      ascii o "\ESC\\"
      where
        colourAt : (n, x, y : Int) -> IO Int
        colourAt n x y = do
          let at = 3 * (y * cast fw + x)
          r <- getBits8 px at
          g <- getBits8 px (at + 1)
          b <- getBits8 px (at + 2)
          t <- getBits8 bayer (((y `div` grain) .&. 7) * 8 + ((x `div` grain) .&. 7))
          let level = \v => (cast {from = Bits8} {to = Int} v * (n - 1) * 64 + 255 * cast t + 127) `div` 16320
          pure ((level r * n + level g) * n + level b)

        -- The bit of a dot in the character of a column of six.
        dot : Int -> Bits8
        dot 0 = 1
        dot 1 = 2
        dot 2 = 4
        dot 3 = 8
        dot 4 = 16
        dot _ = 32

        -- The colours of a band, each once; their dots go to `masks`.
        collect : (n, wide, high, x0, y0 : Int) -> Buffer -> Buffer -> (band, x, dy : Int) -> List Int -> IO (List Int)
        collect n wide high x0 y0 masks seen band x dy found =
          if x >= wide then pure found
          else if dy >= 6 || band + dy >= high then collect n wide high x0 y0 masks seen band (x + 1) 0 found
          else do
            let (sx, sy) = (x0 + x, y0 + band + dy)
            if sx < 0 || sy < 0 || sx >= cast fw || sy >= cast fh
               then collect n wide high x0 y0 masks seen band x (dy + 1) found
               else do
                 c <- colourAt n sx sy
                 m <- getBits8 masks (c * wide + x)
                 setBits8 masks (c * wide + x) (m .|. dot dy)
                 s <- getBits8 seen c
                 if (s .&. 1) /= 0
                    then collect n wide high x0 y0 masks seen band x (dy + 1) found
                    else do
                      setBits8 seen c (s .|. 1)
                      collect n wide high x0 y0 masks seen band x (dy + 1) (c :: found)

        run : Int -> Bits8 -> IO ()
        run count v = do
          let char = v + 63
          if count > 3 then ascii o ("!" ++ show count) >> byte o char
             else traverse_ (const (byte o char)) [1 .. count]

        -- The dots of a colour, which are cleared; blanks at the end are left out.
        line : (at, to : Int) -> Buffer -> (count : Int) -> Bits8 -> IO ()
        line at to masks count v =
          if at >= to then when (v /= 0) (run count v) else do
            m <- getBits8 masks at
            when (m /= 0) $ setBits8 masks at 0
            if m == v then line (at + 1) to masks (count + 1) v
               else when (count > 0) (run count v) >> line (at + 1) to masks 1 m

        define : (n, c : Int) -> IO ()
        define n c =
          let share = \v => show ((v * 100 + (n - 1) `div` 2) `div` (n - 1))
          in ascii o ("#" ++ show c ++ ";2;" ++ share (c `div` (n * n)) ++ ";" ++ share ((c `div` n) `mod` n)
                      ++ ";" ++ share (c `mod` n))

        colour : (n, wide : Int) -> Buffer -> Buffer -> Int -> IO ()
        colour n wide masks seen c = do
          s <- getBits8 seen c
          setBits8 seen c 2
          when ((s .&. 2) == 0) $ define n c
          ascii o ("#" ++ show c)
          line (c * wide) ((c + 1) * wide) masks 0 0

        bands : (n, wide, high, x0, y0 : Int) -> Buffer -> Buffer -> (band : Int) -> IO ()
        bands n wide high x0 y0 masks seen band =
          when (band < high) $ do
            when (band > 0) $ ascii o "-"
            found <- collect n wide high x0 y0 masks seen band 0 0 []
            traverse_ (\(i, c) => when (i > 0) (ascii o "$") >> colour n wide masks seen c)
                      (zip [0 .. length found] found)
            bands n wide high x0 y0 masks seen (band + 6)
