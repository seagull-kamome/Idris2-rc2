#pragma once

// The OpenGL entry points, as function pointers that look themselves up on
// their first call. No GL header and no GL library is needed: the address of
// a function comes from the window system's lookup function, set with
// idris2rc2_gl_setLoader. See ../../doc/opengl.md.

#include <stdint.h>

#if defined(_WIN32) && !defined(_WIN64)
#define IDRIS2RC2_GLAPI __stdcall
#else
#define IDRIS2RC2_GLAPI
#endif

// `getProcAddress` is a `void (*(*)(const char *))(void)`, the type of
// SDL_GL_GetProcAddress, glfwGetProcAddress and eglGetProcAddress.
void idris2rc2_gl_setLoader(void *getProcAddress);

// The address of the GL function `name`, or NULL.
void *idris2rc2_gl_lookup(const char *name);

#define IDRIS2RC2_GL_FN(ret, name, params, args)                               \
  extern ret(IDRIS2RC2_GLAPI *idris2rc2_gl_##name) params;
#include "idris2rc2_opengl_functions.inc"
#undef IDRIS2RC2_GL_FN
