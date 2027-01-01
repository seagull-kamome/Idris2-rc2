# termui

*[日本語](README.ja.md)*

Rich terminal UIs for Idris2, in the spirit of Ink: describe a view with a
layout EDSL, let the layout engine compute the screen, and write only what
changed. Plain ANSI output (no notcurses), `rc2` backend; the runtime uses `rc2base` and `control-async`.

```idris
view : Node ()
view =
  box [border Rounded, padding 1, gap 1]
    [ styled (withAttr Bold plain) "termui"
    , row [justify JBetween] [ text "left", text "right" ]
    ]

main : IO ()
main = do
  frame <- render view 40 6
  frameLines frame >>= traverse_ putStrLn
```

Status: the pure part (style, width, layout, painting, frame diff), the
terminal runtime (raw mode, key and mouse input, resize, timers, signals) and the
Elm-style program model with runtime-managed focus are implemented, with
widgets (text field, multi-line editor, list, scroll view, spinner, progress bar,
table), styled text (with a pretty-printer `Doc` as a source), a Markdown reader with themes and a viewer whose blocks fold, labels with styles of
their own, a canvas for painting single cells, and pictures (images with Sixel or kitty's protocol,
half blocks elsewhere). Demos: [`examples/Demo.idr`](examples/Demo.idr),
[`examples/Picture.idr`](examples/Picture.idr) (a picture with a menu over it; says whether the terminal shows images),
[`examples/Editor.idr`](examples/Editor.idr),
[`examples/Chat.idr`](examples/Chat.idr) (a chat log),
[`examples/LlmChat.idr`](examples/LlmChat.idr) (a chat with a language model that streams its reply, shown as Markdown with blocks that fold). It needs the `web` package (`-p web`) for the HTTP client.
See a tour in [`doc/00_getting.md`](doc/00_getting.md) and the reference in [`doc/design.md`](doc/design.md).

## Build & test

```sh
source ../../env.sh
tests/verify.sh      # type-check, install into install/, run the tests with rc2
```
