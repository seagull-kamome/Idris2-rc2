module Test171ArityRaiseCases.ArityRaiseResultWorld

import Data.IORef

-- `settle` acts and then returns an action. The token that its effects take is
-- a field of its last parameter, not a parameter. The effects must happen when
-- `settle` is called, once, and not when the returned action is.

data Out : Type -> Type where
  Give : a -> (1 w : %World) -> Out a

0 Act : Type -> Type
Act a = (1 w : %World) -> Out a

data Try : Type -> Type where
  Bad  : (1 w : %World) -> Try a
  Good : a -> (1 w : %World) -> Try a

act : IO a -> Act a
act io w = let MkIORes x w := toPrim io w in Give x w

run' : Act a -> IO a
run' f = primIO (\w => let Give x w := f w in MkIORes x w)

note : IORef (List String) -> String -> Act ()
note r s = act (modifyIORef r (s ::))

check : IORef (List String) -> Nat -> (1 w : %World) -> Try Nat
check r 0 w = let Give _ w := note r "refused" w in Bad w
check r n w = Good n w

%noinline
settle : IORef (List String) -> (1 found : Try Nat) -> Out (Act ())
settle r (Bad w) = let Give _ w := note r "failed" w in Give (\w => Give () w) w
settle r (Good n w) =
  let Give k w := act (length <$> readIORef r) w
      Give _ w := note r ("registered " ++ show (n + k)) w
   in Give (note r ("withdrawn " ++ show n)) w

-- Two callers, or `settle` would be inlined.
register, registerNext : IORef (List String) -> Nat -> Act (Act ())
register r n w = settle r (check r n w)
registerNext r n w = let Give _ w := note r "next" w in settle r (check r (S n) w)

shown : IORef (List String) -> String -> IO ()
shown r when = do
  xs <- readIORef r
  putStrLn (when ++ show (reverse xs))

-- The only argument of p is an Int. The closure already holds the world.
settleWith : IORef (List String) -> (1 p : Int -> Out Int) -> Int -> Out (Act ())
settleWith r p n =
  if n > 100 then settleWith r p (n - 1) else
    let Give k w := p n
     in Give (note r ("withdrawn " ++ show k)) w

start : String -> IORef (List String) -> (1 w : %World) -> Int -> Out Int
start s r w n = let Give _ w := note r (s ++ show n) w in Give n w

captured : IO ()
captured = for_ [start "registered ", start "signed "] $ \f => do
  r <- newIORef []
  withdraw <- run' (\w => settleWith r (f r w) 3)
  shown r "captured: "
  run' withdraw
  run' withdraw
  shown r "withdrawn twice: "

export
run : IO ()
run = do
  r <- newIORef []
  withdraw <- run' (register r 3)
  shown r "after registering: "
  run' withdraw
  run' withdraw
  shown r "after withdrawing twice: "
  _ <- run' (registerNext r 4)
  _ <- run' (register r 0)
  shown r "never withdrawn: "
  captured
