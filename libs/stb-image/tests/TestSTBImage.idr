||| `Graphics.STB.Image` on the files of `images/`, which ImageMagick made, and on what
||| it writes itself to `build/`. Run in this directory by `verify.sh`.
module TestSTBImage

import Data.Buffer
import Data.String
import Graphics.STB.Image

%default covering

-- "failed" for an error, whatever it is.
orFailed : IO (Either ImageError a) -> (a -> IO ()) -> IO ()
orFailed act use = act >>= \case
  Left e => putStrLn "failed: \{show e}"
  Right a => use a

pixels : {c : Channels} -> Show (Pixel c) => Image c -> IO ()
pixels image = for_ [0 .. height image - 1] $ \y => do
  row <- for [0 .. width image - 1] $ \x => getPixel image x y
  putStrLn "  \{unwords (map (maybe "-" show) row)}"

size : {c : Channels} -> Image c -> Int
size image = width image * height image * channelCount c

-- A loop, because `for` over a list this long runs out of stack.
same : {c : Channels} -> Image c -> Image c -> IO Bool
same a b = if width a == width b && height a == height b then go 0 else pure False
  where
    go : Int -> IO Bool
    go i = if i >= size a then pure True else do
      x <- getBits8 (bytes a) i
      y <- getBits8 (bytes b) i
      if x == y then go (i + 1) else pure False

reading : IO ()
reading = do
  putStrLn "what the headers say"
  for_ ["rgb.png", "rgba.png", "palette.png", "flat.jpg", "animated.gif", "rgb.bmp"] $ \name =>
    orFailed (imageInfo "images/\{name}") $ \info => putStrLn "  \{name} \{show info}"
  for_ ["rgb.png", "palette.png", "rgb.bmp"] $ \name => do
    putStrLn "\{name} as RGB"
    orFailed (loadImage RGB "images/\{name}") pixels
  putStrLn "rgba.png as RGBA"
  orFailed (loadImage RGBA "images/rgba.png") pixels
  putStrLn "rgba.png without its alpha"
  orFailed (loadImage RGB "images/rgba.png") pixels
  putStrLn "rgb.png as Grey and GreyAlpha"
  orFailed (loadImage Grey "images/rgb.png") pixels
  orFailed (loadImage GreyAlpha "images/rgb.png") pixels
  putStrLn "the first frame of animated.gif"
  orFailed (loadImage RGB "images/animated.gif") pixels
  putStrLn "flat.jpg is close to (200, 100, 50)"
  orFailed (loadImage RGB "images/flat.jpg") $ \image => do
    Just (r, g, b) <- getPixel image 7 7
      | Nothing => putStrLn "  no pixel"
    printLn (abs (cast {to = Int} r - 200) <= 3, abs (cast {to = Int} g - 100) <= 3, abs (cast {to = Int} b - 50) <= 3)

-- Writes an image in a format, to a file and to memory, and reads both again.
roundTrip : {c : Channels} -> String -> Format -> Image c -> IO ()
roundTrip name format image = orFailed (saveImage format "build/\{name}" image) $ \_ =>
  orFailed (loadImage c "build/\{name}") $ \fromFile =>
  orFailed (encodeImage format image) $ \encoded =>
  orFailed (decodeImage c encoded) $ \fromMemory => do
    a <- same image fromFile
    b <- same image fromMemory
    orFailed (imageInfo "build/\{name}") $ \info =>
      putStrLn "  \{name} \{show info}: file \{show a}, memory \{show b}"

-- A pattern in which no two rows and no two channels are alike.
pattern : (c : Channels) -> (w, h : Int) -> IO (Either ImageError (Image c))
pattern c w h = newImage c w h >>= \case
  Left e => pure (Left e)
  Right image => do
    fill image 0
    pure (Right image)
  where
    fill : Image c -> Int -> IO ()
    fill image i = when (i < size image) $ do
      setBits8 (bytes image) i (cast (i * 7 + i `div` 11))
      fill image (i + 1)

writing : IO ()
writing = do
  putStrLn "written and read again"
  orFailed (pattern Grey 5 7) $ roundTrip "grey.png" PNG
  orFailed (pattern GreyAlpha 5 7) $ roundTrip "greyalpha.png" PNG
  orFailed (pattern RGB 5 7) $ \image => do
    roundTrip "rgb.png" PNG image
    roundTrip "rgb.bmp" BMP image
    roundTrip "rgb.tga" TGA image
  orFailed (pattern RGBA 5 7) $ \image => do
    roundTrip "rgba.png" PNG image
    roundTrip "rgba.bmp" BMP image
    roundTrip "rgba.tga" TGA image
  orFailed (pattern RGB 300 200) $ roundTrip "larger.png" PNG
  putStrLn "a JPEG is smaller at a lower quality"
  orFailed (pattern RGB 64 64) $ \image =>
    orFailed (encodeImage (JPEG 95) image) $ \fine =>
    orFailed (encodeImage (JPEG 10) image) $ \coarse => do
      a <- rawSize fine
      b <- rawSize coarse
      printLn (b < a)

changing : IO ()
changing = do
  putStrLn "a new image, changed"
  orFailed (newImage RGB 2 2) $ \image => do
    setPixel image 1 0 (1, 2, 3)
    setPixel image 2 0 (9, 9, 9)
    setPixel image 0 (-1) (9, 9, 9)
    pixels image
    outside <- traverse (uncurry (getPixel image)) [(2, 0), (0, 2), (-1, 0), (0, -1)]
    printLn outside
  putStrLn "an image from bytes"
  Just buffer <- newBuffer 6
    | Nothing => putStrLn "no buffer"
  for_ [0 .. 5] $ \i => setBits8 buffer i (cast (i * 10))
  orFailed (fromBytes RGB 2 1 buffer) pixels
  orFailed (fromBytes RGB 3 1 buffer) pixels
  orFailed (fromBytes RGB (-2) (-1) buffer) pixels

refusing : IO ()
refusing = do
  putStrLn "errors"
  for_ ["images/missing.png", "images/truncated.png", "TestSTBImage.idr", "images/rgb.png\0.txt"] $ \path =>
    orFailed (loadImage RGB path) $ \_ => putStrLn "read \{show path}"
  orFailed (imageInfo "images/missing.png") printLn
  Just empty <- newBuffer 0
    | Nothing => putStrLn "no buffer"
  orFailed (decodeImage RGB empty) $ \_ => putStrLn "read nothing"
  orFailed (newImage RGB 0 1) $ \_ => putStrLn "made an empty image"
  orFailed (newImage RGBA 2147483647 2147483647) $ \_ => putStrLn "made a huge image"
  orFailed (newImage Grey 65536 1) $ \wide => do
    orFailed (saveImage (JPEG 90) "build/wide.jpg" wide) $ \_ => putStrLn "cut a wide image"
    orFailed (encodeImage TGA wide) $ \_ => putStrLn "cut a wide image"
    orFailed (saveImage PNG "build/missing/wide.png" wide) $ \_ => putStrLn "made a directory"
    orFailed (saveImage PNG "/dev/full" wide) $ \_ => putStrLn "filled a full disk"

main : IO ()
main = reading *> writing *> changing *> refusing
