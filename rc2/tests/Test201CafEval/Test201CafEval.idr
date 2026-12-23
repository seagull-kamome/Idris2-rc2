module Main

import Data.IORef
import System
import System.Info

-- Compiler.RC2.Opts.StaticEval on the CAFs, on by default (rc2/doc/static-eval.md): a CAF whose value
-- needs nothing from run time is that value; one that touches the world or a foreign function
-- stays, and so do the calls inside functions unless `staticeval`. check.sh looks at the named
-- dump of this program built as it is, with `staticeval`, with `nocafeval` and with
-- `target-os=dynamic`.

%foreign "C:getpid,libc 6,unistd.h"
prim__getpid : Int

-- Evaluated: `elem` over a list, once `prim__os` is a literal.
onWindows : Bool
onWindows = isWindows

-- Evaluated: a list made by a recursive function.
table : List Int
table = map (* 2) [1, 2, 3]

-- Kept: `unsafePerformIO`, even of `pure`.
viaIO : Int
viaIO = unsafePerformIO (pure 1)

-- Kept: a mutable cell, made once.
counter : IORef Int
counter = unsafePerformIO (newIORef 3)

-- Kept: a foreign function with no `IO` in its type.
pid : Int
pid = prim__getpid

-- Kept: an effect.
noisy : Nat
noisy = unsafePerformIO (do putStrLn "noisy"; pure 1)

sumTo : Int -> Int
sumTo 0 = 0
sumTo n = n + sumTo (n - 1)

-- Kept unless `staticeval`: a call with a constant argument inside a function.
withCall : Int -> Int
withCall k = k + sumTo 10

main : IO ()
main = do
  printLn onWindows
  printLn table
  printLn viaIO
  modifyIORef counter (+ 1)
  printLn !(readIORef counter)
  printLn (pid > 0)
  printLn noisy
  args <- getArgs
  printLn (withCall (cast (length args)))
