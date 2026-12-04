module Main

-- Three shapes of a value whose type depends on another value (`Value (vt k)`: a Bool, a Nat or a String
-- by the key), next to Test184DependentParam, Test185DependentFold, Test186DependentPtr,
-- Test188DependentEveryPath and Test195DependentWorld (rc2/doc/native-type-inference.md, "Types that depend
-- on a value"; issue #343). The default build holds such a value boxed:
--   Field      a constructor field
--   KeySwitch  a recursion that changes the key (and so the representation) on every round
--   Closure    a closure that captures it
-- Under `--directive loosenative` (no declared-type table, no every-path rule) KeySwitch and Closure
-- segfault.

import Test197DependentShapes.Field
import Test197DependentShapes.KeySwitch
import Test197DependentShapes.Closure

main : IO ()
main = do
  Field.run
  KeySwitch.run
  Closure.run
