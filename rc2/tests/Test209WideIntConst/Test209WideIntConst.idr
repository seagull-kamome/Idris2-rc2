module Main

-- Out-of-range (wide) Integer literals stage through one lazily
-- initialised accessor per distinct literal instead of re-parsing the
-- decimal string at every use: the hot loop's value is unchanged, a
-- wide BI inside a constructor-shaped constant still renders and runs
-- (the const-con exclusion stands -- the accessor is a call, not a
-- static initializer), and four threads racing the accessor's
-- claim/store/wait agree with the serial result.
--
-- (The Show instance is hand-written: the pinned toolchain's
-- `deriving Show` keyword no longer parses; the constructors are
-- named MkWid/Flag because `data Wid = Wid ...` -- a constructor
-- named like its type -- trips an unrelated name-resolution error.)

import System.Concurrency.RC2

loop : Nat -> Integer -> Integer
loop Z acc = acc
loop (S k) acc = loop k ((acc * 3 + 12345) `mod` 18446744073709551616)

hot : Integer
hot = loop 1000000 1

data Wid = MkWid Integer | Flag Bool

Show Wid where
  show (MkWid i) = "MkWid " ++ show i
  show (Flag b) = "Flag " ++ show b

constCon : List Wid
constCon = [MkWid 18446744073709551616, Flag True,
            MkWid (-9223372036854775808 - 1), Flag False, MkWid 42]

w : Nat -> Integer
w k = loop (1000 + k) 1 + 18446744073709551616

main : IO ()
main = do
  printLn hot
  printLn constCon
  hs <- traverse (\k => forkJoin (pure (w k))) [1 .. 4]
  rs <- traverse join hs
  printLn (sum rs == sum (map w [1 .. 4]))