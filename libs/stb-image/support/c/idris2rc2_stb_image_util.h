#ifndef IDRIS2RC2_STB_IMAGE_UTIL_H
#define IDRIS2RC2_STB_IMAGE_UTIL_H

#include <stdint.h>

// What a call gives back: pixels when an image was read, a file's bytes when one
// was made. `error` is empty on success. Released by idris2rc2_stb_image_free.
typedef struct {
  char error[128];
  int32_t width;
  int32_t height;
  int32_t channels; // in the file, not in `data`
  int64_t size;
  int64_t capacity;
  unsigned char *data;
} IDRIS2RC2_StbImage;

// The order of the constructors of `Format`.
enum {
  IDRIS2RC2_STB_IMAGE_PNG,
  IDRIS2RC2_STB_IMAGE_JPEG,
  IDRIS2RC2_STB_IMAGE_BMP,
  IDRIS2RC2_STB_IMAGE_TGA
};

// All of these return NULL when there is no memory even for the result.
IDRIS2RC2_StbImage *idris2rc2_stb_image_info(const char *path);
IDRIS2RC2_StbImage *idris2rc2_stb_image_load(const char *path, int32_t channels);
IDRIS2RC2_StbImage *idris2rc2_stb_image_decode(const void *bytes, int64_t size,
                                               int32_t channels);
IDRIS2RC2_StbImage *idris2rc2_stb_image_encode(int32_t format, int32_t quality,
                                               int32_t width, int32_t height,
                                               int32_t channels,
                                               const void *pixels);
// Writes the bytes of an encoded image to a file; on failure sets `error`.
void idris2rc2_stb_image_write(IDRIS2RC2_StbImage *image, const char *path);
void idris2rc2_stb_image_copy(const IDRIS2RC2_StbImage *image, void *to);
void idris2rc2_stb_image_free(IDRIS2RC2_StbImage *image);

#endif
