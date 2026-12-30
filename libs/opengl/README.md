# opengl

`Graphics.GL` -- bindings to the core profile of OpenGL 3.3 to 4.6. `rc2`
backend only.

- `Graphics.GL.Raw.Core33` ... `Core46`: all functions and constants of one
  version, under their C names. Generated from the Khronos registry.
- `Graphics.GL`: loading, shaders, buffers and reading pixels as ordinary Idris
  functions.

The package makes no window and no context. `System.SDL3.GL` of
[`libs/sdl3`](../sdl3/README.md) does, or anything else with a
`getProcAddress`. `doc/opengl.md` has the design.

## Build and test

Needs a C compiler. Neither the package nor a program that uses it needs a GL
header or a GL library to build.

```sh
source env.sh                                   # from the repo root
(cd libs/opengl && idris2 --install opengl.ipkg)
idris2-rc2 --cg rc2 -p rc2base -p opengl -p sdl3 -o MyProgram MyProgram.idr
```

`tests/verify.sh` tests it with Mesa's software renderer and no display; it
needs `libs/sdl3`.

## Example

`examples/Triangle.idr` is a spinning triangle:

```sh
cd libs/opengl/examples
idris2-rc2 --cg rc2 -p rc2base -p sdl3 -p opengl -o Triangle Triangle.idr
build/exec/Triangle
```
