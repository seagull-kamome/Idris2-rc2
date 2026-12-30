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

// Ten times the major version of the current context plus the minor, or 0 when
// there is no OpenGL.
int32_t idris2rc2_gl_contextVersion(void);

// Input `index` of a linked program, as location << 32 | type. The location is
// -1 for a built-in such as gl_VertexID; the type is 0 for an array.
int64_t idris2rc2_gl_activeInput(uint32_t program, uint32_t index);

// The type of a uniform of a linked program, or 0 when it has none of that
// name outside a uniform block.
uint32_t idris2rc2_gl_uniformType(uint32_t program, const char *name);

// glReadPixels of four bytes to a pixel and no gaps, into `width * height * 4`
// bytes, whatever the program has set with glPixelStorei or bound to
// GL_PIXEL_PACK_BUFFER.
void idris2rc2_gl_readRGBA8(int32_t x, int32_t y, int32_t width, int32_t height,
                            uint8_t *pixels);
