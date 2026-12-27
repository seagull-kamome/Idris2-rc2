||| `for_`, `traverse_` and `sequence_` over a long list run in constant stack
||| (`rc2/doc/foldr-loop.md`), run each action once and in order, and mean what
||| they did in the applicatives that are not a loop.
module Main

import Control.Monad.State
import Data.IORef
import Data.List
import Data.Vect

long : Int
long = 300000

summing : ((Int -> IO ()) -> IO ()) -> IO ()
summing walk = do
    r <- newIORef 0
    walk (\x => modifyIORef r (+ x))
    readIORef r >>= printLn

-- Specialised to `IO` only once its dictionary is.
polymorphic : HasIO io => (Int -> io ()) -> List Int -> io ()
polymorphic f xs = for_ xs f

-- The order of the additions shows in the result.
polynomial : IO ()
polynomial = do
    r <- newIORef 7
    for_ [1..long] $ \x => modifyIORef r (\acc => (acc * 31 + x) `mod` 1000003)
    readIORef r >>= printLn

nested : IO ()
nested = for_ [the Int 1..3] $ \x => for_ (unpack "ab") $ \c => putStrLn (show x ++ show c)

stops : List Int -> Maybe ()
stops xs = for_ xs $ \x => if x > 3 then Nothing else Just ()

firstOver : List Int -> Either Int ()
firstOver xs = traverse_ (\x => if x > 3 then Left x else Right ()) xs

pairs : List Int -> List ()
pairs xs = for_ xs $ \x => if x == 2 then [(), ()] else [()]

visited : List Int -> List Int
visited xs = reverse (execState [] (for_ xs $ \x => modify (x ::)))

visitedIO : List Int -> StateT Int IO ()
visitedIO xs = for_ xs $ \x => do
    modify (+ x)
    s <- get
    lift (putStrLn "\{show x} \{show s}")

main : IO ()
main = do
    summing (for_ [1..long])
    summing (\f => traverse_ f [1..long])
    -- No closure here holds a counted value: 65,535 references saturate a count.
    sequence_ (map (\x => if x == long then printLn x else pure ()) [1..long])
    summing (\f => polymorphic f [1..long])
    summing (\f => for_ (Data.Vect.replicate 300000 (the Int 2)) f)
    polynomial
    nested
    for_ (the (List Int) []) printLn
    let act = for_ (the (List Int) [1, 2]) printLn
    act
    act
    printLn (stops [1, 2, 3], stops [1, 5, 2])
    printLn (firstOver [1, 2, 3], firstOver [1, 5, 4])
    printLn (length (pairs [1, 2, 2]))
    printLn (visited [3, 1, 2])
    execStateT 10 (visitedIO [1, 2]) >>= printLn
