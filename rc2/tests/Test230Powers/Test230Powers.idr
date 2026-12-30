module Main

import Data.Fin
import Data.List
import Data.List1
import Data.String
import Data.Vect
import Debug.Trace
import System

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

upTo : Nat -> List Nat
upTo Z = []
upTo (S n) = 0 :: map S (upTo n)

-- The comparison still goes through Ord Int before inlining.
upInt : Int -> List Nat
upInt n = if n <= 0 then [] else 0 :: map S (upInt (n - 1))

-- The first element and the step read parameters that stay the same.
from : Integer -> Integer -> Nat -> List Integer
from a d Z = []
from a d (S n) = a :: map (+ d) (from a d n)

-- The end has the first element itself.
doubles : Nat -> List1 Integer
doubles Z = 1 ::: []
doubles (S n) = 1 ::: map (* 2) (forget (doubles n))

-- It counts down a list, and leaves some elements out.
weights : List Nat -> List Integer
weights [] = []
weights (0 :: xs) = weights xs
weights (_ :: xs) = 1 :: map (* 3) (weights xs)

-- A `map` of one's own.
data Row a = Stop | Next a (Row a)

each : (a -> b) -> Row a -> Row b
each f Stop = Stop
each f (Next x r) = Next (f x) (each f r)

inRow : Nat -> Row String
inRow Z = Stop
inRow (S n) = Next "a" (each (++ "b") (inRow n))

texts : Row String -> List String
texts Stop = []
texts (Next x r) = x :: texts r

-- Taking four elements succeeds. Computing the fifth applies the step to 3.
%inline
stumbling : Integer -> Integer
stumbling 3 = assert_total (prim__crash _ "the step from 3")
stumbling n = n + 1

total
steps : Nat -> List Integer
steps Z = []
steps (S n) = 0 :: map stumbling (steps n)

%inline
fall : Integer -> Integer
fall 7 = assert_total (prim__crash _ "the step from 7")
fall n = n + 1

-- A safe comparison does not prove that the producer terminates.
unchecked : Int -> List Integer
unchecked n = if n <= 0 then [] else 0 :: map fall (unchecked (n - 1))

-- The comparison can have an effect in an argument or in its own body.
loudArg : Int -> List Nat
loudArg n = if trace "arg" n <= 0 then [] else 0 :: map S (loudArg (n - 1))

stop : Int -> Bool
stop 0 = trace "stop" True
stop _ = False

loudTest : Int -> List Nat
loudTest n = if stop n then [] else 0 :: map S (loudTest (n - 1))

-- These must stay: the first element, or the step, reads what changes.
odd : Nat -> List Nat
odd Z = []
odd (S n) = n :: map (+ n) (odd n)

swinging : Nat -> Integer -> List Integer
swinging Z d = []
swinging (S n) d = 1 :: map (+ d) (swinging n (negate d))

-- And this, where the last element is another.
other : Nat -> List Integer
other Z = [5]
other (S n) = 1 :: map (* 2) (other n)

-- The initial snoc list contributes elements.
extra : Nat -> List Integer
extra Z = []
extra (S n) = 0 :: Prelude.Types.List.mapAppend [< 7] (+ 1) (extra n)

-- Even a terminating producer can repeat an observable operation.
total
seed : Integer -> Nat -> List Integer
seed x Z = []
seed x (S n) = trace "seed" x :: map (+ 1) (seed x n)

total
noisy : Nat -> List Integer
noisy Z = []
noisy (S n) = 0 :: map (\x => trace "step" (x + 1)) (noisy n)

main : IO ()
main = do
  args <- getArgs
  let n = case args of
            _ :: a :: _ => the Nat (cast a)
            _ => 4
  printLn (foldl (+) 0 (upTo n))
  printLn (foldl (\s, i => s + finToInteger i) 0 (Data.Fin.List.allFins n))
  printLn (foldl (\s, i => s + finToInteger i) 0 (Data.Vect.allFins n))
  printLn (length (Data.Fin.List1.allFins n))
  printLn (foldl (+) 0 (from (cast n) 3 n))
  printLn (sum (upInt (cast n)))
  let k = min n 12
  printLn (unchecked (cast (min k 4)))
  printLn (loudArg (cast (min k 2)))
  printLn (loudTest (cast (min k 2)))
  printLn (forget (doubles k))
  printLn (weights [ x `mod` 3 | x <- upTo k ])
  printLn (texts (inRow (min k 4)))
  printLn (odd k)
  printLn (swinging k 2)
  printLn (other k)
  printLn (extra (min k 3))
  printLn (seed 0 (min k 4))
  printLn (noisy (min k 4))
  printLn (steps (min k 4))
  printLn (steps k)
