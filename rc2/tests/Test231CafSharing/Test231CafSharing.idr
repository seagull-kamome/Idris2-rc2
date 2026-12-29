module Main

import Data.Stream

-- A single call fits in the fuel budget. Re-evaluating the whole tree does not.
walk : Int -> Int -> Int
walk 0 x = x
walk n x = walk (n - 1) (x + 1)

level0, level1, level2, level3, level4, level5 : Int
level0 = walk 4000 0
level1 = walk 4000 (level0 + level0)
level2 = walk 4000 (level1 + level1)
level3 = walk 4000 (level2 + level2)
level4 = walk 4000 (level3 + level3)
level5 = walk 4000 (level4 + level4)

-- A refused dependency must also prevent the caller from folding.
viaIO : Int
viaIO = unsafePerformIO (pure 1)

twice : Int
twice = viaIO + viaIO

-- A cycle through delayed fields must remain productive.
mutual
  evens : Stream Integer
  evens = 0 :: odds

  odds : Stream Integer
  odds = 1 :: evens

main : IO ()
main = do
  printLn level5
  printLn twice
  printLn (take 5 evens)
