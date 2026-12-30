# `System.SDL3`

## Scope

Init and quit, errors, the clock, windows, the event queue (window, key,
text, mouse), OpenGL contexts, and running an action on the main thread.

Not covered: audio, gamepads and joysticks, SDL's 2D renderer and its GPU API,
clipboard, displays, cursors, dialogs, SDL_image, SDL_ttf and SDL_mixer. An
event of a kind that is not decoded arrives as `Other` with its type.

## SDL3, not SDL2

SDL2 is in maintenance mode and will be retired
(https://wiki.libsdl.org/SDL3/SourceCode); distributions already ship
`sdl2-compat`, SDL2's interface on top of SDL3, in its place. The names and the
event structures differ between the two, so one binding cannot serve both.

## Declarations on SDL's own names

Most declarations are `CExpr:` templates (`rc2/doc/ffi-cexpr.md`) over the
functions, constants and structure members of `SDL3/SDL.h`:

```idris
%foreign "CExpr:(((SDL_Event *)$1)->key.scancode),libSDL3,SDL3/SDL.h"
prim__keyScancode : Ptr RawEvent -> PrimIO Int32
```

The C compiler then checks every call against the header of the SDL that is
installed, and knows where a structure member is. `libs/notcurses` keeps the
vendor's header out of a consumer's build and copies prototypes instead,
because notcurses.h does not compile without feature-test macros
(`libs/notcurses/doc/notcurses.md`); SDL.h has no such demand, and a copied
prototype that goes stale is a silent error. The price is that a program that
uses this package needs SDL's headers, and about 0.05 s more of C compilation.

`support/c` holds what a template cannot express:

- functions with out-parameters (`SDL_GetWindowSize`);
- the storage for the current event;
- `SDL_SetMainReady`, which only `SDL3/SDL_main.h` declares. That header
  renames `main` or defines one of its own, and the program's `main` is the one
  rc2 generates;
- the callback of `runOnMain`.

The numbers the Idris code matches on (event types, scancodes) are literals, so
that a `case` over them becomes a C `switch`. `_Static_assert`s in the support
library compare each with SDL's header when the package is built.

## Events

`SDL_Event` is a union of 128 bytes. `pollEvent` has SDL write it to one static
buffer, reads the members that the event's type has, and returns an ordinary
`Event`. No Idris value points into the buffer, and the text of a `TextInput`,
which SDL only lends, is copied. One buffer is enough because only the main
thread may poll.

## Lifetimes

`Window` and `GLContext` are plain pointers that the program destroys, usually
through `withWindow` and `withGLWindow`. They are not `GCPtr`s: a finalizer runs
on whichever thread drops the last reference and at a time the source does not
show, while a window must be destroyed on the main thread, after its context
and before `quit`.

Nothing stops a program from using a window after `destroyWindow`. A `with`
function cleans up when its body returns, not when the program exits or
crashes inside it; the system takes the resources back then.

## Threads

Windows, events and contexts belong to the main thread, the one that called
`init`. `init`, `pollEvent` and `waitEvent` check that and fail elsewhere with
an error. A `fork`ed thread sends its work over with `runOnMain`, which hands an
`IO ()` to `SDL_RunOnMainThread`; `pushQuit` and `pushKey` may be called from
any thread.

SDL keeps some memory for each thread that uses it, its last error above all,
and frees it by itself only for the threads it started. A `fork`ed thread that
has called SDL ends with `leaveThread`, or loses about 200 bytes.

`runOnMain` is the only place where C calls back into Idris. The closure is
`dup`ed before SDL gets it and consumed by `idris2rc2_applyClosure`, as for
`fork` (`rc2/doc/concurrency.md`). A callback that SDL makes on a thread of its
own, such as an audio callback or `SDL_AddTimer`, also needs atomic reference
counts (`System.GC.RC2.enableMultiThreading`), and for audio it must not wait
for the allocator. When audio is added, pushing samples with
`SDL_PutAudioStreamData` avoids the callback altogether.

## Frame rate

`setSwapInterval VSync` makes `swapWindow` wait for the display, but only
where the driver can: Mesa's software renderer refuses it, and 300 swaps of an
800x600 window then take 0.1 s. A loop that relies on it runs a core flat out,
and on a remote X display it sends each of those pictures over the network
(measured with `libs/opengl/examples/Triangle.idr`, uncompressed: 63 MB/s at
30 frames a second, in proportion to the rate). So a loop paces itself with
`delayUntil`, and a program that changes only after input sleeps in `waitEvent`
and draws when something has changed.

## Testing without a display

SDL's `dummy` video driver opens windows that exist only in memory, enough for
`tests/TestSDL3.idr`. `offscreen` also makes OpenGL contexts, through EGL;
`libs/opengl/tests` uses it. Both are chosen with `SDL_VIDEO_DRIVER`. What
neither covers is real input: keys from an X server were checked by hand, with
`xdotool` on an `Xvfb` display.
