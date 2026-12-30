# `Graphics.GL`

## The generated layer

`tools/gen_gl_raw.py` reads the Khronos registry, `gl.xml`, and writes for each
function and constant of the core profile up to 4.6 (657 and 1,367):

- `support/c/idris2rc2_opengl_functions.inc`: the C type of each function;
- `src/Graphics/GL/Raw/V<x>_<y>.idr`: what version x.y added, as far as the
  core profile kept it;
- `src/Graphics/GL/Raw/Core<xy>.idr`: everything in the core profile of x.y.

The output is checked in, so a build needs neither Python nor `gl.xml`. To
renew it:

```sh
python3 tools/gen_gl_raw.py path/to/gl.xml .
```

`gl.xml` is at https://github.com/KhronosGroup/OpenGL-Registry (`xml/gl.xml`)
and in Debian's package `khronos-api`. It is under the Apache License 2.0.

A program imports the `Core` module of the version it asks its context for; a
call to a newer function then fails to compile, not at run time.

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
(what `glEnable` accepts, say) are not types here.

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

`Graphics.GL` covers the calls that a raw declaration makes awkward because
they take or fill C memory: shader sources, compile and link logs, single
object names, uploads from a `CArray`, `glReadPixels`, `mat4` uniforms.
Textures, framebuffers and uniform buffers go through the raw modules for now.

`Float32` is a `Double` in Idris code that a `CArray` stores as a C `float`,
which is what vertex data and matrices are made of.

Shaders, programs, buffers and vertex arrays are numbers in a record of their
own, so they cannot be mixed up. They are deleted explicitly, not by a
finalizer: `glDelete*` needs the context to be current on the calling thread,
and a finalizer runs on whichever thread drops the last reference.

`bufferData` returns after OpenGL has copied the array. Calls that make OpenGL
keep a pointer into the program's memory (`glVertexAttribPointer` with no
buffer bound, persistent mapping) are not wrapped.

## Threads

A context is current on one thread at a time, and every function here acts on
the context that is current on the calling thread.

## Errors

`takeErrors` empties `glGetError`. For more detail ask for a debug context
(`GLConfig.debug`) and read `glGetDebugMessageLog` (4.3) once a frame. A
`glDebugMessageCallback` in Idris is not offered: a driver may call it from a
thread of its own.
