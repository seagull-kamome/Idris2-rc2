module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Reading long Strings by character position and from the front
-- (rc2/doc/string-positions.md): contrib's parser, two readers of one String,
-- `strUncons` down to the end with every rest kept or none, `substr`, the
-- rest of a String iterator, and `++` onto a String whose front was dropped.
-- Each for a String of ASCII, one of kanji and one that mixes them. Then the
-- `char *` that C gets of a String, whatever lies between its cell and its bytes.

import Data.Buffer
import Data.List
import Data.String
import Data.String.Iterator as Iter
import Data.String.Parser

%default covering

record' : Parser Int
record' = do
  k <- some (satisfy (/= '='))
  skip (char '=')
  v <- takeWhile (/= ';')
  skip (char ';')
  pure (cast (length k) + strLength v)

parsed : String -> String
parsed s = case parse (many record' <* eos) s of
  Left err => err
  Right (ns, end) => "\{show (length ns)} records, sum \{show (sum ns)}, end \{show end}"

charAt : String -> Int -> Char
charAt s i = assert_total (strIndex s i)

-- How many characters equal the one `gap` further on, in turns.
twoReaders : Int -> Int -> Int -> String -> Int
twoReaders acc i gap s =
  if i + gap >= strLength s then acc
     else twoReaders (if charAt s i == charAt s (i + gap) then acc + 1 else acc) (i + 1) gap s

sumChars : Int -> String -> Int
sumChars acc s = case strUncons s of
  Nothing => acc
  Just (c, rest) => sumChars ((acc * 31 + ord c) `mod` 1000003) rest

rests : List String -> String -> List String
rests acc s = case strUncons s of
  Nothing => acc
  Just (_, rest) => rests (rest :: acc) rest

-- The String after `n` steps of an iterator.
after : Nat -> String -> String
after n s = Iter.withString s (go n)
  where
    go : Nat -> (1 it : StringIterator s) -> String
    go 0 it = Iter.withIteratorString s it id
    go (S k) it = case Iter.uncons s it of
      EOF => "too short"
      Character _ it' => go k it'

report : String -> String -> IO ()
report name unit = do
  let s = fastConcat (replicate 400 unit)
  putStrLn "\{name}: \{show (strLength s)} characters"
  putStrLn "  parser: \{parsed s}"
  putStrLn "  two readers: \{show (map (\gap => twoReaders 0 0 gap s) (the (List Int) [0, 10, 1000, strLength s `div` 2]))}"
  putStrLn "  uncons: \{show (sumChars 7 s)} \{show (sumChars 7 (s ++ "!"))}"
  let rs = rests [] s
  putStrLn "  every rest: \{show (length rs)}, \{show (foldl (\acc, r => (acc + strLength r) `mod` 1000003) 0 rs)}"
  let n = length s
  putStrLn "  substr: \{substr 3 5 s} \{substr (n `minus` 6) 100 s} \{show (strLength (substr 5000 n s))}"
  let rest = after 5000 s
  putStrLn "  iterator: \{show (strLength rest)} \{show (rest == substr 5000 n s)} \{show (after n s)}"
  let longer = assert_total (strTail s) ++ "end" ++ unit
  putStrLn "  tail then append: \{show (strLength longer)} \{pack [charAt longer (strLength longer - strLength unit - 1)]} \{show (sumChars 7 longer)}"

%foreign "C:idris2rc2_test215_length,libc,Test215StringPositions.h"
lengthInC : String -> Int

%foreign "C:idris2rc2_test215_sum,libc,Test215StringPositions.h"
sumInC : String -> Int

sumOfBytes : String -> IO Int
sumOfBytes s = do
  Just buffer <- newBuffer (stringByteLength s)
    | Nothing => pure (-1)
  setString buffer 0 s
  bytes <- traverse (getBits8 buffer) [0 .. stringByteLength s - 1]
  pure (foldl (\acc, b => (acc * 31 + cast b) `mod` 1000003) 7 bytes)

toC : String -> String -> IO ()
toC name s = do
  sum <- sumOfBytes s
  let same : String = if lengthInC s == stringByteLength s && sumInC s == sum then "the same" else "different"
  putStrLn "  \{name}: \{show (lengthInC s)} bytes, \{same} in C"

dropped : Nat -> String -> String
dropped 0 s = s
dropped (S k) s = dropped k (assert_total (strTail s))

passedToC : String -> IO ()
passedToC unit = do
  putStrLn "to C:"
  let long = fastConcat (replicate 700 unit)
  toC "short" (fastConcat (replicate 3 unit))
  toC "long" long
  toC "long, character \{show (charAt long 1500)} looked up" long
  let slice = dropped 1 long
  toC "slice" slice
  toC "slice of a slice" (dropped 50 slice)
  toC "what they are slices of" long
  toC "front dropped in place" (dropped 60 (fastConcat (replicate 700 unit)))
  toC "appended to" (long ++ slice)
  toC "slice appended to" (slice ++ unit)
  toC "literal" "リテラルの文字列"

main : IO ()
main = do
  report "ascii" "some key=and its value, number 42;"
  report "kanji" "名前=これは少し長めの文章で、値になります。;"
  report "mixed" "key名=é, 漢字 and 😀 in one value;"
  passedToC "名前a"
