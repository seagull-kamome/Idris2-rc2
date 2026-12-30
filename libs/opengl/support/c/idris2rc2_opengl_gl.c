#include "idris2rc2_opengl_gl.h"

#include <stdio.h>
#include <stdlib.h>

typedef void (*idris2rc2_gl_function)(void);

static idris2rc2_gl_function (*idris2rc2_gl_getProcAddress)(const char *);

void idris2rc2_gl_setLoader(void *getProcAddress) {
  idris2rc2_gl_getProcAddress =
      (idris2rc2_gl_function(*)(const char *))getProcAddress;
}

void *idris2rc2_gl_lookup(const char *name) {
  return idris2rc2_gl_getProcAddress
             ? (void *)idris2rc2_gl_getProcAddress(name)
             : NULL;
}

static void *idris2rc2_gl_require(const char *name) {
  void *f = idris2rc2_gl_lookup(name);
  if (!f) {
    fprintf(stderr, "opengl: %s: %s\n", name,
            idris2rc2_gl_getProcAddress
                ? "the OpenGL driver does not have this function"
                : "called before Graphics.GL.load");
    abort();
  }
  return f;
}

// One object and one function per entry point, not one table: with
// -ffunction-sections -fdata-sections the linker drops the ones a program
// does not call.
#define IDRIS2RC2_GL_FN(ret, name, params, args)                               \
  static ret IDRIS2RC2_GLAPI idris2rc2_gl_first_##name params {                \
    idris2rc2_gl_##name = (ret(IDRIS2RC2_GLAPI *) params)idris2rc2_gl_require( \
        "gl" #name);                                                           \
    return idris2rc2_gl_##name args;                                           \
  }                                                                            \
  ret(IDRIS2RC2_GLAPI *idris2rc2_gl_##name) params = idris2rc2_gl_first_##name;
#include "idris2rc2_opengl_functions.inc"
