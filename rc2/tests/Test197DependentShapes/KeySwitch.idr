module Test197DependentShapes.KeySwitch

-- A recursion that moves to another key on every round: the value it carries is a Bool, a Nat or a String
-- in turn, so one loop slot (or one parameter) holds a different representation each round.

import Test197DependentShapes.Common

next : Key -> Key
next Enable = Size
next Size = Name
next Name = Enable

conv : (k : Key) -> Value (vt k) -> Value (vt (next k))
conv Enable b = if b then 7 else 0
conv Size n = "n" ++ tally n
conv Name s = length s == 5

%noinline
spin : Nat -> (k : Key) -> Value (vt k) -> List String
spin Z k v = [encode (vt k) v]
spin (S n) k v = encode (vt k) v :: spin n (next k) (conv k v)

export
run : IO ()
run = do
  printLn (spin 6 Enable True)
  printLn (spin 6 Size 2)
  printLn (spin 6 Name "hello")
