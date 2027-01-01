# termui design

*[日本語](ja/design.md)*

`termui` is a library for rich terminal UIs in the style of JavaScript's Ink:
a view is described with a layout EDSL, a layout engine computes the screen,
and only the difference from the previous screen is written to the terminal.
It does not use notcurses (which misbehaves under tmux); output is plain ANSI,
using `Control.ANSI.CSI` from contrib for cursor movement and erasing.

## Pipeline

```
Msg ──► update : Msg -> Model -> (Model, Cmd Msg)        TermUI.Program
                         │
                  view : Model -> Node Msg                TermUI.Node
                         │
                  layout                                  TermUI.Layout   pure
                         │
                  paint into a Frame                      TermUI.Frame
                         │
                  diff against the previous Frame         TermUI.Output
                         ▼
                  one string, one write(2)
```

Everything up to the diff is independent of a real terminal. A frame can be
dumped as text (`frameLines`), which is how the tests look at results.

## Modules

| Module | Role |
| --- | --- |
| `TermUI.Style` | `Color` (default, 256-colour index, RGB), `Attr`, `Style`, `ColorDepth` and the reduction of colours to it |
| `TermUI.Width` | cell width of a character (0, 1 or 2) |
| `TermUI.Cell` | the packed cell of a frame and a canvas, and how a character is stored in a grid of them |
| `TermUI.Canvas` | a grid of cells a program draws into (`putCell`, `putString`, `fillRect`, or two pixels to a cell with `setPixel`) and shows with `canvas` |
| `TermUI.Picture` | a rectangle of RGB pixels, shown with `picture`, and its scaling |
| `TermUI.Graphics` | what a terminal can show of a picture: the question that finds out, Sixel and kitty's protocol |
| `TermUI.Node` | the EDSL: `box`, `row`, `column`, `text`, `canvas`, `picture`, `spacer`, props |
| `TermUI.Layout` | flexbox-like placement, text wrapping |
| `TermUI.Frame` | cell grid, painter, `render` |
| `TermUI.Output` | frame diff to ANSI, SGR generation, for a colour depth |
| `TermUI.Input` | decoding of terminal input into key and paste events |
| `TermUI.Terminal` | raw mode, alternate screen, window size, byte I/O, the colour depth of the environment |
| `TermUI.Loop` | epoll loop over input, signals and timers, producing `Event`s |
| `TermUI.Program` | Elm-style `Program`, `Cmd`, `Sub`, focus, `runProgram` |
| `TermUI.Widget.TextInput` | single-line text field |
| `TermUI.Widget.TextArea` | multi-line text editor |
| `TermUI.Widget.LineEdit` | what the text field and the editor share (characters kept, horizontal scrolling, cell to character) |
| `TermUI.Widget.Scroll` | read-only scrolling view of lines, with a scroll bar |
| `TermUI.Widget.LogView` | styled text that grows at the end, in a scrolling window that follows it (a thin layer over `MarkdownView`) |
| `TermUI.Widget.Scrolling` | what the scrolling widgets share: the messages, the arithmetic, the keys |
| `TermUI.Widget.Table` | table that scrolls under a fixed header |
| `TermUI.Widget.ScrollBar` | the scroll bar |
| `TermUI.Widget.Select` | scrolling list with a selection |
| `TermUI.Widget.Display` | spinner, progress bar, table |
| `TermUI.Widget.Span` | a piece of text in one style, which styled text and labels are made of |
| `TermUI.Widget.Label` | the label of a button, a check box, a tab, a menu or a key hint: a line of spans |
| `TermUI.Widget.StyledText` | text in styled spans, wrapped to a width, shown as a column of lines |
| `TermUI.Widget.StyledText.Doc` | a pretty-printer `Doc` as styled text |
| `TermUI.Kinsoku` | Japanese line breaking rules for the wrappers |
| `TermUI.Markdown` | a small Markdown reader (text to blocks and inlines), meant for text that arrives in pieces |
| `TermUI.Markdown.Theme` | how Markdown looks: styles, marks, and which blocks fold and start folded |
| `TermUI.Markdown.Render` | Markdown blocks as styled text by a theme, and the `markdown` view |
| `TermUI.Widget.MarkdownView` | Markdown in a scrolling window, whose blocks fold; segments that grow at the end |

## Layout semantics

A subset of CSS flexbox. Sizes are in cells.

Sizes, coordinates and offsets on the screen are `Len` (`TermUI.Len`, an alias
of `Int32`), not `Nat`: a terminal is nowhere near 2^31 cells wide, and `Int32`
is a native `int32_t` in the code rc2 generates, where a `Nat` is a boxed
`Integer`. `Len` can be negative: `monus` is the subtraction that stops at 0, which the
layout uses where a size must not go below zero, and the property builders
(`width`, `padding`, `gap`, `top` ...), `newFrame` and `getCell` treat
a negative size as 0 and a negative position as outside. Counts and indexes
of items (a tab, a line of text) stay `Nat`, except in the list widgets
(`Select`, `Scroll`, `Table`), which keep their window and selection as `Len`.
`TextArea` still counts in `Nat` inside and takes `Len` at its edges.

- A box's `width`/`height` are those of its border box (border and padding
  included). Margins lie outside it. `Auto`, `Cells n` and `Percent p` (of the
  parent's inner size) are available.
- The root node fills the screen; its own `width`/`height` are ignored.
- `direction` selects the main axis (`Column` is the default, as in Ink).
  Children get their natural size on the main axis, then leftover space is
  distributed by `grow`, or a deficit is taken back by `shrink` (weighted by
  the base size). Remainders go to the first children, so the result is
  deterministic.
- `justify` places the (possibly leftover) space on the main axis; `align`
  places children on the cross axis. `Stretch` (the default) fills the cross
  axis of children whose size is `Auto`.
- Text wraps at word boundaries (`WrapWords`), at any character (`WrapChars`)
  or is cut (`Truncate`), or is cut with "…" in the last cell when it does not
  fit (`Ellipsis`; a line that fits is left as it is). A word longer than the line is broken, and a
  trailing newline does not start a further line. Text is clipped to its
  box, and children are clipped to the content box of their parent (inside
  border and padding).
- Where a line is broken inside a run of characters (no space to break at),
  the Japanese line breaking rules hold (`TermUI.Kinsoku`): a closing bracket,
  a stop, a small kana or the long vowel mark does not begin a line, an
  opening bracket does not end one. The character before the break goes down
  to the next line with it, up to three of them; if that does not help, the
  break stays. This is in `Text`, styled text and the editor alike.
- The natural size of a node is computed for a given available width, so
  wrapped text takes the height it needs once its width is known. The widths
  of the children are decided first from what each wants when nothing limits
  it (`maxContent`: text not wrapped, linear in the size of the subtree), and
  distributed (a row by `grow`/`shrink`, a column by the alignment); then each
  child is measured once, at the width it got. Text that wraps therefore takes
  the width it is offered (as `fit-content` does in CSS), not the width of its
  longest line, so an `align Center` or `JEnd` does not shrink it into a narrower
  block; give the box a width to get that. The cost grows with the size of the
  tree times the square of its depth at worst (a 640-deep chain takes under a
  second); it used to double with every level.
- `minWidth`/`maxWidth`/`minHeight`/`maxHeight` bound the border box (the
  minimum wins over the maximum). They are applied to the base size of a child.
  A child that the bounds change after the distribution is fixed at the size
  they give and the room it frees or takes is shared among the others (the
  distribution is repeated until no bound is violated).
- `wrapChildren` on a row: the children go on in a new line when the next one
  does not fit in the width (as `flex-wrap`); the lines are `gap` apart, each
  line is distributed and justified by itself and the cross axis (`align`) is
  that of the line. A child wider than the row has a line of its own. A column
  wraps the same way, in the height it is placed in: its children go on in a new
  column to the right, `gap` apart, each column as wide as its widest child
  (`align` places the children across it). It needs a height of its own for its
  natural size; `maxContent` (the width a parent decides from) counts only its
  widest child, so give a wrapping column a width when it is among others.
- `absolute` takes a box out of the flow: it takes no room and does not move
  its siblings, and `top`/`right`/`bottom`/`left` place it in the content box of
  its parent (two opposite sides stretch an `Auto` size; a side not given is
  free; none given means the start). Its margins move it away from the sides
  it is placed by. It is drawn after the flow, so it covers what it overlaps. An overlay that centres its child is
  `box [absolute, top 0, left 0, right 0, bottom 0, align Center, justify JCenter] [child]`.
- A shrinking item never goes below zero; the deficit it cannot absorb is
  redistributed among the others. `JAround` drops the remainder of the
  division, `JBetween` gives it to the first gaps.

- `marginPercent`/`marginPercentXY` give margins in percent of the content width of
  the parent (on all sides, as in CSS), added to those in cells. The width a
  parent is sized by (`maxContent`) does not count them.

Not implemented: `Percent` for the height of a row's children before the
row's height is known.

A `Style` is a colour for the foreground and one for the background, the
attributes switched on and the attributes switched off. Applied over its
parent's style (`over`), a colour left at `Inherit` (the default) is the
parent's, `Default` is the terminal's own colour, an attribute switched on or
off by `withAttr`/`withoutAttr` wins and the others are the parent's. So a child
can turn off a parent's bold or go back to the terminal's colour. At the root
what is still inherited is the terminal's own (`settle`), and that is the style
a cell stores.

A cell stores the colours as the view gave them; the terminal's colour depth
(`ColorDepth`: `Mono`, `Ansi16`, `Ansi256` or `TrueColor`) comes in only when
`diffFramesFor` writes a cell, as the nearest colour the terminal has
(`reduceStyle`). An RGB colour becomes the nearest of the 256-colour cube or
grey ramp; for 16 colours it keeps its hue (the nearest by distance would turn
most mild colours grey), and a grey becomes black, one of the two greys or
white. Two different colours can then come out the same, so at 16 colours text
whose colour would be its background's (a light blue on a dark blue) is moved
to the other shade of its colour, or for a grey to black or white; a half
block, whose two colours are two pixels, is left as reduced
(`reduceColors`). Without colours a coloured background becomes `Inverse`, so
what it marks (a selection, the item under a menu's cursor) still shows. The runtime
reads the depth once at the start (`colorDepth`, from `NO_COLOR`, `COLORTERM`
and `TERM`, see `depthFrom`); a program that chooses its own palette by depth
can call `colorDepth` itself. `diffFrames` is `diffFramesFor TrueColor`.

## Characters

Widths follow `wcwidth(3)`: control and combining characters take 0 cells,
East Asian wide/fullwidth characters and emoji take 2, the rest 1. A wide
character occupies a cell plus a continuation cell (`'\0'`) with the same
style. A combining mark (accents and the like, `isMark`) is kept with the cell
of the character before it, so that the terminal draws it there; it needs that
character in the same `Text` (one that starts a text has nothing to join and is
dropped). Other zero-width characters are dropped when painting: emoji ZWJ
sequences and variation selectors are not composed, because a terminal may
compose or widen what is around them and the cell grid could not follow. A
wide character that does not fit at the right edge of its box is replaced by a
space.

## Frame layout

A `Frame` is one `Buffer` of 16-byte cells in row-major order, so painting
and diffing read and write words and allocate nothing per cell (a `Cell`
record with its `Style` and `Color`s would be several heap objects per cell,
and every blank cell would share one object whose reference count the
painter touches on each write). A cell is four `Bits32` words:

| Offset | Word |
|---|---|
| 0 | glyph: the code point xor `' '` |
| 4 | foreground colour |
| 8 | background colour |
| 12 | attributes (bits 0-7); bit 8 is set when the cell has combining marks; bits 9-31 are for the cells of a picture (see "Pictures") |

- A colour has its kind in the top byte: `Default` (and `Inherit`, which a cell
  never keeps) is 0, `Indexed n` is `0x01000000 + n`, `RGB r g b` is
  `0x02000000` followed by the three bytes.
- Glyph xor `' '` and `Default = 0` make an all-zero cell a blank default
  cell, so a zeroed buffer (`newBuffer` zero-fills) is a blank frame and
  `newFrame` writes nothing.
- Combining marks do not fit a fixed cell. They live in a side map from the
  byte offset of the cell to its marks (at most 8), and the marked bit tells
  that the map has to be looked at. Equal frames without marks are compared
  as two 64-bit words per cell.
- `getCell` builds a `Cell` from the words for callers that want one (tests,
  `diffFrames` for the cells it writes); the painter and the differ do not.

## Canvas

A `Canvas` is a grid of cells with the layout of a frame, for programs that
paint single cells: a console game, a plot. It is created and drawn into in
`IO` and keeps what was drawn between views, so a program changes only the
cells that change:

```idris
c <- newCanvas 40 20
putString c 2 1 (fgColor green plain) "SCORE 120"
fillRect c 0 19 40 1 '=' plain
...
view = box [border Single] [canvas c]
```

`canvas c` is a node of the size of the canvas (a box around it with a `width`
or `height` cuts it or leaves room). Painting it into the frame copies a row
of cells at a time, with no per-cell work.

- A canvas has no combining marks. Its style is absolute: `Inherit` is the
  terminal's own colour, and the bold or the colour of the box around it does
  not reach the cells.
- A wide character takes two cells; drawing over one of its halves blanks the
  other. One cut by the edge of the canvas, by the box around it or by what
  is drawn over it is a blank, as in a frame.
- What is under the canvas in the frame (text, a border) is replaced, cells
  and combining marks both, over the area of the canvas.
- A canvas is mutable and shared: `mapNode` and the views that build the same
  `canvas c` twice show the same cells.
- Drawing is not tied to the view function: a program draws on a command or
  a timer (`Every`) and the next view shows the result. A canvas takes no
  input; wrap it in `focusable` to read keys.

A canvas also holds pixels, two to a cell, one above the other: a cell shows
them as the upper half block `▀`, its foreground the top pixel and its
background the bottom one. `newPixelCanvas w h` makes a canvas of `w` x `h`
pixels (half as many rows of cells, rounded up), `setPixel`, `pixelAt` and
`fillPixels` count in pixels, and `pixelHeight` is twice the height in cells.

```idris
c <- newPixelCanvas 40 30                   -- 40 x 15 cells
fillPixels c 0 20 40 10 (RGB 40 120 40)     -- grass
setPixel c 10 5 (RGB 255 200 0)             -- a star
```

- A pixel of the terminal's own colour (`Default`; `Inherit` is taken as it)
  leaves the background showing: the cell is the lower half block `▄` when
  only the bottom pixel is coloured, and a blank when neither is.
- A cell that is not a half block (a blank, text drawn with `putCell`) counts
  as two pixels of its background, and setting one of its pixels replaces
  the text.
- Pixels need colours: on a `Mono` terminal they show only as inverse.

## Pictures

`picture cols rows p` shows a `Picture`, a rectangle of RGB pixels, in `cols` x
`rows` cells: as large as fits there without being distorted, in the middle.

```idris
p <- newPicture 320 240 (\x, y => (cast x, cast y, 128))   -- or pictureFromRGB 320 240 buffer
...
view = box [border Single] [picture 40 (pictureRows 40 p) p]
```

How it looks depends on the terminal (`TermUI.Graphics`):

| The terminal has | The picture is | For example |
|---|---|---|
| Sixel | an image | xterm started as `xterm -ti vt340`, mlterm, foot, WezTerm |
| kitty's protocol, without Sixel | an image | kitty, Ghostty |
| neither | half blocks, two dots to a cell | xterm as it starts by default |

- The program does nothing for this. When a view has its first picture, the
  runtime asks the terminal (`graphicsQuery`), draws half blocks meanwhile and
  draws the image when the answers are there. A program without pictures asks
  nothing. A terminal without colours and the Linux console are not asked.
  A program that ends or stops before the answers waits for them, until a second
  after the question at most, and drops them with what was typed meanwhile:
  otherwise the shell would get them as if they were typed.
- A program that wants to know subscribes with `OnPictures f`. It is told a
  `PictureMode` at the start and when it changes: `Undecided` (no picture yet,
  or no answer), `Images g` with the protocol and the size of a cell, or
  `HalfBlocks why` (`NotAsked`, `NoProtocol` or `NoCellSize`).
  `examples/Picture.idr` shows it on the screen.
- A `Picture` does not change: show another one for an animation. It is known
  by a hash of its pixels, so making an equal one again costs no new output.
  `pictureFromRGB` takes a buffer of 3 bytes a pixel. Reading image files is
  not part of termui, and pixels have no transparency.
- `pictureRows cols p` is the height that fits a width, for
  `withWidth (\w => picture w (pictureRows w p) p)`. A picture has at most
  297 columns and rows. A box around it with a smaller size cuts it, as it
  does a canvas.

A picture takes part in the frame cell by cell. A cell of one has bit 9 of the
attribute word, its column and row in the picture (11 bits each) in the bits
above, and in the word of the foreground a key made from the pixels and the
size in cells. Comparing frames, clipping, and a menu drawn over a picture then
work as for text, and only the cells that changed are drawn again.

- Kitty's protocol is used with its Unicode placeholders: the picture is sent
  once, at the size it is shown at or smaller, and each cell is a character
  (U+10EEEE) with marks for the row and the column and the key as its colour.
  The terminal moves and erases it like text. It is told to forget a picture
  that is not in the view any more, and all of them at the end.
- Sixel draws on top of the cells. The cells that changed are blanked, put
  together to rectangles (`patches`), and each is drawn as an image of its own,
  none over 1000 pixels a side, which is as large as xterm takes them. The
  colours are a cube of as many levels as the registers of the terminal allow
  (10 for 1000 and more, 6 for 256) with ordered dithering, which goes by the
  position in the picture, so the rectangles meet without a seam. While a
  picture is on the screen no rows are scrolled by the terminal.
- A terminal scrolls when a Sixel image ends on its last row, so there a
  picture is half blocks.
- tmux (`inTmux`: `TMUX` is set, or `TERM` starts with `tmux` or
  `screen`) keeps the images
  itself and passes them on to the terminal around it, from version 3.4 on if
  it was built with Sixel. It differs in this:
  - It drops an image that anything is written over. A picture with a change in
    it is therefore drawn again as a whole, around what covers it.
  - It says that it has 1024 registers whatever the terminal has, and a
    terminal with 256 takes the numbers modulo that and shows wrong colours. So
    256 are used, each of them defined, as xterm refuses what tmux makes of one
    that is not.
  - It takes an image to end at a multiple of six pixels and, before 3.6, fills
    the rest of the last cells. So an image ends at the last multiple that fits:
    up to five lines of dots are missing at its lower end, and the rectangles
    go down as far as they can, to have few such ends (`patchesDown`).
  - It makes an image smaller by leaving dots out when the cells it told of
    (16 x 32 when it did not know) are not those of the terminal. For that size
    the dither pattern is made of 2 x 2 dots, which survives this.
  - It is not asked about kitty's protocol: it takes the question for a title.
- Sixel needs the size of a cell in pixels: from the window size of the
  terminal (`TIOCGWINSZ`), else from its answer to `CSI 16 t`. Without either
  the picture stays half blocks.
- Sixel comes first, because some terminals (WezTerm, Konsole) have both, and
  the answer to kitty's question does not tell whether they show placeholders.

## Width-aware nodes

`withWidth (\w => node)` builds its node from the width of the border box it is
placed in, for what depends on it: wrapped styled text, a rule across the
width, a bar of a given fraction.

- Where the parent does not fix the width, the node wants the width its
  content has when `w` is 4096 (as a text wants its longest line; it does not
  grow wider than that). In a row, next to other children, all of them shrink
  in proportion to their size to fit; a sibling that must keep its size is
  given `shrink 0`.
- Its height follows the width it is placed in, like that of a wrapped text.
- The body is built several times in a layout (to measure, to decide the width,
  to place) and again for each ancestor that measures it: keep it cheap.
- The parent sizes and places the `withWidth` node, so the width, height,
  min/max sizes, margins, `grow`/`shrink` and `absolute` of a body that is a box
  are ignored; give them to a box around the `withWidth`.
- It cannot hold focusables: they are found before the layout, when the node
  is not built yet; the ones in it are laid out as unfocused and get no keys.

## Labels

The label of a button, a check box, a tab (`TabStrip`), a menu title and menu item
(`MenuBar`) and a key hint (`KeyGuide`) is a `Label` (`TermUI.Widget.Label`): a line
of spans (`TermUI.Widget.Span`), each with its style. A string literal is a label
(`button Framed "Save" Save`, `T.fromTitles ["List", "Controls"]`, `Item "Open" Open`),
because `Label` is a `FromString`; for parts in other styles, `styledLabel [spanOf
bold "S", spanOf plain "ave"]`, and `plainLabel s` (`plainLabels` for a list, for
`T.fromTitles`) for a `String` that is a variable or an expression. The widgets re-export `Label`, so a program that uses one sees it.

- The style a widget gives its label (inverse while it has the focus, the
  underline of a link, the grey of a flat button, the highlight of a menu entry)
  is the base of the style of each part: what a part sets itself wins, the rest
  (a colour it leaves `Inherit`, an attribute it does not set) comes from the
  widget. So a red part of a focused button stays red and is inverse.
- A label is one line: a line feed in a part is dropped when the label is made.
  A label with no style of its own is drawn as one `Text`, as a string was, so it is
  cut at the edge of a narrow box in the same way; one with styled parts is a row
  of them. Its width
  (`labelWidth`) is what the tabs, the menu titles and the hints are placed by, so
  clicks land on the right one, with wide characters too.
- `Select` items and `Table` cells are still strings; `StyledText` is for text
  of more than a line, and a node for the rest (`labelNode base before after label`
  is the row of text of a label).

## Styled text

`TermUI.Widget.StyledText` shows text whose parts have different styles: chat
logs, game messages, later a Markdown viewer. The model is a list of
paragraphs; a paragraph has the spans of its text, a prefix for its first line
and one for the others (a bullet and the blanks under it, a quote bar), and how
it is wrapped (`WrapWords`, `WrapChars`, `Truncate` or `Ellipsis`, as for `Text`;
the "…" takes the style of the first character it stands for).
`styledText w t` wraps the paragraphs to `w` cells and returns a column with
one row of `Text` nodes per line; `styledLines` gives the lines as a list,
for a scrolling widget; `layoutLines` gives them as spans, for tests.

- The layout needs the width and the view does not know it. `styledView t`
  is a `withWidth` node (see "Width-aware nodes" below) and wraps to the width
  it is placed in, so a resize needs no new view; `styledText w t` wraps to a
  width the program passes.
- Words are cut at spaces (U+0020 only: text in a language that does not use
  them is one word and is cut at the width, as is a word longer than a line).
  Spaces that would end a line or start a continuation line are dropped, the
  spaces a paragraph starts with stay if they fit. A word that does not fit the
  first line, which is narrower than the others because of its prefix, but
  fits the others goes to the second line. A `\n` in a span starts a new line
  in the same paragraph, with the prefix for the other lines.
- Widths are in cells (`TermUI.Width`), so a wide character takes two.
- A text that is not valid for the width (a prefix as wide as the line) is
  not given any special care: it wraps a character at a time.
- Other formats are read by turning them into `StyledText`. The first one is
  `TermUI.Widget.StyledText.Doc.fromDoc : (ann -> Style) -> Len -> Doc ann ->
  StyledText`, for contrib's pretty-printer: the document is laid out for the
  width by `layoutPretty`, so `group`, `nest` and `hang` break as on a page
  of that width; annotations become styles, an inner one winning over the
  outer; a line at an indent keeps the indent if it is wrapped further. An
  empty document is no paragraph, and the empty line after a final line break
  is not shown.

## Markdown

`TermUI.Markdown` reads a text into blocks (`Heading`, `Paragraph`,
`CodeBlock`, `Quote`, `Bullets`, `Numbered`, `Rule`; a list item is a list of
blocks) and inlines (text, emphasis, strong, strike, code, link, hard break).
It is not a general Markdown library: it reads what a chat or a help text uses
and has no tables (a row that starts with `|` keeps its line end), no HTML, no
setext headings, no indented code and no reference links. Bare `http(s)://`
addresses and `<...>` ones become links; a soft line break is a space.

It is written for text that grows. Whatever is cut short is read as far as it
goes: an unclosed fence holds the rest, an unclosed emphasis is plain text, a
half-typed list marker is part of the line before. The last line of a text
may be one that more text turns into something else (`#` and `---` are a heading
and a rule until `#include` and `---Note` follow), which changes the block before
it too, so when more text comes the blocks before the last two are the same (the
test cuts texts at every length and checks it); only those two are read again.
The viewer below uses the whole text of the last segment each time (it is read again
in full, not only its last two blocks).

`MdTheme` says how it looks, as a plain record (`defaultTheme` and `{ field := ..}`):
a style for the paragraph, each level of heading, emphasis, strong, strike, code,
links (and the address after a link's text), the code block (its background too),
the quote and the marks; the marks themselves (heading `#`s, bullets by the depth
of the list, numbers, the quote bar, the rule, blank rows between blocks) and, for
each kind of block (`Kind`; a heading by its level), `fold : Kind -> Fold`: `NoFold`,
`Open` (can be folded, starts open) or `Closed` (starts folded). The marks are
ASCII by default, whose width is the same in every terminal; `-`, `+` and `*` by depth for
bullets, `|` for the bar. Styles of nested inlines are put over each other with
`over`, so emphasis in a heading keeps the colour of the heading.

`box : Kind -> BoxStyle` gives a margin and a padding, in cells and on each side
(`Edges`, the one of `TermUI.Node`), to each kind of block, as in CSS. From the
outside in: the margin (blank), the padding (painted with `fill`), then the block;
a quote's bar and a list's markers are part of the block, so inside the padding.
The default has none, except that the padding of code is painted like the code.
The rules:
- Blank rows between two neighbouring blocks are the largest of `gap`, the bottom
  margin of the first and the top margin of the second (the margins collapse). The
  top margin of the first block of a text counts; the bottom margin of the last
  one is not drawn. It applies to blocks inside quotes and list items too, not to
  the list items themselves.
- With a margin or padding on the right, the block is wrapped to the room that is
  left (the paragraphs are wrapped when the block is made, as one row each), and
  with padding on the right its rows are painted up to it with `fill`.
- A margin and padding that do not leave a cell for the block are not used on
  the left and right. Negative sizes are 0.
- A folded block is one row, behind its left margin and padding, without the
  rows of padding (so its fold mark moves to the row of the text when it folds).
- `fill` paints the padding only; the text keeps its own styles. The fold mark
  and the click that folds are on the first row of the box, a row of padding if
  there is padding on top.
- Sizes are limited to 65535 cells.

`foldClick` says where a press of the left button folds or opens a block that
can be folded: `OnMark` (the default; the mark in the gutter on the first row),
`OnFirstRow` (anywhere on the first row) or `OnBlock` (anywhere on its rows,
the padding and the columns of the left margin included; not the rows of margin
above and below). A click below the first row of a block shows its first row
(the block shrinks to it). A press on the scroll bar never does. The
marks may be `""`: when no mark is wider than nothing the gutter is gone and the
cursor is shown by the first row of the block in reverse; the folded state is
then shown by the `" ..."` of a folded block (and the line of a folded code
block). `OnMark` with no marks has nothing to click.

`renderMarkdown theme w src` is the styled text for width `w` and `markdown theme
src` a view wrapped to the width it is placed in. Quotes and list items are made
with the prefixes of the paragraphs, so a wrapped row keeps the bar or the
indent; a code line is padded with blanks to the width so that its background is
a block, and is wrapped by character; a rule is as wide as the room it is in.
Limits: a line that
follows a fenced block inside a list item without an indent is taken for the
item's text; an unclosed `[`, `*`, `_` or `~~` makes the reader look to the end of
the paragraph for its partner, so a very long paragraph of such openers takes
quadratic time.

`TermUI.Widget.MarkdownView` shows Markdown in a window with a scroll bar. The text
is kept as segments (a message of a chat, a page), each read on its own, so
`extendSegment` reads and lays out only the last one while a reply arrives
(`addSegment` starts the next). Blocks fold, as the theme's `fold` says. The units
that fold are the blocks at the top of a segment: a heading folds its section, the
blocks up to the next heading of its level or a higher one or the end of the segment
(so the headings in a reply do not end the section of the message's own heading,
unless they are of its level), and the others fold into their first paragraph (`[+] ``` sh  (2 lines)` for code,
`[+] - first ...`). A gutter on the left, as wide as the marks, holds `[-]` or `[+]`
on the first row of each unit; with a theme where nothing folds there is no gutter.
The state of a unit is kept by segment and block number, so it stays when the text
is laid out again; a block seen for the first time takes its start (`Open` or `Closed`)
from the theme. The cursor (`NextUnit`, `PrevUnit`) picks a unit, drawn as its mark in
reverse; `Toggle` folds or opens it, `FoldAll` and `UnfoldAll` all of them, and a
`Click` at a row and a column in the gutter the unit there. The window keeps the unit
at the row where it was when it folds. As a widget, `viewer` takes the keys (arrows,
Page Up/Down, Home/End, wheel, `n` and `p`, Enter or Space, `-` and `+`); `mouseMsg top
left` makes the messages of the mouse for a window whose corner is at that cell. A segment
is Markdown text (`addSegment`, `extendSegment`) or paragraphs the program gives:
`addStyled` takes `StyledText` as it is (its styles, hanging prefixes and wrapping, which
Markdown cannot say; a `Styled` block), `extendStyled` adds spans to its last paragraph
and wraps only that again, and `addDoc` takes a function from the width to `StyledText`
(`fromDoc` of a pretty-printer `Doc`), made again when the width changes (a `StyledDoc`
block). A theme says in `fold` whether these (`KStyled`) can fold; by default they cannot.
A fold or a move of the cursor lays out again only the segments it touches (the lines
after them move), and a change of the width or `FoldAll` all of them.

## A chat with a language model

`examples/LlmChat.idr` talks to a server of the OpenAI chat completions API (LM Studio,
llama-server, Ollama ...) with `web`'s `OpenAIStream`. The question is sent by
`RunTaskAs "chat"` and the reply is read one piece per message: the task ends with
`Opened stream`, `update` starts the next task for the next piece, and each piece
is added to the last segment of a `MarkdownView` (`extendSegment`): every message is a
segment, a heading `# ai` or `## you` and its text read as Markdown, so only that
segment is read and laid out again, and a code block, a quote, a list or a whole
message folds (a click on the mark in the left column, or F2 on the block that
Alt+Up / Alt+Down picked; F3 and F4 fold and open all). The reasoning a model sends
before its answer is not shown. The terminal
stays alive between pieces, a reply is stopped with `CancelTask "chat"`, and the
history is sent with every question. The input is a `TextArea`: Enter sends and
Alt+Enter (a paste with line breaks too) starts a new line; it is as high as its
rows (`TextArea.wrappedRows`, the rows the editor itself wraps to, up to eight) and the log takes what is
left, so both are sized again after every edit and resize (`layoutFor`). The log is
not a focusable: the input is the only one, so typing needs no Tab, and Page Up/Down
(taken from the editor in its key handler) and the wheel reach the log. The URL and the model are given
on the command line (`--url`, `--model`, `--system`; `$LLM_URL`, `$LLM_MODEL`,
`$LLM_API_KEY`), and the URL is `http` or `https` (`endpointUrl` of `web`).

## Diff output

The painter writes into a fresh `Frame` for every view; `diffFrames` compares
it cell by cell with the previous one.

- Only changed cells are written. A cursor move is emitted when the next
  changed cell is not where the cursor already is; the SGR sequence is
  emitted only when the style differs from the last written cell.
- SGR is always "reset and set" (`ESC[0;...m`), which is robust at a small
  cost in bytes.
- Rows that have scrolled are scrolled by the terminal. When the output is 192
  characters or more, the rows of the new frame are compared with those of the old
  one (a hash of each row but its last column, so that a scroll bar does not hide
  a scroll, and not of the combining marks; rows with nothing in them are not
  counted, though they may lie inside the run); if the same number of rows (3 or more in a row) have moved up or
  down, the output is tried with a scroll region (`CSI top;bottom r`), `CSI n S`
  or `CSI n T` and a reset of the region, and then only the cells that still
  differ from what the terminal now shows are written. The two shifts that most
  rows agree on are tried, only the longest run of rows of each is scrolled, and
  the shortest (in characters) of these and the plain difference is used, so a scroll is never worse than the plain output (a text that is
  scrolled by a row at 147 x 33 takes 159 characters instead of 4274). The rows that
  come in are blank (the terminal fills them with the default background after
  `ESC[0m`), and the difference is taken against the old frame with the rows
  moved and the new ones blank (`Frame.shiftRows`), so the result is the same
  frame as without the scroll. The region is the whole width of the screen: cells
  at the sides of a scrolled row (a scroll bar, a border) that differ are written
  again.
- With no previous frame, or after a size change, the screen is erased first
  and cells equal to a blank default cell are skipped.
- After writing the last column the cursor position is considered unknown
  (pending wrap), so the next write always repositions.

## Runtime

`openTerminal` puts the input in raw mode (`cfmakeraw`, `VMIN=1`) and writes
the sequences that switch to the alternate screen, hide the cursor and turn
on bracketed paste; `closeTerminal` undoes all of it. Raw mode turns `ISIG`
off, so Ctrl-C arrives as a key (`Ctrl+KChar 'c'`) and the program decides what
to do with it.

`newLoop` is called before `openTerminal`. It blocks SIGWINCH, SIGINT, SIGTERM,
SIGHUP, SIGPIPE, SIGCONT, SIGTTOU and SIGTTIN in the calling thread and reads them through a signalfd;
together with the terminal input and the timerfds of `addTimer`/`addOneShot`
they are waited on with one epoll. `waitEvents` returns the events as values:
`EInput`, `EAnswer` (what the terminal says when asked), `EResize`, `ETimer`, `ETerminate` (at most one per wake-up),
`EResume` (SIGCONT), `EEndOfInput` (the input was closed or failed; SIGPIPE is dropped, so a
closed output shows up as a failed write instead of killing the process).
A timer of 0 ms fires after 1 ms (an all-zero timerfd value would disarm it).

Input is decoded by `parseTerminal`, a pure incremental parser, which tells the
terminal's answers from keys (`parseInput` drops them). A byte sequence
that may continue (a lone ESC, a half CSI, a half UTF-8 character) is kept until
the next read. The loop arms an internal 30 ms one-shot timer whenever such a
tail exists, so a lone ESC becomes the Escape key after 30 ms of silence on
the input even if timers or signals keep the loop busy; an incomplete CSI is
dropped at that time. An invalid UTF-8 sequence gives U+FFFD and decoding resumes
at the next byte that is not a continuation. A bracketed paste is accumulated
by the loop itself (the body in chunks, with the last five bytes held back so
that the closing sequence can be found across reads) and is never cut by the
timer. Unknown sequences are dropped.

Teardown: `closeTerminal` first, then `closeLoop`, which takes the signals still
pending before it unblocks them. Signals blocked in the creating thread do not
reach it, but threads started before the loop was created still get the default
action, so create the loop in the main thread before starting others. A
program killed by SIGKILL, SIGQUIT, or one that crashes, cannot restore the
terminal.

A SIGTSTP sent from outside (`kill -TSTP`; raw mode turns the key Ctrl-Z into a
plain key, so the terminal never sends it) is blocked with the other signals and
read as the event `ESuspend`, which the runtime answers as it does a `Suspend`:
the terminal is restored before the program stops, so the shell can be used.

## Programs

A `Program model msg` is `init : (model, Cmd msg)`, `update : msg -> model ->
(model, Cmd msg)`, `view : model -> Node msg` and `subs : model -> List (Sub msg)`.
`runProgram` (or `runProgramOn` for explicit descriptors) opens the terminal,
runs the commands of `init`, and then repeats: draw, wait for events, turn
them into messages, `update`. It returns the final model after a `Quit`, with
the terminal restored.

- `Cmd`: `Quit`, `Emit msg` (deliver at once), `After ms msg` (one-shot
  timer), `Perform (IO msg)` (run now, deliver the result; it blocks the loop,
  so it is meant for short actions), `Batch`.
- `Sub`: `OnInput` (keys, and pastes, that the focused node did not take),
  `OnMouse` (see below),
  `OnResize` (the size is delivered once at the start as well), `OnPictures` (how the terminal shows pictures, see "Pictures"; told at the start too), `Every key ms msg` (a periodic timer; the runtime starts, stops
  and retimes timers when the list returned by `subs` changes, keyed by the
  string `key`; a component wraps its subscriptions in `scopeSub name` so that
  its keys cannot meet those of another component; within a scope a key names one
  timer, and the runtime keeps every key it has seen, so the keys should come from a
  bounded set),
  `OnTerminate` (without it SIGINT/SIGTERM/SIGHUP and end of input quit),
  `MinSize w h notice` (while the screen is narrower than `w` or lower than `h`,
  the runtime draws `notice cols rows` in place of the view and does not build the
  view; the focus stays where it was, for the view when the screen grows again;
  a notice is not meant to hold focusables (any it has get no keys); keys and the
  mouse still reach the subscriptions, so Ctrl-C still quits;
  `sizeNotice w h` is a notice in English, and `viewAt` is the choice itself).
- Messages are handled in the order they were sent, one `update` at a time. The
  messages an event or the `init` command send (`Batch [Emit B, Emit C]`, or
  several subscriptions answering one key) are queued first, and what handling
  them produces comes behind them: B, C, then the `D` that B emitted. `Perform` runs at once and blocks the loop
  (signals wait too) until it returns. After a `Quit` the rest of the batch, the
  queue and the events that arrived with it are dropped.
- `RunTask t` runs a `Control.Task` task beside the program (the scheduler is
  `control-async`'s `Control.Task.Scheduler`, one per program): the message it ends
  with is delivered like that of `Emit`, and the loop does not stop while the
  task waits for a descriptor, a timer or other tasks, as it does for `Perform`.
  The scheduler's `pollFd` is one more descriptor of the loop (`watchFd`,
  event `EReady`), readable when a task was started, a completion or a timer
  is waiting; the loop then calls `turn sched 0`. Tasks run on the thread of
  the loop; `blocking` (`Control.Task`) runs an action that may block on one of
  up to four worker threads, started when the first one is needed (so a program
  that never uses it stays single-threaded), and the result comes back to the
  loop as the message of the task. `RunTaskAs key t`
  gives up the running task of that name first, and `CancelTask key` gives it up
  (what it waits for is cancelled; a step that has started is not interrupted).
  Tasks still running at the end of the program are forgotten.
- `SetClipboard text` puts the text in the clipboard of the desktop with OSC 52
  (`System.Console.Xterm`). Nothing tells whether the terminal did it: tmux needs
  `set-clipboard on` and many terminals ask for an option. `A.copyText msg model`
  and `T.copyText msg model` give the text a `Copy` or `Cut` is about to take, so an
  application answers with `maybe NoCmd SetClipboard (A.copyText e m.text)` next to
  `A.update e`. Reading the clipboard (a query the terminal answers) is not done.
- `Suspend` stops the program as a shell's Ctrl-Z would: the terminal is
  restored, the whole process group is stopped with SIGSTOP (so a program started
  by another one, as `idris2 --exec` does, stops with it and the shell sees the
  job stop) and, when continued, goes
  back to raw mode and draws the whole picture again. Raw mode turns Ctrl-Z
  into a key, so a program decides for itself to answer it with `Suspend`. A
  SIGCONT that arrives some other way (the program was stopped from outside by SIGSTOP)
  is the event `EResume` and does the same. If the terminal was resized while
  the program was stopped (nobody tells a stopped job), the new size is found
  out on the continue and `OnResize` is told.
- Components compose as in Elm: a parent holds the child's model and wraps
  its messages, using `mapNode`, `mapCmd` and `mapSub` to embed the child's
  view, commands and subscriptions.

### Mouse

`Mouse` is an `Input`: a `MouseEvent` has the button (`LeftButton`,
`MiddleButton`, `RightButton`, `WheelUp`, `WheelDown`, `NoButton`), the action
(`ButtonDown`, `ButtonUp`, `Drag`, `Move`), the position in cells from 0 at the
top left, and the modifiers. It is decoded from the SGR encoding (`ESC [ <
code ; column ; row M/m`). Reporting is switched on (`?1002h` and `?1006h`)
only while some `OnMouse` subscription exists, because it takes the mouse away
from the terminal's own text selection; it is switched off again when the
subscriptions go away and when the terminal is closed. Mouse events go to the
`OnMouse` subscriptions, never to `OnInput`.

`MouseFocus` is a subscription too: it turns reporting on and lets the runtime
use the mouse for the focus. The layout is kept after every draw, and the box
of every focusable is marked, so the runtime knows where each one is. A left
click moves the focus to the focusable under the pointer (the innermost, or the
later one where they overlap), and every mouse event over a focusable is also
offered to its handler, with the position made relative to the top left of
that node, so a widget can tell what was clicked: `Select` selects the clicked
line and takes the wheel as Up and Down, `TextInput` and `TextArea` put the cursor
under the pointer.

A `Clickable` node (`clickable handler node`, or `onClick msg node` for a press
of the left button) gets the mouse without taking the focus: a label, a row of
a list drawn as text, a cell of a map. The runtime marks its box in the same
way as a focusable's, separately, and offers every mouse event over it to its
handler, made relative to its top left; where clickables are nested, the
innermost (or the later one where they overlap) gets it. This is besides
`MouseFocus` and the `OnMouse` subscriptions, which still see the event. While
the view has a clickable, reporting is on, with no subscription asked for. A
program no longer has to copy its layout to tell what was clicked. The layout
places a clickable as its body.

A press of the left button also carries `clicks`: the runtime counts the presses
at one cell that follow each other within 400 ms (`countClick`, pure and tested
with given times) and numbers them 1, 2, 3 and then 1 again; other events have 1.
`TextInput` and `TextArea` select the word under a double click, and the line
(for `TextInput`, the whole text) under a triple click.

The positions in a `MouseEvent` are absolute for `OnMouse` and relative to the
node's top left for a handler. The place of a focusable is cut to what is visible
(what its ancestors clip), and is renewed at every draw, so a click that arrives in
the same batch as an event that changes the layout is matched with the layout of
the previous draw.

### The terminal cursor

The cursor is hidden while the screen is drawn, but an input method (IME)
puts its candidate window at the cursor, wherever it was left, so the runtime
places it after every draw. A box marked with `cursorHere` says where: the focused
`TextInput` marks its cursor cell, and the cursor is shown there (an inverse cell
is drawn as well). With no such box the cursor is hidden and parked at the
bottom left. The position is sent only when it, or the screen, changed.

### Focus

The view marks nodes with `focusable (\focused => node) handler`. The runtime
numbers the focusables in tree order, keeps the index of the focused one
(clamped when the view changes) and builds the view again with `focused` set for
exactly that one. A key goes first to the handler of the focused node; if it
returns `Nothing` and the key is Tab or Shift+Tab, the focus moves (and wraps);
otherwise the key goes to the `OnInput` subscriptions. A handler that wants Tab
for itself (an editor) returns `Just` for it.

The handlers are rebuilt from the view after every event, so a handler
always sees the model the previous event produced. The focus is an index: if
focusables appear or disappear before the focused one, the focus moves to
whichever widget now has that index (it is clamped when there are fewer).
`keyed "name" widget` gives the focusable at the top of a node a key, and the
runtime remembers the key of the focused one: when the view changes, the focus
goes to the widget with that key wherever it is now (if it is gone, back to the
index). Keys are looked up in tree order; give each a different one.

The screen is redrawn after every batch of events; the differ keeps the cost
proportional to what changed. A failed write makes the next draw a full one.

## Widgets

A widget is a component in the Elm sense: a `Model`, a `Msg`, an `update` and
views. The stateful ones (`TextInput`, `Select`) also have `keyMsg : Input ->
Maybe Msg` and a view that wraps itself in `focusable`, so a parent writes

```idris
T.field Edit (Just Add) model.input   -- Edit : T.Msg -> AppMsg, Add on Enter
```

and gets the focus handling, the key handling and the cursor drawing. Keys the
widget has no meaning for (Tab, Alt-keys, Ctrl-C, Esc) are left to the focus
ring and to the `OnInput` subscriptions. Enter goes to the widget's `submit`
message if it has one; a field's Enter is therefore not seen by `OnInput`
while the field has the focus.

- `TextInput`: insert, Backspace, Delete, arrows, Home/End, Ctrl-A/E/B/F/K/U/D,
  paste. Shift with Left/Right/Home/End or a mouse drag selects (typing,
  Backspace, Delete or a paste replace the selection); Alt-A selects all, Alt-W
  copies, Ctrl-W cuts and Ctrl-Y pastes from a clipboard the model keeps, and
  Ctrl-_ / Ctrl-^ undo and redo (a run of typing is one step), as in `TextArea`.
  Line breaks and tabs become spaces and other control characters are
  dropped (also by `fromString`). The model knows the width of the field and
  how far it is scrolled, so the text scrolls only when the cursor would leave
  the field, and widths are counted in cells (a wide character takes two,
  a combining one none). The cursor is an inverse cell; over a character with no
  width it is a blank inverse cell. Grapheme clusters are not composed, so
  the cursor moves over each combining mark separately.
- `TextArea`: the keys of `TextInput` for the current line (Ctrl-A/E/K/U move to
  or delete up to the ends of the line), Enter for a line break, Up/Down with the
  column kept (in cells) across short lines, PageUp/PageDown (which move the
  viewport by a page together with the cursor), Ctrl-Home/Ctrl-End, Backspace and
  Delete that join lines, paste with line breaks (CR LF and a lone CR count as
  one), the mouse. By default lines are not wrapped; the view scrolls horizontally and
  vertically as little as needed (a line that fits is shown from its start) and
  has a scroll bar, whose column ignores clicks. `setWrap True` breaks long
  lines into rows instead (at the last space that fits, else where the width
  runs out; a space right after the full row hangs at its end). The row width is
  two cells less than the editor's, for the scroll bar and for the cursor at the
  end of a row. Up/Down and PageUp/PageDown then go by a row and keep the
  column, and clicks and drags land on rows; Home/End, Ctrl-A/E and
  Ctrl-Home/End stay on the logical line and the text. The viewport is
  `top` (a line) and `topRow` (a row of it), and the scroll bar counts
  logical lines. The model keeps the number of
  lines and the cursor line, so typing, Enter, the arrows, Backspace and Delete
  cost the length of the cursor line, not of the text. Replacing a selection,
  cutting, pasting, select-all, Ctrl-Home/End, paging and clicking far from the
  cursor line cost the size of the text (or the distance and the line length);
  `value` and `selectedText` too. `resize` changes the viewport. A combining mark
  is kept in the text and takes no cell; it is not drawn (the terminal cannot be
  asked to compose it, see the layout notes).
  - *Selection.* Shift with a move key (arrows, Home/End, PageUp/PageDown,
    Ctrl-Shift-Home/End) stretches it; so does dragging with the left button.
    Alt-A selects all. Typing, Enter or a paste replaces it, Backspace, Delete,
    Ctrl-K and Ctrl-U only remove it; a move without Shift drops it. Selected cells are drawn on a blue
    background, the cursor is inverse.
  - *Clipboard.* Alt-W copies, Ctrl-W cuts, Ctrl-Y pastes the editor's own
    clipboard (`clipboard` reads it, for a program that wants to hand it to
    the terminal); what the terminal pastes arrives as a bracketed paste.
  - *Undo.* Ctrl-_ undoes and Ctrl-^ redoes. A run of typed characters, of
    Backspaces or of Deletes is one step, any move starts a new one, a replaced
    selection is a step of its own (what is typed after it is another); an edit
    that changes nothing (Backspace at the start, an empty paste) leaves the
    history alone; a new edit forgets what could be redone; 100 steps are kept.
    Ctrl-Z is left to the application (the editor and llmchat examples suspend on it).
  - Columns for vertical moves are counted in cells, a click and a drag put the
    cursor under the cell.
- `Scroll`: a read-only list of lines in a window, scrolled by the arrows,
  PageUp/PageDown, Home/End and the wheel (three lines a notch); the bar on its
  right shows the position. `ScrollBar.scrollBar` is the bar alone.
- `LogView`: styled text (`StyledText`) that grows at the end, a `MarkdownView` in which
  nothing folds and no blank rows come between paragraphs (a thin layer over it, with
  the same results as before), in a window with the
  same keys and bar as `Scroll`; for a chat or the messages of a game
  (`examples/Chat.idr`, and `examples/LlmChat.idr` with a language model). `append` wraps the new paragraphs once and keeps the
  lines in a sequence; `extendLast` adds spans to the end of the last paragraph
  (text that arrives in pieces: an answer typed a word at a time) and wraps only
  that paragraph again. Appending, extending and viewing cost the new text, the
  last paragraph and the window, times the log of the length of the log; only a
  change of the width wraps everything again. The log has no limit. While the window is at the
  end it follows new text; scrolling up stops that and scrolling back to the end
  (End, or down to it) starts it again. The width is part of the model like the
  height (`empty rows width`, `resize rows width`; the text is wrapped to the
  width less the bar, a character a line when that is 0 or 1, and again when the
  width changes; a window that is not following the end stays at the same line
  number then), so a program gives it the window size from `OnResize`.
- `Table`: a header that stays and a body that scrolls like `Scroll` (same messages
  and keys), with the bar on the right of the body. `Display.table` is the static
  version and `Display.tableRow` one row of either.

The height of the window of `Select`, `Scroll`, `LogView`, `Table` and `TextArea` is part of
their model (`fromList rows ...`, `resize rows`), so `update` and `view` cannot be
given different ones.
- `Select`: Up/Down, PageUp/PageDown, Home/End, a click on a line (a click below
  the last item is ignored) and the wheel, on a window that follows the selection;
  the selected line is inverse when focused, marked with `>` otherwise. A scroll
  bar sits on its right, outside of what takes keys and clicks. Keys with Ctrl,
  Alt or Shift are not taken. `setItems` keeps the selection where it still makes
  sense and `resize` changes the height of the window.
- `Checkbox`: `checkbox label checked toggle` draws `[x] label` or `[ ] label`
  and sends `toggle` for Enter, Space or a click; the parent keeps the Bool. The
  focused box is inverse. `Button`: `button look label press`, with `look` one
  of `Framed` (a rounded frame, heavy while focused), `Flat` (a grey
  background) and `Link` (underlined, bright blue, as a hyperlink); a focused
  button has an inverse label and sends `press` for Enter, Space or a click. Both
  are as wide as their text (they sit in a row), and a key with Ctrl or Alt is
  left to the application (`Activate.activates`).
- `MenuBar`: `menuBar wrap model` is a bar of titles with drop-down menus.
  A `Menu` has a title and `Entry`s: `Item label msg` or `Separator`. The bar
  is a focusable `absolute` box at the top left of its parent, in flow with
  the open menu, so the menu drops over what is below. A box clips its
  children, so the parent must be tall enough: the root of the view, or a
  box as tall as the screen; the application leaves the first row of it free.
  Left/Right move between titles, Down opens (Up and Down then move over the
  items and skip separators, wrapping), Enter or Space opens or chooses,
  Escape closes (when nothing is open it is left to the application), and a
  click on a title opens or closes its menu, on an item chooses it, anywhere
  else in the menu's box closes it. The menu is drawn open only while it has
  the focus. `update : Msg -> Model msg -> (Model msg, Maybe msg)` also returns
  the message of the item chosen, which the application sends on with `Emit`.
- `KeyGuide`: a row of function-key hints, `F1 Help  F2 Save`, the keys inverse.
  A list of `MkHint fkey label msg` draws the row (`keyGuide`) and gives the
  messages. The row takes the left mouse button itself: a click on a hint sends
  its message, a click between hints does nothing. It takes no key, so Tab moves
  on from it, but being a focusable it is one stop of the focus ring. The keys
  are the application's: `keyInput hints` for an `OnInput` subscription turns an
  F-key into the message of its hint (a key with Ctrl, Alt or Shift is not
  taken). `keyClick hints column` is the lookup behind the click, for an
  `OnMouse` subscription of one's own.
- `TabStrip`: ` One │ Two │ Three `, one tab active (inverse while the strip has
  the focus, bold and underlined otherwise). Left/Right, Home/End and a click
  choose the tab. The strip says which tab is active and the application shows
  its content; `tabbed wrap model contents` does that, the strip above a
  framed pane with the content of the active tab. A strip wider than its box
  is cut at the edge. The active tab is a `Fin (length titles)`, so it cannot
  go past the last tab (`activeIndex` reads it, `select` sets it, clamping to the
  last tab); a strip has at least one tab.
- `Splitter`: two panes with a divider between them, side by side (`LeftRight`)
  or stacked (`TopBottom`). The first pane has `size` cells (between `lo` and
  `hi`) and the second takes the rest. The divider is a one-cell grey strip,
  blue while it has the focus; the arrow keys along the split move it by a
  cell, and pressing it with the mouse holds it. A focusable only gets mouse
  events over itself, so while the divider is held a transparent cover over the
  whole splitter takes its place (with the same key) and turns the pointer
  position into the new size; Escape or a button let go ends the drag. A
  button let go outside the splitter is not seen by the cover: subscribe to
  `OnMouse (map wrap . releasing model)` while `held`. It needs mouse
  reporting (`MouseFocus`). Give each splitter its own `name`. The size is `lo` plus a `Fin (S span)`, so it stays
  between `lo` and `hi` whatever is done to the model (`size` and `hi` read them).
- `Display`: `spinner tick` (advance `tick` from an `Every` subscription),
  `progressBar cells percent` (never wraps), and `table columns rows` (cells cut
  at the column width, missing cells empty, extra cells dropped).

`examples/Demo.idr` puts the field, list and display widgets together;
`examples/Editor.idr` is a small editor with a help viewer.

## Roadmap

1. Pure part: style, width, layout, painting, diff. Done.
2. Runtime: raw mode, key parser, event loop over epoll (input, SIGWINCH,
   timers), alternate screen, restore on exit. Done except for the mouse.
3. Elm-style programs: `Program`, `Cmd`, `Sub`, composition by mapping
   messages, focus managed by the runtime. Done.
4. Widgets: input field, multi-line editor, list, scroll view, table, spinner,
   progress bar. Done; an asynchronous `Cmd` (a worker thread posting its
   result) is not.
