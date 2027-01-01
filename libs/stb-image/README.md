# stb-image

`Graphics.STB.Image` -- read and write image files, with
[stb_image](https://github.com/nothings/stb). `rc2` backend only.

| | formats |
|---|---|
| reads | PNG, JPEG, BMP, TGA, GIF (the first frame), PSD, HDR, PNM (binary) |
| writes | PNG, JPEG, BMP, TGA |

WebP and AVIF are not among them.

An `Image RGB` is a width, a height and one `Buffer` with 8 bits for each channel,
rows from the top, nothing in between: what a terminal, a texture or a tensor
wants. Its type says which channels a pixel has.

**Use it for images you trust.** The authors of stb_image point to another library
where security matters, and say that fixes may take long. Do not open images that
strangers send you with it ([`doc/stb-image.md`](doc/stb-image.md), "Security").

[`TODO.md`](TODO.md) lists what is missing.

## Example

```idris
import Graphics.STB.Image

main : IO ()
main = do
  Right image <- loadImage RGB "photo.jpg"
    | Left e => printLn e
  putStrLn "\{show (width image)}x\{show (height image)}"
  Just (r, g, b) <- getPixel image 0 0
    | Nothing => pure ()
  setPixel image 0 0 (255 - r, 255 - g, 255 - b)
  Right () <- saveImage PNG "photo.png" image
    | Left e => printLn e
  pure ()
```

`bytes image` is the `Buffer`. `fromBytes RGB w h buffer` makes an image of one, and
`decodeImage` and `encodeImage` do in memory what `loadImage` and `saveImage` do with
files.

## Build and test

Needs a C compiler and nothing else: stb's two headers come with the package.

```sh
source env.sh                                   # from the repo root
(cd libs/stb-image && idris2 --install stb-image.ipkg)
idris2-rc2 --cg rc2 -p stb-image -o MyProgram MyProgram.idr
```

`tests/verify.sh` builds, installs and tests the package.

The package is under the BSD 3-Clause License. `support/c/stb` is Sean Barrett's and
in the public domain or under the MIT License.
