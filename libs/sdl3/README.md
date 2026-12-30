# sdl3

`System.SDL3` -- bindings to [SDL3](https://www.libsdl.org/): windows, input
events and OpenGL contexts. `rc2` backend only. The OpenGL functions
themselves are in [`libs/opengl`](../opengl/README.md).

`doc/sdl3.md` has the design and what is not covered yet.

## Build and test

Needs SDL 3.2 or later with its headers, `pkg-config` and a C compiler, e.g.
`nix-shell -p sdl3 pkg-config gcc gmp gnumake`, or `libsdl3-dev` on Ubuntu
25.04 or later.

```sh
source env.sh                                   # from the repo root
(cd libs/sdl3 && idris2 --install sdl3.ipkg)
idris2-rc2 --cg rc2 -p sdl3 -o MyProgram MyProgram.idr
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

loop : Window -> IO ()
loop w = waitEvent (-1) >>= \case
  Just Quit => pure ()
  Just (KeyDown k) => if k.scancode == escape then pure () else loop w
  _ => loop w

main : IO ()
main = do
  r <- withSDL [Video] $ withWindow "hello" 640 480 [Resizable] $ \w => Right <$> loop w
  either printLn pure r
```

`libs/opengl/examples/Triangle.idr` draws with OpenGL.
