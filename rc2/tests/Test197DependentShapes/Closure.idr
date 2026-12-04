module Test197DependentShapes.Closure

-- The dependent value is captured by a closure, which is called later.

import Test197DependentShapes.Common

mk : (k : Key) -> Value (vt k) -> (() -> String)
mk k v = \_ => encode (vt k) v

export
run : IO ()
run = do
  putStrLn (mk Enable False ())
  traverse_ (\k => putStrLn (mk k (dflt k) ())) allKeys
