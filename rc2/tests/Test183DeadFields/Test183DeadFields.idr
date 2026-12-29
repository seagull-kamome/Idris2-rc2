module Main

-- Compiler.RC2.Opts.DeadFields (rc2/doc/dead-fields.md): a result taken apart at once, some fields
-- unread, comes from a copy that does not make them. myLTE's copy makes no proof and is a loop;
-- stats's copy does not count; the field noisy leaves out is made by an IO action, which still runs;
-- a field naming a CAF that prints is not left out.

import Data.Nat

%cg rc2 deadfields

-- upstream's isLTE under another name: a recursion that rebuilds its proof
myLTE : (m, n : Nat) -> Dec (LTE m n)
myLTE Z n = Yes LTEZero
myLTE (S k) Z = No succNotLTEzero
myLTE (S k) (S j) = case myLTE k j of
                         No contra => No (contra . fromLteSucc)
                         Yes prf => Yes (LTESucc prf)

within : Nat -> Nat -> Bool
within k n = case myLTE k n of
                  Yes _ => True
                  No _ => False

-- a pair of which the caller reads one half
stats : List Int -> (Int, Int)
stats [] = (0, 0)
stats (x :: xs) = case stats xs of
                       (s, c) => (s + x, c + 1)

total' : List Int -> Int
total' xs = case stats xs of (s, _) => s

-- the field left out is made by an IO action; the action still runs
noisy : Int -> (Int, Int)
noisy x = let y = unsafePerformIO (do putStrLn ("side effect for " ++ show x); pure (x * 2))
          in (x + 1, y)

firstOnly : Int -> Int
firstOnly x = case noisy x of (a, _) => a

-- a CAF whose first evaluation prints: naming it in a field evaluates it, so that field stays
noisyCaf : Int
noisyCaf = unsafePerformIO (do putStrLn "the CAF is evaluated"; pure 7)

countCaf : Nat -> (Int, Int)
countCaf Z = (0, noisyCaf)
countCaf (S k) = case countCaf k of (a, b) => (a + 1, b)

cafFirst : Nat -> Int
cafFirst n = case countCaf n of (a, _) => a

-- Both implementations display as Main.split. Both callers read only the first field.
data Two = MkTwo Integer Integer | None

interface Split a where
  split : Integer -> a -> Two

data A = MkA Integer
data B = MkB Integer

Split A where
  split 0 (MkA x) = MkTwo (x + 1) (x * 7)
  split n (MkA x) = if x == 0 then None else split (n - 1) (MkA (x - 1))

Split B where
  split 0 (MkB x) = MkTwo (x + 1000) (x * 9)
  split n (MkB x) = if x == 0 then None else split (n - 1) (MkB (x - 2))

%noinline
splitA : Integer -> Integer
splitA n = case split 3 (MkA n) of
                MkTwo f _ => f
                None => 0

%noinline
splitB : Integer -> Integer
splitB n = case split 3 (MkB n) of
                MkTwo f _ => f
                None => 0

main : IO ()
main = do
  printLn (map (\k => within k 50) [0, 49, 50, 51, 100])
  printLn (within 3000 3001)
  printLn (total' [1 .. 1000])
  printLn (firstOnly 20)
  printLn (cafFirst 5)
  printLn (map splitA [10, 20, 2])
  printLn (map splitB [10, 20, 4])
