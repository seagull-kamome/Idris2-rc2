module Main

-- The list supplied on entry must survive a later continue that supplies
-- the world in the same slot. Observe both the trip count and the last write.
import Data.IORef

%noinline
pairFor : Int -> (Int, Int)
pairFor n = if n < 4 then (n + 1, n * 3) else (n * 2, n - 5)

go : IORef Int -> (limit : Int) -> (Int -> (Int, Int)) -> Int -> List Int -> PrimIO Int
go ref limit f i [] w = MkIORes i w
go ref limit f i (v :: rest) w =
  if i >= limit then MkIORes i w
  else let (a, b) = f v in
       case toPrim (putStr (if a < 0 then show b else "") *> writeIORef ref (a + b)) w of
         MkIORes _ w' => go ref limit f (i + 1) rest w'

fill : IORef Int -> List Int -> IO Int
fill ref xs = fromPrim (go ref 3 pairFor 0 xs)

main : IO ()
main = do
  ref <- newIORef (the Int 0)
  first <- fill ref []
  printLn first
  for_ [[1,2,3], [4,5,6,7], [8], []] $ \xs => do
    fill ref xs >>= printLn
    readIORef ref >>= printLn
