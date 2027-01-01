module Main

-- One value referenced more often than a count can hold (65,535), from four
-- threads at once, and dropped again by all of them (rc2/doc/concurrency.md,
-- "The count at REFCOUNT_MAX"). Not in LEAK_SENSITIVE_TESTS: a value whose
-- count has reached the maximum is never freed. Also run under
-- ThreadSanitizer by tsan.sh.

import System.Concurrency.RC2

copies : Nat -> String -> List String
copies Z _ = []
copies (S k) s = s :: copies k s

intact : String -> List String -> Nat
intact s = length . filter (== s)

name : Int -> String
name r = "a string on the heap, round " ++ show r

-- The lists live together, then each thread drops one of them.
round : Int -> IO Bool
round r = do
  let s = name r
  hs <- traverse (\_ => forkJoin (pure (copies 20000 s))) [the Int 1 .. 4]
  ls <- traverse join hs
  ds <- traverse (\l => forkJoin (pure (intact (name r) l))) ls
  ns <- traverse join ds
  pure (all (== 20000) ns && s == name r)

main : IO ()
main = do
  oks <- traverse round [1 .. 20]
  printLn (length (filter id oks))
