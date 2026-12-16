||| Validate the final join-point pass's edge contract before emission.
module Compiler.RC2.JoinCheck

import Compiler.RC2.RCExp
import Compiler.RC2.Util
import Core.TT.Primitive
import Data.List
import Data.Maybe
import Data.SortedMap

%default covering

Scope : Type
Scope = SortedMap LocalId Rep

bind : Scope -> List (LocalId, Rep) -> Scope
bind = foldl (\env, (id, rep) => insert id rep env)

-- The producer passes boxed locals or materialized native locals of exactly
-- the parameter's representation. Inline expressions and structs cannot be
-- assigned to fresh join parameters by this pass.
sameSlot : Rep -> Rep -> Bool
sameSlot RBoxed RBoxed = True
sameSlot (RNative x) (RNative y) = x == y
sameSlot _ _ = False

describe : Rep -> String
describe RBoxed = "Boxed"
describe (RNative ty) = "Native " ++ show ty
describe (RInlineNative ty) = "InlineNative " ++ show ty
describe (RRet n _) = "Ret" ++ show n

arguments : Nat -> Nat -> Scope -> List (LocalId, Rep) -> List RCLocal -> Either String ()
arguments _ _ _ [] [] = Right ()
arguments label pos env ((_, want) :: ps) (arg :: args) = do
  got <- case arg of
    RCLoc id => maybe (Left ("jump j" ++ show label ++ " argument " ++ show pos ++
                             " uses unbound " ++ show id)) Right (lookup id env)
    _ => Right (localRepIn env arg)
  if sameSlot want got then arguments label (S pos) env ps args
    else Left ("jump j" ++ show label ++ " argument " ++ show pos ++ " expects " ++
               describe want ++ ", got " ++ describe got)
arguments label pos _ _ _ = Left ("jump j" ++ show label ++ " has wrong arity at argument " ++ show pos)

||| Labels bind in the scope that can jump, parameters in the destination
||| body. Every branch receives its predecessor environment. Loop entries
||| already carry a length proof; loop backedges must match the nearest loop.
export
checkJoinEdges : List (LocalId, Rep) -> RCExp -> Either String ()
checkJoinEdges args = visit (SortedMap.fromList args) empty Nothing
  where
    visit : Scope -> SortedMap Nat (List (LocalId, Rep)) -> Maybe Nat -> RCExp -> Either String ()
    visit env labels loop (RJoin _ label ps scope body) = do
      when (isJust (lookup label labels)) $ Left ("overlapping join j" ++ show label)
      params <- foldlM (\ctx, (id, rep) =>
                    if isJust (lookup id ctx) then Left ("join j" ++ show label ++ " rebinds " ++ show id)
                    else Right (insert id rep ctx)) env ps
      visit env (insert label ps labels) loop scope
      visit params labels loop body
    visit env labels loop (RJump _ label xs) = case lookup label labels of
      Nothing => Left ("jump to j" ++ show label ++ " outside its scope")
      Just ps => arguments label 1 env ps xs
    visit env labels loop (RLet _ id rep value body) = do
      visit env labels loop value
      visit (insert id rep env) labels loop body
    visit env labels loop (RConCase _ sc alts def) = do
      traverse_ (\(MkRConAlt _ _ tag fields body) =>
        let fieldRep = \k => case (localRepIn env sc, tag) of
                               (RRet _ layout, Just t) => maybe RBoxed (RNative . TPrim) (retFieldType layout t k)
                               _ => RBoxed
            fieldEnv = bind env (zipWith (\id, k => (id, fieldRep k)) fields [0 .. length fields])
        in visit fieldEnv labels loop body) alts
      traverse_ (visit env labels loop) def
    visit env labels _ (RLoop _ ps _ _ body) = visit (bind env ps) labels (Just (length ps)) body
    visit _ _ loop (RLoopContinue _ xs _) =
      if loop == Just (length xs) then Right () else Left "continue has no matching loop signature"
    visit env labels loop other = traverse_ (visit env labels loop) (children other)
