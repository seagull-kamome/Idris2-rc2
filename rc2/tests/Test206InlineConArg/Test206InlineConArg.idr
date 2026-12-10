module Main

import System

-- A function that takes its argument apart is inlined where the caller passes
-- a constructor, when the alternative taken is small enough with the
-- constructor no longer built; a call passing a variable stays a call.

record Coord where
  constructor MkCoord
  x, y : Int32

inBounds : Coord -> Bool
inBounds (MkCoord x y) = x >= 0 && x < 80 && y >= 0 && y < 22

-- both arguments taken apart
within : Coord -> Coord -> Bool
within (MkCoord x y) (MkCoord w h) = x >= 0 && x < w && y >= 0 && y < h

-- the argument is also read whole: inlined only if small enough without the discount
orOrigin : Coord -> Coord
orOrigin c@(MkCoord x y) = if x >= 0 && x < 80 && y >= 0 && y < 22 then c else MkCoord 0 0

check : Int32 -> Int32 -> Bool
check x y = inBounds (MkCoord x y)

checkScaled : Int32 -> Int32 -> Bool
checkScaled x y = inBounds (MkCoord (x * 2) (y + 1))

checkVar : Coord -> Bool
checkVar c = inBounds c

main : IO ()
main = do
  args <- getArgs
  let n = cast {to = Int32} (length args)
  printLn (check n 3, check (-n) 0, check 79 21, check 80 21)
  printLn (checkScaled n 10, checkScaled 40 21, checkVar (MkCoord n n), checkVar (MkCoord 0 22))
  printLn (within (MkCoord n 2) (MkCoord 10 10), within (MkCoord 10 2) (MkCoord 10 10))
  printLn (map (.x) [orOrigin (MkCoord n 5), orOrigin (MkCoord 90 5)])
