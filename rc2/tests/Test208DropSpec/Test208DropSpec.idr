||| Taking a constructor apart without building one of the same name: a
||| unique cell gives its fields' references to them and frees only its
||| shell, a shared one is dup'd and dropped as before
||| (rc2/doc/reuse-analysis.md, "Unpacking a unique scrutinee").
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Main

import Data.List
import Data.String

countChars : List (String, String) -> Int -> Int
countChars [] acc = acc
countChars ((a, b) :: rest) acc = countChars rest (acc + cast (length a) + cast (length b))

pairs : Nat -> List (String, String)
pairs n = map (\i => (show i, "x" ++ show i)) [0 .. n]

main : IO ()
main = do
  -- unique: the list is built here and consumed once
  printLn (countChars (pairs 1000) 0)
  -- shared: the same list is read twice, so every cell is shared on the first walk
  let ps = pairs 1000
  printLn (countChars ps 0)
  printLn (countChars ps 0)
  -- the strings survive their cells
  putStrLn (unwords (map fst (take 3 ps)))
