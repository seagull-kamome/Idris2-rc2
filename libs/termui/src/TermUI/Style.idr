||| Colours and text attributes of a terminal cell.
||| A `Style` is a plain value; the renderer turns style changes between
||| neighbouring cells into the shortest SGR sequence.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module TermUI.Style

import Data.Bits
import Data.List

%default total

-------------------------------------------------------------------------------
-- Colour

||| `Inherit` takes the colour of the parent, `Default` is the terminal's own.
public export
data Color
  = Inherit
  | Default
  | Indexed Bits8
  | RGB Bits8 Bits8 Bits8

export
Eq Color where
  Inherit == Inherit = True
  Default == Default = True
  Indexed a == Indexed b = a == b
  RGB r g b == RGB r' g' b' = r == r' && g == g' && b == b'
  _ == _ = False

export
Show Color where
  show Inherit = "Inherit"
  show Default = "Default"
  show (Indexed n) = "Indexed " ++ show n
  show (RGB r g b) = "RGB " ++ show r ++ " " ++ show g ++ " " ++ show b

public export
black, red, green, yellow, blue, magenta, cyan, white : Color
black = Indexed 0
red = Indexed 1
green = Indexed 2
yellow = Indexed 3
blue = Indexed 4
magenta = Indexed 5
cyan = Indexed 6
white = Indexed 7

||| The bright variant (indices 8..15) of an ANSI colour.
public export
bright : Color -> Color
bright (Indexed n) = if n < 8 then Indexed (n + 8) else Indexed n
bright c = c

-------------------------------------------------------------------------------
-- Colour depth

||| How many colours a terminal shows: none (`Mono`), the 16 ANSI colours, the
||| 256 of the xterm palette, or any RGB colour (`TrueColor`).
public export
data ColorDepth = Mono | Ansi16 | Ansi256 | TrueColor

depthRank : ColorDepth -> Nat
depthRank Mono = 0
depthRank Ansi16 = 1
depthRank Ansi256 = 2
depthRank TrueColor = 3

export
Eq ColorDepth where
  a == b = depthRank a == depthRank b

export
Ord ColorDepth where
  compare a b = compare (depthRank a) (depthRank b)

export
Show ColorDepth where
  show Mono = "Mono"
  show Ansi16 = "Ansi16"
  show Ansi256 = "Ansi256"
  show TrueColor = "TrueColor"

-- The RGB of each of the 16 ANSI colours, as xterm shows them.
ansi16 : List (Bits8, (Int, Int, Int))
ansi16 =
  [ (0, (0, 0, 0)), (1, (205, 0, 0)), (2, (0, 205, 0)), (3, (205, 205, 0))
  , (4, (0, 0, 238)), (5, (205, 0, 205)), (6, (0, 205, 205)), (7, (229, 229, 229))
  , (8, (127, 127, 127)), (9, (255, 0, 0)), (10, (0, 255, 0)), (11, (255, 255, 0))
  , (12, (92, 92, 255)), (13, (255, 0, 255)), (14, (0, 255, 255)), (15, (255, 255, 255)) ]

-- The levels of the 6x6x6 colour cube of the 256-colour palette.
cubeLevel : Int -> Int
cubeLevel 0 = 0
cubeLevel i = 55 + 40 * i

dist : (Int, Int, Int) -> (Int, Int, Int) -> Int
dist (r, g, b) (r', g', b') = (r - r') * (r - r') + (g - g') * (g - g') + (b - b') * (b - b')

-- The RGB of an index of the 256-colour palette.
rgbOf : Bits8 -> (Int, Int, Int)
rgbOf n =
  let i = cast {to = Int} n in
  if i < 16 then maybe (0, 0, 0) id (lookup n ansi16)
  else if i < 232 then
    let c = i - 16 in (cubeLevel (c `div` 36), cubeLevel ((c `div` 6) `mod` 6), cubeLevel (c `mod` 6))
  else let v = 8 + 10 * (i - 232) in (v, v, v)

-- The index of the 256-colour palette nearest to an RGB colour: the nearer of
-- the nearest colour of the cube and the nearest grey.
nearest256 : (Int, Int, Int) -> Bits8
nearest256 (r, g, b) =
  let (lr, lg, lb) = (level r, level g, level b)
      cube = 16 + 36 * lr + 6 * lg + lb
      avg = (r + g + b) `div` 3
      gi = if avg > 238 then 23 else max 0 ((avg - 3) `div` 10)
      gv = 8 + 10 * gi
  in if dist (r, g, b) (gv, gv, gv) < dist (r, g, b) (cubeLevel lr, cubeLevel lg, cubeLevel lb)
        then cast (232 + gi) else cast cube
  where
    level : Int -> Int
    level v = if v < 48 then 0 else if v < 115 then 1 else (v - 35) `div` 40

-- The ANSI colour for an RGB colour. The nearest by distance would make most
-- mild colours grey, so a colour keeps its hue: a grey (or a colour too dark to
-- tell) becomes the nearest of black, the two greys and white; any other the
-- ANSI colour of the nearest hue, the bright one when it is light.
nearest16 : (Int, Int, Int) -> Bits8
nearest16 (r, g, b) =
  let hi = max r (max g b)
      lo = min r (min g b)
      d = hi - lo
  in if d < 40 || hi < 48
        then fst (foldl (\best, (i, c') => if dist (r, g, b) c' < snd best then (i, dist (r, g, b) c') else best)
                        (0, dist (r, g, b) (0, 0, 0)) (filter (\e => elem (fst e) [0, 7, 8, 15]) ansi16))
        else let sector = ((hue hi d * 2 + 60) `div` 120) `mod` 6
                 base = the Bits8 $ case sector of
                          0 => 1   -- red
                          1 => 3   -- yellow
                          2 => 2   -- green
                          3 => 6   -- cyan
                          4 => 4   -- blue
                          _ => 5   -- magenta
             in if hi >= 230 then base + 8 else base
  where
    -- the hue in degrees, 0..359
    hue : Int -> Int -> Int
    hue hi d =
      let h = if hi == r then (60 * (g - b)) `div` d
              else if hi == g then 120 + (60 * (b - r)) `div` d
              else 240 + (60 * (r - g)) `div` d
      in if h < 0 then h + 360 else h

||| The colour a terminal of the depth shows for `c`: the nearest of the
||| colours it has, or its own colour (`Default`) on a `Mono` one.
export
reduceColor : ColorDepth -> Color -> Color
reduceColor TrueColor c = c
reduceColor Ansi256 (RGB r g b) = Indexed (nearest256 (cast r, cast g, cast b))
reduceColor Ansi16 (RGB r g b) = Indexed (nearest16 (cast r, cast g, cast b))
reduceColor Ansi16 (Indexed n) = if n < 16 then Indexed n else Indexed (nearest16 (rgbOf n))
reduceColor Mono (Indexed _) = Default
reduceColor Mono (RGB _ _ _) = Default
reduceColor _ c = c

-------------------------------------------------------------------------------
-- Attributes

public export
data Attr = Bold | Dim | Italic | Underline | Inverse | Strike

public export
attrBit : Attr -> Bits8
attrBit Bold = 1
attrBit Dim = 2
attrBit Italic = 4
attrBit Underline = 8
attrBit Inverse = 16
attrBit Strike = 32

public export
allAttrs : List Attr
allAttrs = [Bold, Dim, Italic, Underline, Inverse, Strike]

-------------------------------------------------------------------------------
-- Style

||| `attrs` are the attributes switched on, `attrsOff` those explicitly switched
||| off (against a parent that has them on); the rest is inherited.
public export
record Style where
  constructor MkStyle
  fg : Color
  bg : Color
  attrs : Bits8
  attrsOff : Bits8

export
Eq Style where
  MkStyle f b a o == MkStyle f' b' a' o' = a == a' && o == o' && f == f' && b == b'

export
Show Style where
  show (MkStyle f b a o) = "MkStyle (" ++ show f ++ ") (" ++ show b ++ ") " ++ show a ++ " " ++ show o

||| Everything inherited.
public export
plain : Style
plain = MkStyle Inherit Inherit 0 0

public export
fgColor : Color -> Style -> Style
fgColor c s = { fg := c } s

public export
bgColor : Color -> Style -> Style
bgColor c s = { bg := c } s

public export
withAttr : Attr -> Style -> Style
withAttr a s = { attrs := s.attrs .|. attrBit a, attrsOff := s.attrsOff .&. complement (attrBit a) } s

||| Switch an attribute off, whatever the parent has.
public export
withoutAttr : Attr -> Style -> Style
withoutAttr a s = { attrs := s.attrs .&. complement (attrBit a), attrsOff := s.attrsOff .|. attrBit a } s

public export
hasAttr : Attr -> Style -> Bool
hasAttr a s = (s.attrs .&. attrBit a) /= 0

||| `over top base`: what `top` sets wins (a colour, an attribute on or off);
||| the rest is inherited from `base`.
public export
over : Style -> Style -> Style
over top base =
  MkStyle (if top.fg == Inherit then base.fg else top.fg)
          (if top.bg == Inherit then base.bg else top.bg)
          ((base.attrs .&. complement top.attrsOff) .|. top.attrs)
          ((base.attrsOff .&. complement top.attrs) .|. top.attrsOff)

||| The style as a terminal of the depth shows it: each colour reduced to one it
||| has. On a `Mono` terminal a coloured background becomes `Inverse`, so that
||| what it marks (a selection, the item under a menu's cursor) still shows. On
||| an `Ansi16` one, text whose colour would come out as its background's (a
||| light blue on a dark blue) is moved to another colour, so that it can still
||| be read: the other shade of the colour, and for a grey the far end (black
||| or white). Two colours that were the same to begin with are left so.
export
reduceStyle : ColorDepth -> Style -> Style
reduceStyle TrueColor s = s
reduceStyle Mono s =
  let marked = case s.bg of
                 Indexed _ => True
                 RGB _ _ _ => True
                 _ => False
      s' = MkStyle (reduceColor Mono s.fg) (reduceColor Mono s.bg) s.attrs s.attrsOff
  in if marked then withAttr Inverse s' else s'
reduceStyle Ansi16 s =
  let fg = reduceColor Ansi16 s.fg
      bg = reduceColor Ansi16 s.bg
  in MkStyle (if fg == bg && s.fg /= s.bg then apart fg else fg) bg s.attrs s.attrsOff
  where
    -- Another ANSI colour for text that would be the colour of its background:
    -- the other shade of a colour, and for a grey the far end.
    apart : Color -> Color
    apart (Indexed n) =
      if n == 0 || n == 8 then Indexed 15
      else if n == 7 || n == 15 then Indexed 0
      else if n < 8 then Indexed (n + 8) else Indexed (n - 8)
    apart c = c
reduceStyle d s = MkStyle (reduceColor d s.fg) (reduceColor d s.bg) s.attrs s.attrsOff

||| `reduceStyle` for a cell whose two colours are both things to see, as the
||| two pixels of a half block are: each colour is reduced on its own, even
||| where the two come out the same.
export
reduceColors : ColorDepth -> Style -> Style
reduceColors Mono s = reduceStyle Mono s
reduceColors d s = MkStyle (reduceColor d s.fg) (reduceColor d s.bg) s.attrs s.attrsOff

||| The style of a cell: what is still inherited at the root is the terminal's
||| own, and attributes switched off are just absent.
public export
settle : Style -> Style
settle s = MkStyle (fix s.fg) (fix s.bg) s.attrs 0
  where
    fix : Color -> Color
    fix Inherit = Default
    fix c = c
