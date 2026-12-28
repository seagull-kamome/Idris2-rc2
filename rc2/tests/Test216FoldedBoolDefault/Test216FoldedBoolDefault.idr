module Main

-- `ix a == ix b` has constant operands only once the record's field is known,
-- after NamedFold. ConstFold then has the `Int` 0 or 1 under a `case` with a
-- default branch, since `/=` on `Bool` writes out one constructor. `r` must be
-- used once: a record used twice is not inlined.

data P = L | E

ix : P -> Nat
ix L = 0
ix E = 1

record R where
  constructor MkR
  eq : P -> P -> Bool
  other : P -> P -> Bool

r : R
r = MkR (\a, b => ix a == ix b) (\a, b => True)

main : IO ()
main = putStrLn (if False /= r.eq L E then "wrong" else "right")
