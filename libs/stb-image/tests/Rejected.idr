||| Misuse that must not compile. `verify.sh` only checks this module: a `failing`
||| block is an error unless its body fails with that message.
module Rejected

import Data.Buffer
import Graphics.STB.Image

-- The same calls where they are allowed.
allowed : Image RGB -> IO (Either ImageError ())
allowed image = setPixel image 0 0 (255, 0, 0) *> saveImage (JPEG 90) "out.jpg" image

chosen : Int -> Maybe Format
chosen quality = case choose (1 <= quality && quality <= 100) of
  Left _ => Just (JPEG quality)
  Right _ => Nothing

failing "Mismatch between: RGBA and RGB"
  otherChannels : Image RGBA -> Image RGB
  otherChannels image = image

failing "Mismatch between"
  missingAlpha : Image RGBA -> IO ()
  missingAlpha image = setPixel image 0 0 (the (Bits8, Bits8, Bits8) (255, 0, 0))

failing "Can't find an implementation for So"
  noQuality : Format
  noQuality = JPEG 0

failing "Can't find an implementation for So"
  tooMuchQuality : Format
  tooMuchQuality = JPEG 101

failing "imageBytes"
  wrongSize : Image RGB -> Buffer
  wrongSize = imageBytes
