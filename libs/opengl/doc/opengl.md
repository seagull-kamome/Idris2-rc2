# `Graphics.GL`

## The generated layer

`tools/gen_gl_raw.py` reads the Khronos registry, `gl.xml`, and writes for each
function and constant of the core profile up to 4.6 (657 and 1,367):

- `support/c/idris2rc2_opengl_functions.inc`: the C type of each function;
- `src/Graphics/GL/Raw/V<x>_<y>.idr`: what version x.y added, as far as the
  core profile kept it;
- `src/Graphics/GL/Raw.idr`: all of them.

The output is checked in, so a build needs neither Python nor `gl.xml`. To
renew it:

```sh
python3 tools/gen_gl_raw.py path/to/gl.xml .
```

`gl.xml` is at https://github.com/KhronosGroup/OpenGL-Registry (`xml/gl.xml`)
and in Debian's package `khronos-api`. It is under the Apache License 2.0.

A function that is newer than OpenGL 3.3 takes an erased proof that the context
has it, which Idris finds by itself:

```idris
glClear           : (mask : Bits32) -> GL ctx ()
glDispatchCompute : {auto 0 has : So (ctx `atLeast` V4_3)} -> ... -> GL ctx ()
```

| GL | Idris |
|---|---|
| `GLenum`, `GLbitfield`, `GLuint` | `Bits32` |
| `GLint`, `GLsizei` | `Int32` |
| `GLboolean`, `GLubyte` | `Bits8` |
| `GLfloat`, `GLdouble` | `Double` (rounded at the call for `GLfloat`) |
| `GLintptr`, `GLsizeiptr` | `Int` |
| `const GLchar *` | `String` |
| other pointers, `GLsync`, `GLDEBUGPROC` | `AnyPtr` |

Constants are plain numbers, so rc2 folds them. OpenGL's groups of constants
(what `glEnable` accepts, say) are not types here (`TODO.md`).

## `GL v`

`GL v a` is a program for a context of version `v` or newer. It is `IO`
underneath, with no cost at run time, but only `unsafeRunGL` turns it into an
`IO`, and that is for window libraries: `System.SDL3.runGL` makes the window's
context current and then runs the program. So an OpenGL call with no context,
before `load`, on another thread or for a newer version does not compile. A
program that works for every version is written with a variable, `GL v ()`.

## Finding the functions

There is no `-lGL`. A GL library exports only old functions on some systems,
and the driver's are to be had from the window system's lookup function. `load`
stores that function's address (`SDL_GL_GetProcAddress`,
`glfwGetProcAddress`, `eglGetProcAddress`); the package depends on none of
these libraries.

Each function is a C function pointer that starts out pointing at a small
function which looks the real one up, stores it in the pointer and calls it.
So the first call costs a lookup, later ones an indirect call, and with
`--gc-sections` a program holds only the functions it calls. A function the
driver does not have, or a call before `load`, prints the function's name and
aborts. Some drivers return an address for functions they do not have, which is
why `load` checks the context's version as well.

The addresses are process-wide. On Windows they may differ between contexts of
different drivers; a program that has two such contexts at once is not
supported.

## The written layer

`Graphics.GL` covers the calls where a mistake reads or writes past the end of
something, and the ones a raw declaration makes awkward because they take or
fill C memory.

A `Layout` is the list of what a vertex carries, `[Vec2, Vec3]` for a position
and a color. It is the index of two types:

- `Mesh layout n` is `n` vertices, or `n` indices into some, that OpenGL keeps.
  `newMesh` wants a proof that the array holds exactly `n` vertices of the
  layout, and `newIndexedMesh` takes the indices as `Fin`s. Nothing else can
  change them, so `draw`, which draws all, cannot read past the end, and
  `drawRange` takes a proof that its range is inside.
- `Program layout` is a linked program whose vertex shader reads that layout.
  The shader is a string, so this is not a proof from the text: `linkProgram`
  asks OpenGL what the shader reads and fails on a difference. After that
  `draw` only accepts a mesh of the same layout.

`Uniform type` remembers its program, and `uniform` compares the type with the
shader's, so `setUniform` can neither hit another program nor pass a wrong
type. `Shader stage` keeps the stages apart in `linkProgram`. `getInteger`
takes only names for which OpenGL writes one number; for `GL_VIEWPORT` it
writes four, over whatever is next to a single variable.

Two things are checked at run time, because no type here says them. Drawing or
deleting a deleted `Mesh` does nothing: OpenGL gives its numbers out again, and
they may belong to a smaller mesh by then. `readRGBA8` sets aside what the program has set with
`glPixelStorei` or bound to `GL_PIXEL_PACK_BUFFER`, as `GL_PACK_ROW_LENGTH`
makes `glReadPixels` write past an array of the right size.

Objects are deleted explicitly, not by a finalizer: `glDelete*` needs the
context to be current on the calling thread, and a finalizer runs on whichever
thread drops the last reference. Closing the window frees what is left.

`Graphics.GL.Buffer` has buffers and vertex arrays without these guarantees,
for the raw draws. Textures, framebuffers and uniform buffers go through the
raw module for now. Calls that make OpenGL keep a pointer into the program's
memory (`glVertexAttribPointer` with no buffer bound, persistent mapping) are
not wrapped.

`Float32` is a `Double` in Idris code that a `CArray` stores as a C `float`,
which is what vertex data and matrices are made of.

## Errors

`takeErrors` empties `glGetError`. For more detail ask for a debug context
(`GLConfig.debug`) and read `glGetDebugMessageLog` (4.3) once a frame. A
`glDebugMessageCallback` in Idris is not offered: a driver may call it from a
thread of its own.
