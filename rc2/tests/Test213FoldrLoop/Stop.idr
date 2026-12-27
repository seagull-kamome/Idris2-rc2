||| Leaving the program from an action in the middle: nothing after it runs.
module Main

import System

main : IO ()
main = for_ [the Int 1..1000000] $ \x => if x == 3 then exitWith (ExitFailure 7) else printLn x
