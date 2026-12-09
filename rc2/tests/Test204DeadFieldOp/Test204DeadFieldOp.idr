module Main

import Data.Fin
import Data.Vect
import System

grid : Vect 3 Nat
grid = [10, 20, 30]

-- `natToFin` builds `Yes (x + 1)` (`isLT`'s proof); the `case` on it folds away
-- and nothing reads the field.
lookupAt : Nat -> String
lookupAt k = case natToFin k 3 of
    Just i => show (index i grid)
    Nothing => "out of range"

main : IO ()
main = do
    args <- getArgs
    traverse_ (\k => putStrLn (lookupAt (length args + k))) (the (List Nat) [0, 1, 2, 3])
