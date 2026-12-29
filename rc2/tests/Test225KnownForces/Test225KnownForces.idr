module Main

import System
import Debug.Trace

useTwice : Lazy Int -> Int
useTwice x = x + x

size : Lazy (List Int) -> Int
size xs = cast (length xs)

%noinline
known : Int -> Int -> Int
known i acc = if i < 10
                 then known (i + 1) (acc + useTwice (the (Lazy Int) 7) + size [])
                 else acc

%noinline
unknown : Lazy Int -> Int
unknown x = x + x

main : IO ()
main = do
  args <- getArgs
  let n = cast {to = Int} (length args)
  printLn (known n 0)
  printLn (unknown (delay (trace "forced" (n + 4))))
  printLn (unknown (delay (trace "again" (n + 1))))
