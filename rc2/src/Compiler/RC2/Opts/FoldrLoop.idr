||| A `foldr` over a list whose step returns a function (`for_`, `traverse_` and
||| `sequence_` in `IO`) starts from the first element instead of the last: one
||| step is applied at a time, the fold of the rest a closure it is given, so a
||| step that ends in applying that closure is a loop after the early inline.
||| Design: `rc2/doc/foldr-loop.md`. Disable with `--directive nofoldrloop`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.FoldrLoop

import Compiler.RC2.Emit.Util
import Compiler.RC2.Opts.ArityRaise
import Compiler.RC2.RCExp
import Compiler.RC2.Util

import Core.CompileExpr
import Core.Context
import Core.Core

import Control.Monad.Identity
import Data.List
import Data.List1
import Data.SortedMap
import Data.SortedSet

%default covering

||| A step known at a call of `foldr`: `partial fn missing caps`.
record Step where
  constructor MkStep
  fn : Name
  missing : Nat
  caps : List RCLocal

||| What one loop is made for: the step's function and missing count, its captures
||| and the start value, each a constant or (`Nothing`) a parameter of the loop.
LoopKey : Type
LoopKey = (Name, Nat, List (Maybe RCLocal))

record Loops where
  constructor MkLoops
  known : SortedMap LoopKey Name
  made : List (Name, RCDef)

data LoopTable : Type where

||| `loop params z xs w`: `z w` at the end of the list, else `step x rest w` with
||| `rest` the closure `loop params z xs'`.
loopDef : {auto v : Ref VarId Int} -> Name -> LoopKey -> Core RCDef
loopDef name (fn, missing, fixed) = do
    args <- traverse (maybe (RCLoc <$> freshVarId) pure) fixed
    xs <- freshVarId
    w <- freshVarId
    x <- freshVarId
    rest <- freshVarId
    acc <- freshVarId
    act <- freshVarId
    let params = mapMaybe (\(f, a) => if isJust f then Nothing else idOf a) (zip fixed args)
        z = fromMaybe RCNull (last' args)
        full = take (minus (length args) 1) args ++ [RCLoc x, RCLoc acc]
        stepped : RCExp :=
            case missing of
                 S (S Z) => RLet EmptyFC act RBoxed (RAppName EmptyFC Nothing fn full)
                                 (RApp EmptyFC Nothing (RCLoc act) (RCLoc w ::: []))
                 S (S (S Z)) => RAppName EmptyFC Nothing fn (full ++ [RCLoc w])
                 _ => RUnderApp EmptyFC fn (minus missing 3) (full ++ [RCLoc w])
        body = RConCase EmptyFC (RCLoc xs)
                 [ MkRConAlt (builtin "NIL") NIL (Just 0) [] (RApp EmptyFC Nothing z (RCLoc w ::: []))
                 , MkRConAlt (builtin "CONS") CONS (Just 1) [x, rest]
                       (RLet EmptyFC acc RBoxed (RUnderApp EmptyFC name 1 (map RCLoc (params ++ [rest]))) stepped) ]
                 Nothing
    pure (MkRCFun (map (\i => (i, RBoxed)) (params ++ [xs, w])) RBoxed False body)
  where
    builtin : String -> Name
    builtin s = NS (mkNamespace "_builtin") (UN (Basic s))

||| What the pass knows of the program's functions.
record Known where
  constructor MkKnown
  ||| Those whose tails are all closures.
  returnsClosure : SortedSet Name
  ||| Those that only call another one with their parameters or constants: a dictionary's
  ||| method, mostly.
  forwards : SortedMap Name (List LocalId, Name, List RCLocal)
  ||| Those that return their one parameter.
  identities : SortedSet Name

||| A fold over a list: the step, the start value and the list.
record Fold where
  constructor MkFold
  step : RCLocal
  start : RCLocal
  list : RCLocal

||| The fold `f args` is, through `forwards`. A `Vect` is a list at run time, and its
||| `foldrImpl step start id xs` is `foldr step start xs`.
foldOf : Known -> (fuel : Nat) -> Name -> List RCLocal -> Maybe Fold
foldOf known fuel f args =
    case (dumpName f, args) of
         ("Prelude.Types.foldr_Foldable_List", [c, z, xs]) => Just (MkFold c z xs)
         ("Data.Vect.foldrImpl", [c, z, RCConstPartial g 1 [], xs]) =>
             if contains g known.identities then Just (MkFold c z xs) else Nothing
         _ => case (fuel, lookup f known.forwards) of
                   (S k, Just (params, g, as)) =>
                       let given : SortedMap LocalId RCLocal := fromList (zip params args)
                       in foldOf known k g (map (\a => maybe a (\i => fromMaybe a (lookup i given)) (idOf a)) as)
                   _ => Nothing

||| A fold step takes the element and the accumulator. Its prefix may call
||| a function on the element to build an action (`f x` in `traverse_`).
||| Keep the existing guard on the last parameter, here the accumulator.
usesAccumulator : List (LocalId, Rep) -> RCExp -> RCExp -> Bool
usesAccumulator [] _ _ = True
usesAccumulator args@(_ :: _) _ value = used value
  where
    w : LocalId
    w = fst (last args)

    direct : RCExp -> Bool
    direct (RApp _ _ f args) = f == RCLoc w || elem (RCLoc w) (forget args)
    direct (RAppName _ _ _ args) = elem (RCLoc w) args
    direct (RExtPrim _ _ _ args _) = elem (RCLoc w) args
    direct (RV _ v) = v == RCLoc w
    direct _ = False

    used : RCExp -> Bool
    used e = direct e || any used (children e)

||| Every fold over a list with a known step whose two arguments leave a closure
||| to apply, as a closure over the loop made for it. With the names of the loops.
|||
||| `unspecialised`: the program before `SpecClosure`, which has clones of
||| `foldrImpl` called under other names.
export
applyFoldrLoop : {auto v : Ref VarId Int} -> (unspecialised : List (Name, RCDef)) -> List (Name, RCDef) -> Core (SortedSet Name, List (Name, RCDef))
applyFoldrLoop unspecialised defs = do
    t <- newRef LoopTable (MkLoops empty [])
    let plan = closurePlan usesAccumulator defs
        worldUsers : SortedSet Name := fromList (mapMaybe (\(n, d) => if contains n plan && usesWorld d then Just n else Nothing) defs)
        known = MkKnown (difference plan worldUsers)
                        (fromList (mapMaybe forward defs ++ mapMaybe forward unspecialised))
                        (fromList (mapMaybe identity' unspecialised))
    defs' <- traverse (\(n, d) => (n,) <$> rewriteDef t known n d) defs
    loops <- get LoopTable
    pure (fromList (map fst loops.made), loops.made ++ defs')
  where
    -- An effect in front of the closure would move into it.
    usesWorld : RCDef -> Bool
    usesWorld (MkRCFun _ _ _ body) = mentionsLocal RCWorld body
    usesWorld _ = False

    forward : (Name, RCDef) -> Maybe (Name, (List LocalId, Name, List RCLocal))
    forward (n, MkRCFun args _ _ (RAppName _ Nothing g as)) = Just (n, (map fst args, g, as))
    forward _ = Nothing

    identity' : (Name, RCDef) -> Maybe Name
    identity' (n, MkRCFun [(x, _)] _ _ (RV _ v)) = if v == RCLoc x then Just n else Nothing
    identity' _ = Nothing

    loopFor : Ref LoopTable Loops -> Name -> LoopKey -> Core Name
    loopFor t caller key = do
        loops <- get LoopTable
        case lookup key loops.known of
             Just n => pure n
             Nothing => do
                 -- the caller is this module's own, so the name is unique in an incremental build too
                 let n = MN ("rc2_foldrLoop_" ++ cName caller) (cast (length loops.made))
                 d <- loopDef n key
                 put LoopTable (MkLoops (insert key n loops.known) ((n, d) :: loops.made))
                 pure n

    constant : RCLocal -> Maybe RCLocal
    constant l = if isJust (idOf l) then Nothing else Just l

    -- The closure `loop .. xs` for the fold `f args`; without its list, one that misses it too.
    looped : Ref LoopTable Loops -> Known -> Name -> SortedMap LocalId Step -> FC -> Name -> List RCLocal -> (hasList : Bool) -> Core (Maybe RCExp)
    looped t known caller bound fc f args hasList = do
        let missed = RCLoc deadId
            Just fold = foldOf known 8 f (if hasList then args else args ++ [missed])
                | Nothing => pure Nothing
            Just s = stepOf fold.step
                | Nothing => pure Nothing
            True = (s.missing >= 3 || (s.missing == 2 && contains s.fn known.returnsClosure))
                     && (hasList || fold.list == missed)
                | False => pure Nothing
            given = s.caps ++ [fold.start]
            free = filter (isNothing . constant) given
        n <- loopFor t caller (s.fn, s.missing, map constant given)
        pure (Just (if hasList then RUnderApp fc n 1 (free ++ [fold.list]) else RUnderApp fc n 2 free))
      where
        stepOf : RCLocal -> Maybe Step
        stepOf (RCLoc i) = lookup i bound
        stepOf (RCConstPartial fn missing caps) = Just (MkStep fn missing caps)
        stepOf _ = Nothing

    go : Ref LoopTable Loops -> Known -> Name -> SortedMap LocalId Step -> RCExp -> Core RCExp
    go t known caller bound (RLet fc x rep value body) = do
        value' <- go t known caller bound value
        let bound' = case value of
                          RUnderApp _ fn missing caps => insert x (MkStep fn missing caps) bound
                          _ => bound
        RLet fc x rep value' <$> go t known caller bound' body
    go t known caller bound e@(RAppName fc Nothing f args) = fromMaybe e <$> looped t known caller bound fc f args True
    go t known caller bound e@(RUnderApp fc f 1 args) = fromMaybe e <$> looped t known caller bound fc f args False
    go t known caller bound e = traverseChildren @{Applicative.CORE} (go t known caller bound) e

    rewriteDef : Ref LoopTable Loops -> Known -> Name -> RCDef -> Core RCDef
    rewriteDef t known n (MkRCFun args ret worker body) = MkRCFun args ret worker <$> go t known n empty body
    rewriteDef t known n (MkRCError body) = MkRCError <$> go t known n empty body
    rewriteDef _ _ _ d = pure d

||| The loops, once inlined into: `let y = loop .. in y`, what the inlining leaves of
||| the step's own last call, becomes the tail call `Loop` turns into a jump.
export
tailCallsOfLoops : (made : SortedSet Name) -> List (Name, RCDef) -> List (Name, RCDef)
tailCallsOfLoops made = map (\(n, d) => (n, if contains n made then tails d else d))
  where
    go : RCExp -> RCExp
    go (RLet fc x rep value body) =
        case go body of
             b@(RV _ (RCLoc y)) => if y == x then go value else RLet fc x rep value b
             b => RLet fc x rep value b
    go e = maybe e runIdentity (traverseTailChildren (Id . go) e)

    tails : RCDef -> RCDef
    tails (MkRCFun args ret worker body) = MkRCFun args ret worker (go body)
    tails d = d
