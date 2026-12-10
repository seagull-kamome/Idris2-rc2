module Main

import System

-- `count == 0` on constant `Nat`s is folded to an `Int` 0 (natHack's `==`), the
-- scrutinee of a `Bool` case: NamedFold takes the branch.

entries : List String
entries = ["a", "b", "c"]

count : Nat
count = length entries

next : Nat -> Nat
next i = if count == 0 || i + 1 >= count then 0 else i + 1

-- an `Int` case on an `Int` 0/1 is folded as before
pick : Int -> String
pick k = case k of
  0 => "zero"
  1 => "one"
  _ => "many"

main : IO ()
main = do
  args <- getArgs
  printLn (map next [0, length args, 2])
  putStrLn (pick (cast (length args)) ++ " " ++ pick 1)
