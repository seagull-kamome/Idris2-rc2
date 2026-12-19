||| Text.Encoding.UTF8: encoding of each sequence length and the
||| boundaries between them, the round trip, and a long text (termui
||| encodes whole frames, tens of thousands of characters).
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Main

import Data.List
import Text.Encoding.UTF8

%default total

check : String -> Bool -> IO ()
check what ok = putStrLn ((if ok then "ok   " else "FAIL ") ++ what)

main : IO ()
main = do
  check "one byte" (encode ['A'] == [0x41])
  check "two bytes" (encode ['\xE9'] == [0xC3, 0xA9])
  check "three bytes" (encode ['\x3042'] == [0xE3, 0x81, 0x82])
  check "four bytes" (encode ['\x1F600'] == [0xF0, 0x9F, 0x98, 0x80])
  check "the boundaries between lengths"
    (map (length . encode . pure . chr) [0x7F, 0x80, 0x7FF, 0x800, 0xFFFF, 0x10000] == [1, 2, 2, 3, 3, 4])
  check "order is kept" (encode ['a', '\x3042', 'b'] == [0x61, 0xE3, 0x81, 0x82, 0x62])
  check "round trip" (decode (encode (unpack "abc\x3042\x1F600z")) == unpack "abc\x3042\x1F600z")
  let long = replicate 50000 '\x3042' ++ replicate 50000 'x'
  check "a long text" (length (encode long) == 200000)
