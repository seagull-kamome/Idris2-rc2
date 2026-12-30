# opengl

`Graphics.GL` -- bindings to the core profile of OpenGL 3.3 to 4.6. `rc2`
backend only.

- `Graphics.GL`: shaders, uniforms, vertices and reading pixels, with types
  that keep a draw inside its vertices and a program with vertices of its own
  layout.
- `Graphics.GL.Raw`: all functions and constants under their C names. Generated
  from the Khronos registry. Only the version is checked.
- `Graphics.GL.Buffer`: buffers by hand, for the raw draws.

Every call has the type `GL v a`, a program for a context of version `v`: it
runs only where such a context is current, and a function newer than `v` does
not compile.

The package makes no window and no context. `System.SDL3` of
[`libs/sdl3`](../sdl3/README.md) does; another window library can, with
`Graphics.GL.Context.load` and `unsafeRunGL`. `doc/opengl.md` has the design,
`TODO.md` what is not checked yet.

## Build and test

Needs a C compiler. Neither the package nor a program that uses it needs a GL
header or a GL library to build.

```sh
source env.sh                                   # from the repo root
(cd libs/opengl && idris2 --install opengl.ipkg)
idris2-rc2 --cg rc2 -p rc2base -p opengl -p sdl3 -o MyProgram MyProgram.idr
```

`tests/verify.sh` tests it with Mesa's software renderer and no display; it
also builds `libs/sdl3`, so it needs SDL3.

## Example

`examples/Triangle.idr` is a spinning triangle:

```sh
cd libs/opengl/examples
idris2-rc2 --cg rc2 -p rc2base -p opengl -p sdl3 -o Triangle Triangle.idr
build/exec/Triangle
```
