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
                : "called before Graphics.GL.Context.load");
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
#undef IDRIS2RC2_GL_FN

int32_t idris2rc2_gl_contextVersion(void) {
  if (!idris2rc2_gl_lookup("glGetIntegerv"))
    return 0;
  int32_t major = 0, minor = 0;
  idris2rc2_gl_GetIntegerv(0x821B /* GL_MAJOR_VERSION */, &major);
  idris2rc2_gl_GetIntegerv(0x821C /* GL_MINOR_VERSION */, &minor);
  return major * 10 + minor;
}

int64_t idris2rc2_gl_activeInput(uint32_t program, uint32_t index) {
  int32_t room = 0, count = 0, location = -1;
  uint32_t type = 0;
  idris2rc2_gl_GetProgramiv(program, 0x8B8A /* GL_ACTIVE_ATTRIBUTE_MAX_LENGTH */,
                            &room);
  char *name = calloc((size_t)room + 1, 1);
  if (name) {
    idris2rc2_gl_GetActiveAttrib(program, index, room, NULL, &count, &type, name);
    location = idris2rc2_gl_GetAttribLocation(program, name);
    free(name);
  }
  return (int64_t)location * ((int64_t)1 << 32) | (count == 1 ? type : 0);
}

uint32_t idris2rc2_gl_uniformType(uint32_t program, const char *name) {
  if (idris2rc2_gl_GetUniformLocation(program, name) < 0)
    return 0;
  uint32_t index = UINT32_MAX;
  idris2rc2_gl_GetUniformIndices(program, 1, &name, &index);
  int32_t type = 0;
  if (index != UINT32_MAX)
    idris2rc2_gl_GetActiveUniformsiv(program, 1, &index,
                                     0x8A37 /* GL_UNIFORM_TYPE */, &type);
  return (uint32_t)type;
}

void idris2rc2_gl_readRGBA8(int32_t x, int32_t y, int32_t width, int32_t height,
                            uint8_t *pixels) {
  // GL_PACK_ALIGNMENT, _ROW_LENGTH, _SKIP_ROWS, _SKIP_PIXELS
  static const uint32_t names[4] = {0x0D05, 0x0D02, 0x0D03, 0x0D04};
  static const int32_t plain[4] = {4, 0, 0, 0};
  int32_t kept[4] = {0}, buffer = 0;
  for (int i = 0; i < 4; ++i) {
    idris2rc2_gl_GetIntegerv(names[i], &kept[i]);
    idris2rc2_gl_PixelStorei(names[i], plain[i]);
  }
  idris2rc2_gl_GetIntegerv(0x88ED /* GL_PIXEL_PACK_BUFFER_BINDING */, &buffer);
  idris2rc2_gl_BindBuffer(0x88EB /* GL_PIXEL_PACK_BUFFER */, 0);
  idris2rc2_gl_ReadPixels(x, y, width, height, 0x1908 /* GL_RGBA */,
                          0x1401 /* GL_UNSIGNED_BYTE */, pixels);
  idris2rc2_gl_BindBuffer(0x88EB, (uint32_t)buffer);
  for (int i = 0; i < 4; ++i)
    idris2rc2_gl_PixelStorei(names[i], kept[i]);
}
