# `Graphics.STB.Image`: image files for rc2

## Why stb_image

Nothing for Idris 2 read PNG or JPEG into pixels when this was written (January
2027). Of the C libraries tried under rc2:

| | for | against |
|---|---|---|
| stb_image | plain C, two headers, no dependencies, public domain or MIT | no WebP; see "Security" |
| ImageMagick | over 200 formats, editing | about 100 MB; headers and library names differ between 6 and 7 |
| OpenCV | vision, machine learning | about 140 MB; C++ only, so it needs a shim of its own |

## Security

`stb_image.h` opens with a note that recommends
[Wuffs](https://github.com/google/wuffs-mirror-release-c) where security is a
priority, and stb's README warns that fixes may take a long time and that holes are
discussed in public. A decoder in C that reads a hostile file can be made to write
where it should not, and no type on the Idris side prevents that. So: fine for
files of your own, not for what strangers upload.

The size is not limited either. A small file can claim a huge image; `imageInfo`
tells the size from the header before `loadImage` allocates it.

## Why the headers are here

stb is meant to be copied into the project that uses it, and is not packaged alike:
Debian has a `libstb`, others the headers only, and the versions differ by years.
`support/c/stb` holds unmodified copies, and its README the commit. They are compiled
as `static`, so a program can link another copy of stb.

## The C side

`support/c` is a shim rather than `CExpr:` declarations on stb itself, because a call
of stb returns its pixels, two sides, a channel count and a message through pointers
and globals. The shim returns them as one `IDRIS2RC2_StbImage`, which `withResult`
releases on every path. It also:

- reads the message right after the call, on the same thread;
- opens the files itself, so that an error says what the system said;
- encodes to memory first and then writes, because stb ignores the errors of
  `fwrite`: a full disk would count as success;
- refuses what stb would get wrong: a JPEG or TGA over 65535 pixels wide or high
  (the sides would be cut to 16 bits), and more than 512 MiB of pixels.

The pixels are copied once, from stb's memory into the `Buffer`.

## What the types guarantee

| what | by |
|---|---|
| The `Buffer` of an `Image c` has exactly `width * height * channelCount c` bytes. | The constructor is private; `fromBytes` checks the size, and a `Buffer` never changes its size. |
| A pixel is read and written with the channels the image has. | `Pixel c`. |
| The quality of a JPEG is 1 to 100. | `JPEG` wants a proof of `So`, found at compile time for a literal. Use `choose` for a number known only at run time. |

`tests/Rejected.idr` has programs that break these and have to be refused.

Coordinates are checked at run time: outside the image `getPixel` is `Nothing` and
`setPixel` does nothing. A loop over every pixel is faster on `bytes`.

An `Image` is mutable, and `bytes` and `fromBytes` share the buffer and do not copy it.

## What the decoder does to the pixels

- 16-bit channels are cut to 8, HDR is mapped to 8 bits with stb's default gamma.
- Grey comes from colour by brightness, `(77 r + 150 g + 29 b) / 256`.
- Alpha is not multiplied in, and dropping it leaves the colours as they are.
- The orientation in a photo's EXIF data is ignored: a picture from a phone may
  lie on its side.
- Colour profiles are ignored.
