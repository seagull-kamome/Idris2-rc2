module Main

import Data.IORef

-- A library of exported functions (a pure one, a String, an Integer, and three with IO: two that
-- return IO () and one IO Int); Add2Lib.idr is this file with other names, so that the
-- two are compiled from identical definitions (and so get identical internal names).
-- The Idris `main` is never run.

%export "C:lib2_add_two"
add : Int -> Int -> Int
add x y = x + y

%export "C:lib2_greet"
greet : String -> String
greet s = "hi, " ++ s

%export "C:lib2_total"
mulAdd : Integer -> Integer -> Integer
mulAdd a b = a * b + 1

-- State of the library itself: an IORef behind a CAF. `bump` and `addTo` return IO () (a `void`
-- function in C, the world not among its arguments), `count` reads it back.
%noinline
counter : IORef Int
counter = unsafePerformIO (newIORef 0)

%export "C:lib2_bump"
bump : IO ()
bump = do
  n <- readIORef counter
  writeIORef counter (n + 1)

%export "C:lib2_add_to"
addTo : Int32 -> Int32 -> IO ()
addTo a b = do
  n <- readIORef counter
  writeIORef counter (n + cast (a + b))

%export "C:lib2_count"
count : IO Int
count = readIORef counter

main : IO ()
main = putStrLn "never run"
