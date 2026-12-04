module Test197DependentShapes.Field

-- A constructor field whose type depends on the key held in another field. The Bool branch reads it, the
-- others pass it on, so it must not be held as a byte (a segfault under `--directive loosenative`).

import Test197DependentShapes.Common

data Rec : Type where
  MkRec : (k : Key) -> Value (vt k) -> Rec

%noinline
useRec : Rec -> String
useRec (MkRec k v) = encode (vt k) v

export
run : IO ()
run = do
  putStrLn (useRec (MkRec Enable False))
  traverse_ (\k => putStrLn (useRec (MkRec k (dflt k)))) allKeys
