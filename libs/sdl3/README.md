# sdl3

`System.SDL3` -- bindings to [SDL3](https://www.libsdl.org/): windows, input
events and OpenGL contexts. `rc2` backend only. The OpenGL functions
themselves are in [`libs/opengl`](../opengl/README.md), which this package
needs for the types of the contexts.

A program's type says which windows are open: `SDL [OpenGL V3_3] a` runs in one
window with an OpenGL 3.3 context. Using a window before it is open or after it
is closed, drawing in one without a context, or touching one from another
thread does not compile.

`doc/sdl3.md` has the design, `TODO.md` what is not covered or not checked yet.

## Build and test

Needs SDL 3.2 or later with its headers, `pkg-config` and a C compiler, e.g.
`nix-shell -p sdl3 pkg-config gcc gmp gnumake`, or `libsdl3-dev` on Ubuntu
25.04 or later.

```sh
source env.sh                                   # from the repo root
(cd libs/opengl && idris2 --install opengl.ipkg)
(cd libs/sdl3 && idris2 --install sdl3.ipkg)
idris2-rc2 --cg rc2 -p opengl -p sdl3 -o MyProgram MyProgram.idr
```

The program is compiled against SDL's headers. Where they are not on the C
compiler's default path, name them:

```sh
export IDRIS2_CFLAGS="$(pkg-config --cflags sdl3)"
export IDRIS2_LDFLAGS="$(pkg-config --libs-only-L sdl3)"
```

`tests/verify.sh` builds, installs and tests the package without a display.

## Example

```idris
import System.SDL3

loop : SDL [Plain] ()
loop = waitEvent (-1) >>= \case
  Just Quit => pure ()
  Just (KeyDown k) => if k.scancode == escape then pure () else loop
  _ => loop

main : IO ()
main = do
  r <- withSDL $ withWindow "hello" 640 480 [Resizable] $ Right <$> loop
  either printLn pure r
```

`libs/opengl/examples/Triangle.idr` draws with OpenGL.
