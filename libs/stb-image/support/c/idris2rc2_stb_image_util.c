#include "idris2rc2_stb_image_util.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Static, so that a program may link another copy of stb.
#define STB_IMAGE_STATIC
#define STB_IMAGE_IMPLEMENTATION
#define STBI_FAILURE_USERMSG
#include "stb_image.h"

#define STB_IMAGE_WRITE_STATIC
#define STB_IMAGE_WRITE_IMPLEMENTATION
#define STBI_WRITE_NO_STDIO
#include "stb_image_write.h"

// stb_image_write keeps its sizes in `int` and, when a growing array passes that,
// goes on with a null pointer. Its arrays at most double, so this much is safe.
#define IDRIS2RC2_STB_IMAGE_MAX_ENCODE ((int64_t)1 << 29)

static void idris2rc2_stb_image_fail(IDRIS2RC2_StbImage *image,
                                     const char *message) {
  snprintf(image->error, sizeof image->error, "%s", message);
}

static void idris2rc2_stb_image_take(IDRIS2RC2_StbImage *image,
                                     unsigned char *pixels, int32_t channels) {
  image->data = pixels;
  if (pixels)
    image->size = (int64_t)image->width * image->height * channels;
  else
    idris2rc2_stb_image_fail(image, stbi_failure_reason());
}

IDRIS2RC2_StbImage *idris2rc2_stb_image_info(const char *path) {
  IDRIS2RC2_StbImage *image = calloc(1, sizeof *image);
  if (!image)
    return NULL;
  FILE *file = fopen(path, "rb");
  if (!file) {
    idris2rc2_stb_image_fail(image, strerror(errno));
    return image;
  }
  if (!stbi_info_from_file(file, &image->width, &image->height, &image->channels))
    idris2rc2_stb_image_fail(image, stbi_failure_reason());
  fclose(file);
  return image;
}

IDRIS2RC2_StbImage *idris2rc2_stb_image_load(const char *path, int32_t channels) {
  IDRIS2RC2_StbImage *image = calloc(1, sizeof *image);
  if (!image)
    return NULL;
  FILE *file = fopen(path, "rb");
  if (!file) {
    idris2rc2_stb_image_fail(image, strerror(errno));
    return image;
  }
  unsigned char *pixels = stbi_load_from_file(file, &image->width, &image->height,
                                              &image->channels, channels);
  idris2rc2_stb_image_take(image, pixels, channels);
  fclose(file);
  return image;
}

IDRIS2RC2_StbImage *idris2rc2_stb_image_decode(const void *bytes, int64_t size,
                                               int32_t channels) {
  IDRIS2RC2_StbImage *image = calloc(1, sizeof *image);
  if (!image)
    return NULL;
  if (size > INT_MAX) {
    idris2rc2_stb_image_fail(image, "File too large");
    return image;
  }
  unsigned char *pixels = stbi_load_from_memory(
      bytes, (int)size, &image->width, &image->height, &image->channels, channels);
  idris2rc2_stb_image_take(image, pixels, channels);
  return image;
}

static void idris2rc2_stb_image_append(void *context, void *data, int size) {
  IDRIS2RC2_StbImage *image = context;
  if (image->error[0])
    return;
  if (image->size + size > image->capacity) {
    int64_t capacity = 2 * image->capacity + size;
    unsigned char *grown = realloc(image->data, (size_t)capacity);
    if (!grown) {
      idris2rc2_stb_image_fail(image, "Out of memory");
      return;
    }
    image->data = grown;
    image->capacity = capacity;
  }
  memcpy(image->data + image->size, data, (size_t)size);
  image->size += size;
}

IDRIS2RC2_StbImage *idris2rc2_stb_image_encode(int32_t format, int32_t quality,
                                               int32_t width, int32_t height,
                                               int32_t channels,
                                               const void *pixels) {
  IDRIS2RC2_StbImage *image = calloc(1, sizeof *image);
  if (!image)
    return NULL;
  // Both formats keep the sides in 16 bits, and stb would cut a longer one.
  int short_sides = format == IDRIS2RC2_STB_IMAGE_JPEG || format == IDRIS2RC2_STB_IMAGE_TGA;
  if ((int64_t)width * height * channels > IDRIS2RC2_STB_IMAGE_MAX_ENCODE ||
      (short_sides && (width > 65535 || height > 65535))) {
    idris2rc2_stb_image_fail(image, "Image too large for the format");
    return image;
  }
  stbi_write_func *append = idris2rc2_stb_image_append;
  int ok = 0;
  switch (format) {
  case IDRIS2RC2_STB_IMAGE_PNG:
    ok = stbi_write_png_to_func(append, image, width, height, channels, pixels, 0);
    break;
  case IDRIS2RC2_STB_IMAGE_JPEG:
    ok = stbi_write_jpg_to_func(append, image, width, height, channels, pixels, quality);
    break;
  case IDRIS2RC2_STB_IMAGE_BMP:
    ok = stbi_write_bmp_to_func(append, image, width, height, channels, pixels);
    break;
  case IDRIS2RC2_STB_IMAGE_TGA:
    ok = stbi_write_tga_to_func(append, image, width, height, channels, pixels);
    break;
  }
  if (!ok && !image->error[0])
    idris2rc2_stb_image_fail(image, "Encoding failed");
  if (!image->error[0] && image->size > INT_MAX)
    idris2rc2_stb_image_fail(image, "Image too large for the format");
  return image;
}

void idris2rc2_stb_image_write(IDRIS2RC2_StbImage *image, const char *path) {
  FILE *file = fopen(path, "wb");
  if (!file) {
    idris2rc2_stb_image_fail(image, strerror(errno));
    return;
  }
  size_t size = (size_t)image->size;
  if (fwrite(image->data, 1, size, file) != size)
    idris2rc2_stb_image_fail(image, strerror(errno));
  // A full disk may only show when the last of the file is flushed.
  if (fclose(file) != 0 && !image->error[0])
    idris2rc2_stb_image_fail(image, strerror(errno));
}

void idris2rc2_stb_image_copy(const IDRIS2RC2_StbImage *image, void *to) {
  memcpy(to, image->data, (size_t)image->size);
}

void idris2rc2_stb_image_free(IDRIS2RC2_StbImage *image) {
  // stb_image allocates with malloc as well.
  free(image->data);
  free(image);
}
