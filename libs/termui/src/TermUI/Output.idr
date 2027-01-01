||| Turns the difference between two frames into the terminal output that
||| transforms the screen from one to the other.
||| Cursor moves and SGR sequences are emitted only when needed; the whole
||| update is one string, meant to be written with a single write(2).
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module TermUI.Output

import Control.ANSI.CSI
import Data.IORef
import Data.List
import Data.Maybe
import Data.SortedMap
import TermUI.Frame
import TermUI.Graphics
import TermUI.Len
import TermUI.Style
import TermUI.Width

%default covering

-------------------------------------------------------------------------------
-- SGR

colorCode : (base : Nat) -> (bright : Nat) -> (ext : Nat) -> Color -> String
colorCode _ _ _ Inherit = ""
colorCode _ _ _ Default = ""
colorCode base br ext (Indexed n) =
  let i = cast {to = Nat} n in
  if i < 8 then ";" ++ show (base + i)
  else if i < 16 then ";" ++ show (br + i `minus` 8)
  else ";" ++ show ext ++ ";5;" ++ show i
colorCode _ _ ext (RGB r g b) =
  ";" ++ show ext ++ ";2;" ++ show r ++ ";" ++ show g ++ ";" ++ show b

attrCode : Attr -> String
attrCode Bold = ";1"
attrCode Dim = ";2"
attrCode Italic = ";3"
attrCode Underline = ";4"
attrCode Inverse = ";7"
attrCode Strike = ";9"

||| The sequence that sets exactly `s`, whatever was set before.
export
sgr : Style -> String
sgr s =
  "\ESC[0"
    ++ concatMap attrCode (filter (\a => hasAttr a s) allAttrs)
    ++ colorCode 30 90 38 s.fg
    ++ colorCode 40 100 48 s.bg
    ++ "m"

-------------------------------------------------------------------------------
-- Diff

record St where
  constructor MkSt
  graphics : Graphics
  depth : ColorDepth
  out : List String
  pictured : List PictureCell       -- the cells of pictures written, the last first
  cursor : Maybe (Len, Len)
  current : Maybe Style

glyphWidth : Char -> Len
glyphWidth c = max 1 (charWidth c)

-- A character of the Block Elements (U+2580 to U+259F).
isBlock : Char -> Bool
isBlock g = ord g >= 0x2580 && ord g <= 0x259F

-- Write a cell that shows `chars` in a style the terminal has.
emit : (fw, x, y, width : Len) -> St -> List Char -> Style -> St
emit fw x y width st chars shown =
  let moved = if st.cursor == Just (x, y) then [] else [cursorMove (cast (y + 1)) (cast (x + 1))]
      styled = if st.current == Just shown then [] else [sgr shown]
      next = x + width
  in { out := pack chars :: styled ++ moved ++ st.out
     , cursor := if next >= fw then Nothing else Just (next, y)
     , current := Just shown } st

emitCell : Len -> Len -> Len -> St -> Cell -> St
emitCell fw x y st c =
  -- block elements (the half blocks of pixels) show both colours as shapes
  let shown = if isBlock c.glyph then reduceColors st.depth c.style else reduceStyle st.depth c.style
  in emit fw x y (glyphWidth c.glyph) st (c.glyph :: c.combining) shown

-- Write a cell of a picture: the characters that kitty puts it in place of, or
-- a blank for a picture that is drawn over it.
emitPicture : Len -> Len -> Len -> St -> PictureCell -> Style -> St
emitPicture fw x y st pc s =
  let shown = reduceStyle st.depth s
      noted = { pictured $= (pc ::) } st
  in case st.graphics of
       Placeholders _ _ =>
         emit fw x y 1 noted (placeholder pc.key pc.col pc.row) ({ fg := keyColor pc.key } shown)
       _ => emit fw x y 1 noted [' '] shown

-- The output for the cells of `next` that are not as `prev` shows them (nothing
-- is shown if `prev` is `Nothing`), written from the state `start`, and the
-- cells of pictures among them. The cells of the pictures `again` are written
-- even where they are the same.
diffCore : (again : List Bits32) -> Maybe Frame -> Frame -> St -> IO (String, List PictureCell)
diffCore again prev next start = do
  st <- goRows (span 0 next.frameHeight) start
  pure (if null st.out then "" else concat (reverse ("\ESC[0m" :: st.out)), reverse st.pictured)
  where
    goCols : Len -> Len -> St -> IO St
    goCols y x st =
      if x >= next.frameWidth then pure st else do
        g <- glyphAt next x y
        if g == continuation then goCols y (x + 1) st else do
          same <- maybe (blankAt next x y) (\p => sameAt p next x y) prev
          pc <- if same && null again then pure Nothing else pictureCellAt next x y
          st' <- if same && not (maybe False (\p => elem p.key again) pc) then pure st else do
            c <- getCell next x y
            pure (maybe (emitCell next.frameWidth x y st c)
                        (\p => emitPicture next.frameWidth x y st p c.style) pc)
          goCols y (x + glyphWidth g) st'

    goRows : List Len -> St -> IO St
    goRows [] st = pure st
    goRows (y :: ys) st = goCols y 0 st >>= goRows ys

-- The pictures of `next` that have a changed cell or had one.
touched : (prev, next : Frame) -> IO (List Bits32)
touched prev next =
  nub . concat . concat <$> traverse (\y => traverse (at y) (span 0 next.frameWidth)) (span 0 next.frameHeight)
  where
    keyIn : Frame -> Len -> Len -> IO (List Bits32)
    keyIn f x y = maybe [] (\c => [c.key]) <$> pictureCellAt f x y

    at : Len -> Len -> IO (List Bits32)
    at y x = do
      same <- sameAt prev next x y
      if same then pure [] else (++) <$> keyIn prev x y <*> keyIn next x y

-- How a row of `next` and the row `k` below it in `prev` compare.
data Match = NoMatch | BlankMatch | RowMatch

-- The first and the last row of the longest run of matching rows (blank rows
-- may be inside it but do not count and do not end it), and how many of them
-- are not blank.
longestRun : List Match -> (Len, Len, Nat)
longestRun = go 0 Nothing (0, 0, 0)
  where
    -- `run`: the first and the last non-blank row of the run so far and their count
    better : (Len, Len, Nat) -> (Len, Len, Nat) -> (Len, Len, Nat)
    better (s, e, n) (s', e', n') = if n' > n then (s', e', n') else (s, e, n)

    close : Maybe (Len, Len, Nat) -> (Len, Len, Nat) -> (Len, Len, Nat)
    close Nothing best = best
    close (Just r) best = better best r

    go : (i : Len) -> (run : Maybe (Len, Len, Nat)) -> (best : (Len, Len, Nat)) -> List Match -> (Len, Len, Nat)
    go _ run best [] = close run best
    go i run best (RowMatch :: rest) =
      go (i + 1) (Just (case run of
                          Nothing => (i, i, 1)
                          Just (s, _, n) => (s, i, S n))) best rest
    go i run best (BlankMatch :: rest) = go (i + 1) run best rest
    go i run best (NoMatch :: rest) = go (i + 1) Nothing (close run best) rest

-- The rows (top, bottom) to scroll for a shift `k`: the longest run of rows of
-- `next` that are the rows `k` below them in `prev`, and the rows that come in.
regionFor : (h : Len) -> (hp, hn : SortedMap Len Bits64) -> (k : Len) -> Maybe (Len, Len, Len)
regionFor h hp hn k =
  let matches = \y => if y + k < 0 || y + k >= h || SortedMap.lookup y hn /= SortedMap.lookup (y + k) hp then NoMatch
                       else if SortedMap.lookup y hn == Just emptyRowHash then BlankMatch else RowMatch
      (start, end, n) = longestRun (map matches (span 0 h))
  in if n < 3 then Nothing
     else if k > 0 then Just (start, end + k, k)
     else Just (start + k, end, k)

-- Where the rows of `next` are rows of `prev` that have moved up or down by the
-- same number of rows: for each such shift (the two that most rows agree on), the
-- rows `(top, bottom)` a terminal has to scroll and the shift `k` (up is
-- positive). Rows are compared by their hash but for the last column and the
-- marks; rows with nothing in them do not count, and fewer than 3 rows are not
-- worth a scroll. Only the longest run of rows is scrolled.
scrolls : Frame -> Frame -> IO (List (Len, Len, Len))
scrolls prev next = do
  let rows = span 0 next.frameHeight
  hp <- traverse (rowHash prev) rows
  hn <- traverse (rowHash next) rows
  let prevRows = foldl (\acc, (y, hy) => SortedMap.insertWith (++) hy [y] acc) SortedMap.empty (zip rows hp)
      votes = foldl (\acc, (y, hy) =>
                       if hy == emptyRowHash then acc
                       else foldl (\acc', y' => if y' == y then acc' else SortedMap.insertWith (+) (y' - y) (the Nat 1) acc')
                                  acc (fromMaybe [] (SortedMap.lookup hy prevRows)))
                    SortedMap.empty (zip rows hn)
      ranked = take 2 (sortBy (\a, b => compare (snd b) (snd a)) (filter (\(_, n) => n >= 3) (SortedMap.toList votes)))
      mapOf = \hs => SortedMap.fromList (zip rows hs)
  pure (mapMaybe (regionFor next.frameHeight (mapOf hp) (mapOf hn) . fst) ranked)

-- The size of the output, in characters, from which a scroll is looked for.
searchFrom : Nat
searchFrom = 192

||| What to write to turn the screen showing one frame into another.
public export
record Update where
  constructor MkUpdate
  erase : String                  -- empties the screen first, where it has to be drawn anew
  cells : String
  pictured : List PictureCell     -- the cells of pictures written, row by row

||| The output that turns the screen showing `prev` into `next`, on a terminal
||| that shows pictures in the given way and has the colour depth: each colour
||| is written as the nearest one the terminal has (`reduceStyle`). Without a
||| previous frame (or after a resize) the screen is cleared first. When rows
||| have scrolled, the terminal is asked to scroll them (a scroll region and
||| `CSI S` or `CSI T`) and only what is still different is written, if that is
||| shorter. tmux drops an image that anything is written over, so there a
||| picture with a change in it is drawn again as a whole.
export
frameUpdate : (tmux : Bool) -> Graphics -> ColorDepth -> Maybe Frame -> Frame -> IO Update
frameUpdate tmux graphics depth prev0 next =
  case prev0 of
    Just p =>
      if p.frameWidth == next.frameWidth && p.frameHeight == next.frameHeight
         then do
           fixed <- drawnOver p
           again <- if tmux && fixed then touched p next else pure []
           plain <- uncurry (MkUpdate "") <$> diffCore again (Just p) next (from [] Nothing)
           -- a small difference is not worth the search
           if fixed || length plain.cells < searchFrom then pure plain else do
             cands <- scrolls p next
             scrolled <- traverse (viaScroll p) cands
             pure (foldl (\best, u => if length u.cells < length best.cells then u else best) plain scrolled)
         else fresh
    Nothing => fresh
  where
    from : List String -> Maybe Style -> St
    from out = MkSt graphics depth out [] Nothing

    fresh : IO Update
    fresh = uncurry (MkUpdate ("\ESC[0m" ++ eraseScreen All)) <$> diffCore [] Nothing next (from [] Nothing)

    -- Terminals differ in what a scroll region does to a Sixel image.
    drawnOver : Frame -> IO Bool
    drawnOver p =
      case graphics of
        Sixel _ _ _ => (\a, b => not (null a && null b)) <$> readIORef p.pictures <*> readIORef next.pictures
        _ => pure False

    -- The scroll, then the difference between what the terminal shows and `next`.
    viaScroll : Frame -> (Len, Len, Len) -> IO Update
    viaScroll p (top, bottom, k) = do
      shifted <- shiftRows p top bottom k
      let (n, command) = if k > 0 then (k, "S") else (negate k, "T")
          scroll = "\ESC[0m\ESC[" ++ show (top + 1) ++ ";" ++ show (bottom + 1) ++ "r\ESC[" ++ show n ++ command ++ "\ESC[r"
      uncurry (MkUpdate "") <$> diffCore [] (Just shifted) next (from [scroll] (Just (settle plain)))

||| `frameUpdate` as one string, for frames whose pictures are dots.
export
diffFramesFor : ColorDepth -> Maybe Frame -> Frame -> IO String
diffFramesFor depth prev next = (\u => u.erase ++ u.cells) <$> frameUpdate False Dots depth prev next

||| `diffFramesFor TrueColor`: every colour written as it is.
export
diffFrames : Maybe Frame -> Frame -> IO String
diffFrames = diffFramesFor TrueColor
