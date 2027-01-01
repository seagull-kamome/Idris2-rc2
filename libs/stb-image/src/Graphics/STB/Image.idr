||| Reads and writes image files with stb_image: PNG, JPEG, BMP, TGA, GIF and a few
||| more in, PNG, JPEG, BMP and TGA out. An `Image` is its size and its pixels, 8 bits
||| for each channel, in one `Buffer`. The design, and why not to open images from
||| strangers with it: libs/stb-image/doc/stb-image.md.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Graphics.STB.Image

import Data.Buffer
import public Data.So

%default total

-------------------------------------------------------------------------------
-- Raw FFI

-- An `IDRIS2RC2_StbImage`.
data Result : Type where [external]

%foreign "CExpr:(idris2rc2_stb_image_info($1)),libidris2rc2_stb_image;libm,idris2rc2_stb_image_util.h"
prim__info : String -> PrimIO (Ptr Result)

%foreign "CExpr:(idris2rc2_stb_image_load($1, $2)),libidris2rc2_stb_image;libm,idris2rc2_stb_image_util.h"
prim__load : String -> Int32 -> PrimIO (Ptr Result)

%foreign "CExpr:(idris2rc2_stb_image_decode($1, $2, $3)),libidris2rc2_stb_image;libm,idris2rc2_stb_image_util.h"
prim__decode : Buffer -> Int -> Int32 -> PrimIO (Ptr Result)

%foreign "CExpr:(idris2rc2_stb_image_encode($1, $2, $3, $4, $5, $6)),libidris2rc2_stb_image;libm,idris2rc2_stb_image_util.h"
prim__encode : (format, quality, width, height, channels : Int32) -> Buffer -> PrimIO (Ptr Result)

%foreign "CExpr:(idris2rc2_stb_image_write($1, $2)),libidris2rc2_stb_image;libm,idris2rc2_stb_image_util.h"
prim__write : Ptr Result -> String -> PrimIO ()

%foreign "CExpr:(idris2rc2_stb_image_copy($1, $2)),libidris2rc2_stb_image;libm,idris2rc2_stb_image_util.h"
prim__copy : Ptr Result -> Buffer -> PrimIO ()

%foreign "CExpr:(idris2rc2_stb_image_free($1)),libidris2rc2_stb_image;libm,idris2rc2_stb_image_util.h"
prim__free : Ptr Result -> PrimIO ()

%foreign "CExpr:(((IDRIS2RC2_StbImage *)$1)->error),libidris2rc2_stb_image,idris2rc2_stb_image_util.h"
prim__error : Ptr Result -> PrimIO String

%foreign "CExpr:(((IDRIS2RC2_StbImage *)$1)->width),libidris2rc2_stb_image,idris2rc2_stb_image_util.h"
prim__width : Ptr Result -> PrimIO Int32

%foreign "CExpr:(((IDRIS2RC2_StbImage *)$1)->height),libidris2rc2_stb_image,idris2rc2_stb_image_util.h"
prim__height : Ptr Result -> PrimIO Int32

%foreign "CExpr:(((IDRIS2RC2_StbImage *)$1)->channels),libidris2rc2_stb_image,idris2rc2_stb_image_util.h"
prim__channels : Ptr Result -> PrimIO Int32

%foreign "CExpr:(((IDRIS2RC2_StbImage *)$1)->size),libidris2rc2_stb_image,idris2rc2_stb_image_util.h"
prim__size : Ptr Result -> PrimIO Int

-------------------------------------------------------------------------------
-- Images

||| What a pixel is made of.
public export
data Channels = Grey | GreyAlpha | RGB | RGBA

||| The number of bytes of a pixel.
public export
channelCount : Channels -> Int
channelCount Grey = 1
channelCount GreyAlpha = 2
channelCount RGB = 3
channelCount RGBA = 4

export
Eq Channels where
  a == b = channelCount a == channelCount b

export
Show Channels where
  show Grey = "Grey"
  show GreyAlpha = "GreyAlpha"
  show RGB = "RGB"
  show RGBA = "RGBA"

||| The value of one pixel.
public export
Pixel : Channels -> Type
Pixel Grey = Bits8
Pixel GreyAlpha = (Bits8, Bits8)
Pixel RGB = (Bits8, Bits8, Bits8)
Pixel RGBA = (Bits8, Bits8, Bits8, Bits8)

||| An image in memory. Its pixels can be changed in place.
export
record Image (c : Channels) where
  constructor MkImage
  imageWidth, imageHeight : Int
  -- Exactly `imageWidth * imageHeight * channelCount c` bytes.
  imageBytes : Buffer

||| The width in pixels, at least 1.
export
width : Image c -> Int
width = imageWidth

||| The height in pixels, at least 1.
export
height : Image c -> Int
height = imageHeight

||| The pixels themselves, not a copy: the rows from the top down, in a row the
||| pixels from the left, in a pixel the bytes in the order of its `Channels`, with
||| nothing in between. `width * height * channelCount c` bytes.
export
bytes : Image c -> Buffer
bytes = imageBytes

-------------------------------------------------------------------------------
-- Errors

||| What failed, on which file if there is one, and why.
public export
record ImageError where
  constructor MkImageError
  operation : String
  message : String

export
Show ImageError where
  show e = e.operation ++ ": " ++ e.message

-- Hands the result of a call to `use`, and releases it afterwards.
withResult : HasIO io => (operation : String) -> PrimIO (Ptr Result) ->
             (Ptr Result -> IO (Either ImageError a)) -> io (Either ImageError a)
withResult operation call use = liftIO $ do
  result <- primIO call
  if prim__nullAnyPtr (prim__forgetPtr result) /= 0
     then pure (Left (MkImageError operation "Out of memory"))
     else do
       answer <- checked result $ use result
       primIO (prim__free result)
       pure answer
  where
    checked : Ptr Result -> Lazy (IO (Either ImageError a)) -> IO (Either ImageError a)
    checked result next = do
      "" <- primIO (prim__error result)
        | message => pure (Left (MkImageError operation message))
      next

-- Runs `act` with the name of the operation on this file. C would stop at a NUL in
-- the file's name and open another file.
withPath : Applicative io => (name, path : String) -> ((operation : String) -> io (Either ImageError a)) ->
           io (Either ImageError a)
withPath name path act =
  if any (== '\0') (unpack path)
     then pure (Left (MkImageError "\{name} \{show path}" "NUL in the file name"))
     else act "\{name} \{path}"

copyOut : (operation : String) -> Ptr Result -> IO (Either ImageError Buffer)
copyOut operation result = do
  size <- primIO (prim__size result)
  Just to <- newBuffer size
    | Nothing => pure (Left (MkImageError operation "Out of memory"))
  primIO (prim__copy result to)
  pure (Right to)

-------------------------------------------------------------------------------
-- Reading

||| What a file says about itself.
public export
record ImageInfo where
  constructor MkImageInfo
  width, height : Int
  channels : Channels

export
Show ImageInfo where
  show i = "\{show i.width}x\{show i.height} \{show i.channels}"

||| The size and the channels of an image file, from its header alone. That the
||| rest of the file is sound is not checked.
export
imageInfo : HasIO io => (path : String) -> io (Either ImageError ImageInfo)
imageInfo path = withPath "imageInfo" path $ \operation => withResult operation (prim__info path) $ \result => do
  w <- primIO (prim__width result)
  h <- primIO (prim__height result)
  n <- primIO (prim__channels result)
  pure (Right (MkImageInfo (cast w) (cast h) (fromCount n)))
  where
    fromCount : Int32 -> Channels
    fromCount 1 = Grey
    fromCount 2 = GreyAlpha
    fromCount 3 = RGB
    fromCount _ = RGBA

toImage : {c : Channels} -> (operation : String) -> Ptr Result -> IO (Either ImageError (Image c))
toImage operation result = do
  w <- primIO (prim__width result)
  h <- primIO (prim__height result)
  map (MkImage (cast w) (cast h)) <$> copyOut operation result

||| Reads an image file, turning its pixels into the channels asked for: colour
||| becomes grey by its brightness, alpha is dropped or set to 255. The format is
||| told from the contents, not from the name. Of an animated GIF, the first frame.
export
loadImage : HasIO io => (c : Channels) -> (path : String) -> io (Either ImageError (Image c))
loadImage c path =
  withPath "loadImage" path $ \operation =>
    withResult operation (prim__load path (cast (channelCount c))) $ toImage operation

||| `loadImage` for a file that is already in memory.
export
decodeImage : HasIO io => (c : Channels) -> Buffer -> io (Either ImageError (Image c))
decodeImage c from = do
  size <- rawSize from
  withResult "decodeImage" (prim__decode from size (cast (channelCount c))) $ toImage "decodeImage"

-------------------------------------------------------------------------------
-- Writing

||| A format to write.
public export
data Format : Type where
  ||| Keeps every channel as it is.
  PNG : Format
  ||| Loses detail, more so at a low quality, and drops alpha.
  JPEG : (quality : Int) -> {auto 0 inRange : So (1 <= quality && quality <= 100)} -> Format
  ||| Keeps the alpha of `RGBA` only. Grey is written as RGB.
  BMP : Format
  ||| Keeps every channel as it is.
  TGA : Format

encoded : HasIO io => (operation : String) -> {c : Channels} -> Format -> Image c ->
          (Ptr Result -> IO (Either ImageError a)) -> io (Either ImageError a)
encoded operation format image =
  let (code, quality) = codes format
  in withResult operation $
       prim__encode code quality (cast image.imageWidth) (cast image.imageHeight)
                    (cast (channelCount c)) image.imageBytes
  where
    -- The codes are the `enum` of idris2rc2_stb_image_util.h.
    codes : Format -> (Int32, Int32)
    codes PNG = (0, 0)
    codes (JPEG quality) = (1, cast quality)
    codes BMP = (2, 0)
    codes TGA = (3, 0)

||| Writes an image file, over the one that is there. The format is the one given,
||| whatever the name ends in.
export
saveImage : HasIO io => {c : Channels} -> Format -> (path : String) -> Image c -> io (Either ImageError ())
saveImage format path image = withPath "saveImage" path $ \operation =>
  encoded operation format image $ \result => do
    primIO (prim__write result path)
    "" <- primIO (prim__error result)
      | message => pure (Left (MkImageError operation message))
    pure (Right ())

||| The bytes that `saveImage` would write.
export
encodeImage : HasIO io => {c : Channels} -> Format -> Image c -> io (Either ImageError Buffer)
encodeImage format image = encoded "encodeImage" format image $ copyOut "encodeImage"

-------------------------------------------------------------------------------
-- Images made by the program

-- The bytes of an image, if its sides are positive and a `Buffer` can hold it.
byteSize : Channels -> (w, h : Int) -> Maybe Int
byteSize c w h =
  let limit = 2147483647
  in if w >= 1 && h >= 1 && w <= limit && h <= limit && w * h <= limit `div` channelCount c
        then Just (w * h * channelCount c)
        else Nothing

||| An image with these bytes, in the order of `bytes`. The buffer is not copied, and
||| has to be exactly as large as the image.
export
fromBytes : HasIO io => (c : Channels) -> (w, h : Int) -> Buffer -> io (Either ImageError (Image c))
fromBytes c w h buffer = do
  size <- rawSize buffer
  pure $ if byteSize c w h == Just size
            then Right (MkImage w h buffer)
            else Left (MkImageError "fromBytes" "\{show size} bytes are not \{show w}x\{show h} \{show c}")

||| A new image, every byte 0: black, and transparent where there is alpha.
export
newImage : HasIO io => (c : Channels) -> (w, h : Int) -> io (Either ImageError (Image c))
newImage c w h = case byteSize c w h of
  Nothing => failed "No image can be \{show w}x\{show h} \{show c}"
  Just size => do
    Just buffer <- newBuffer size
      | Nothing => failed "Out of memory"
    pure (Right (MkImage w h buffer))
  where
    failed : String -> io (Either ImageError (Image c))
    failed = pure . Left . MkImageError "newImage"

-------------------------------------------------------------------------------
-- Pixels

-- The place of a pixel in the buffer.
offset : {c : Channels} -> Image c -> (x, y : Int) -> Maybe Int
offset image x y =
  if 0 <= x && x < image.imageWidth && 0 <= y && y < image.imageHeight
     then Just ((y * image.imageWidth + x) * channelCount c)
     else Nothing

||| The pixel in column `x` and row `y`, both from 0 at the top left. `Nothing`
||| outside the image.
export
getPixel : HasIO io => {c : Channels} -> Image c -> (x, y : Int) -> io (Maybe (Pixel c))
getPixel image x y = case offset image x y of
  Nothing => pure Nothing
  Just at => Just <$> get c at
  where
    byte : Int -> io Bits8
    byte = getBits8 image.imageBytes

    get : (d : Channels) -> Int -> io (Pixel d)
    get Grey at = byte at
    get GreyAlpha at = (,) <$> byte at <*> byte (at + 1)
    get RGB at = (\r, g, b => (r, g, b)) <$> byte at <*> byte (at + 1) <*> byte (at + 2)
    get RGBA at = (\r, g, b, a => (r, g, b, a)) <$> byte at <*> byte (at + 1) <*> byte (at + 2) <*> byte (at + 3)

||| Changes the pixel in column `x` and row `y`. Does nothing outside the image.
export
setPixel : HasIO io => {c : Channels} -> Image c -> (x, y : Int) -> Pixel c -> io ()
setPixel image x y pixel = whenJust (offset image x y) $ set c pixel
  where
    byte : Int -> Bits8 -> io ()
    byte = setBits8 image.imageBytes

    set : (d : Channels) -> Pixel d -> Int -> io ()
    set Grey v at = byte at v
    set GreyAlpha (v, a) at = byte at v *> byte (at + 1) a
    set RGB (r, g, b) at = byte at r *> byte (at + 1) g *> byte (at + 2) b
    set RGBA (r, g, b, a) at = byte at r *> byte (at + 1) g *> byte (at + 2) b *> byte (at + 3) a
