||| Tail recursion modulo constructor through a wrapper: a function that takes
||| its own result out of a `Right`, `Just` or pair, puts it in a cell, and
||| wraps that again (`do ys <- f xs; Right (x :: ys)`) becomes a loop. See
||| `rc2/doc/trmc.md`, "Through a wrapper". Disable with
||| `--directive notrmcwrap`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.TrmcWrap

import Compiler.RC2.Emit.Util
import Compiler.RC2.Opts.Trmc
import Compiler.RC2.RCExp
import Compiler.RC2.Util

import Core.CompileExpr
import Core.Context.Log

import Data.List
import Data.Maybe
import Data.SortedMap
import Data.SortedSet
import Data.Vect

%default covering

-------------------------------------------------------------------------------
-- Finding recursive sites

||| The constructor the results come back in.
record Wrapper where
  constructor MkWrapper
  name : Name
  info : ConInfo
  tag : Maybe Int
  size : Nat

||| A self call whose result a `case` takes apart, every way on from there
||| wrapping it again.
record Site where
  constructor MkSite
  args : List RCLocal
  wrapper : Wrapper
  ||| The wrapper's fields that some way on puts in a cell.
  chained : List Bool

||| Whether `alt` gives `r` back as it was.
passesThrough : (r : LocalId) -> (alt : RConAlt) -> Bool
passesThrough r (MkRConAlt n ci _ fields body) = case body of
    RV _ (RCLoc x) => x == r
    RCon _ m _ _ as Nothing => m == n && as == map RCLoc fields
    RV _ RCNull => isNullCon ci
    RV _ (RCEmptyCon m _ _) => m == n
    _ => False

||| Whether the field `v` of the result ends up in `arg`, itself (`Just False`)
||| or in a cell (`Just True`), and nowhere else. The cells on the way are used
||| once (`uses`) and bound in `env`.
placeOf : SortedSet Name -> (uses : LocalId -> Nat) -> (env : SortedMap LocalId RCExp) -> (v : LocalId) -> (arg : RCLocal) -> Maybe Bool
placeOf newtypes uses env v (RCLoc a) =
    if uses v /= 1 then Nothing
    else if a == v then Just False
    else toMaybe (holds a) True
  where
    holds : LocalId -> Bool
    holds c = uses c == 1 && case lookup c env of
        Just (RCon _ n ci _ as Nothing) =>
            heapCon ci && not (contains n newtypes)
              && any (\a' => case a' of { RCLoc x => x == v || holds x; _ => False }) as
        _ => False
placeOf _ _ _ _ _ = Nothing

||| What runs once the result `r` is there, when all of it can run before the
||| call: the wrapper, its chained fields, whether another constructor than the
||| wrapper can come back, and the values computed.
continuation : SortedSet Name -> (r : LocalId) -> RCExp -> Maybe (Wrapper, List Bool, Bool, List RCExp)
continuation newtypes r = opening (const 0) empty
  where
    ||| The references in the node itself, not in what it contains.
    nodeUses : RCExp -> LocalId -> Nat
    nodeUses e l = minus (countUsesR (RCLoc l) e) (sum (map (countUsesR (RCLoc l)) (children e)))

    ||| After the `case`: `vs` are the wrapper's fields.
    opened : Wrapper -> (vs : List LocalId) -> (LocalId -> Nat) -> SortedMap LocalId RCExp -> RCExp -> Maybe (List Bool, List RCExp)
    opened w vs uses env e = case e of
        RLet _ x _ value rest =>
            mapSnd (value ::) <$> opened w vs (\l => uses l + countUsesR (RCLoc l) value) (insert x (finalOf value) env) rest
        RCon _ n _ _ as Nothing => do
            guard (n == w.name && length as == length vs)
            places <- traverse (\(v, a) => placeOf newtypes (\l => uses l + countUsesR (RCLoc l) e) env v a) (zip vs as)
            pure (places, [])
        RCmpCase _ _ _ _ _ _ => branches
        RConCase _ _ _ _ => branches
        RConstCase _ _ _ _ => branches
        _ => Nothing
      where
        branches : Maybe (List Bool, List RCExp)
        branches = do
            rs <- traverse (opened w vs (\l => uses l + nodeUses e l) env) (children e)
            pure (foldl (zipWith (\x, y => x || y)) (map (const False) vs) (map fst rs), concatMap snd rs)

    opening : (LocalId -> Nat) -> SortedMap LocalId RCExp -> RCExp -> Maybe (Wrapper, List Bool, Bool, List RCExp)
    opening uses env (RLet _ x _ value rest) = do
        guard (countUsesR (RCLoc r) value == 0)
        (w, chained, fails, values) <- opening uses (insert x (finalOf value) env) rest
        pure (w, chained, fails, value :: values)
    opening uses env (RConCase _ (RCLoc sc) alts mDef) = do
        guard (sc == r && maybe True (\d => case d of { RV _ (RCLoc x) => x == r; _ => False }) mDef)
        let [MkRConAlt n ci t vs body] = filter (not . passesThrough r) alts
            | _ => Nothing
        guard (heapCon ci && not (contains n newtypes) && countUsesR (RCLoc r) body == 0)
        let w = MkWrapper n ci t (length vs)
        (chained, values) <- opened w vs uses env body
        pure (w, chained, isJust mDef || length alts > 1, values)
    opening _ _ _ = Nothing

||| Whether evaluating `e` always ends with a value: no call that recurses, and
||| no operator that can stop the program. Asked of what a failure further down
||| the recursion would have skipped (`rc2/doc/trmc.md`, "Through a wrapper").
alwaysReturns : SortedMap Name RCDef -> (callers : List Name) -> RCExp -> Bool
alwaysReturns defOf callers e = here && all (alwaysReturns defOf callers) (children e)
  where
    returns : PrimFn arity -> Bool
    returns (Div _) = False
    returns (Mod _) = False
    returns (ShiftL _) = False
    returns StrHead = False
    returns StrTail = False
    returns StrIndex = False
    returns StrSubstr = False
    returns Crash = False
    returns _ = True

    here : Bool
    here = case e of
        ROp _ _ f _ _ => returns f
        RAppName _ Nothing g _ => not (elem g callers) && case lookup g defOf of
            Just (MkRCFun _ _ _ body) => alwaysReturns defOf (g :: callers) body
            _ => False
        RCrash _ _ => False
        _ => True

||| The self calls in `body`'s tails that a loop can replace. Of two on one
||| path the last, as in `Trmc`.
findSites : SortedMap Name RCDef -> SortedSet Name -> (self : Name) -> (arity : Nat) -> RCExp -> List (LocalId, Site)
findSites defOf newtypes self arity = go
  where
    site : LocalId -> RCExp -> RCExp -> Maybe (LocalId, Site)
    site x value rest = do
        let RAppName _ Nothing g as = finalOf value
            | _ => Nothing
        guard (g == self && length as == arity)
        (w, chained, fails, values) <- continuation newtypes x rest
        calls <- foldlM movable [] values
        guard (effectFree defOf calls && (not fails || all (alwaysReturns defOf [self]) values))
        pure (x, MkSite as w chained)

    go : RCExp -> List (LocalId, Site)
    go (RLet _ x _ value rest) = case go rest of
        [] => toList (site x value rest)
        sites => sites
    go e@(RCmpCase _ _ _ _ _ _) = concatMap go (children e)
    go e@(RConCase _ _ _ _) = concatMap go (children e)
    go e@(RConstCase _ _ _ _) = concatMap go (children e)
    go _ = []

||| How many tails of `e` the rewrite gives code to close the chains.
closings : (self : Name) -> Wrapper -> (sites : List LocalId) -> RCExp -> Nat
closings self w sites e = case e of
    RLet _ x _ _ rest => if elem x sites then 0 else closings self w sites rest
    RCmpCase _ _ _ _ _ _ => below
    RConCase _ _ _ _ => below
    RConstCase _ _ _ _ => below
    RCon _ n _ _ _ _ => if n == w.name then 1 else 0
    RV _ (RCConstCon n _ _ _) => if n == w.name then 1 else 0
    RV _ RCNull => 0
    RV _ (RCEmptyCon _ _ _) => 0
    RCrash _ _ => 0
    RAppName _ Nothing g _ => if g == self then 0 else 1
    _ => 1
  where
    below : Nat
    below = sum (map (closings self w sites) (children e))

||| The most `closings` a function is rewritten with. One over a list has a
||| few; a walk over a term has dozens, and is as deep as the term
||| (`rc2/doc/trmc.md`, "Through a wrapper").
maxClosings : Nat
maxClosings = 8

-------------------------------------------------------------------------------
-- Rewriting

||| A chain of cells under construction, as in `Trmc`: its first cell and the
||| address of its open hole.
record Chain where
  constructor MkChain
  res : LocalId
  last : LocalId

||| The chain of each field of the wrapper, `Nothing` for one no site chains.
Chains : Type
Chains = List (Maybe Chain)

chainArgs : Chains -> List RCLocal
chainArgs = concatMap (\ch => [RCLoc ch.res, RCLoc ch.last]) . catMaybes

||| The first cell of `ch` once `value` is in its hole; `value` if it has none.
linked : {auto v : Ref VarId Int} -> FC -> Chain -> (value : RCLocal) -> Core RCExp
linked fc ch value = do
    u <- freshVarId
    pure $ ifNoChain fc ch.last (RV fc value) (RLet fc u RBoxed (RFill fc (RCLoc ch.last) value []) (RV fc (RCLoc ch.res)))

||| The body of the accumulating twin `twin` of `self`.
rewriteBody : {auto v : Ref VarId Int} -> (self, twin : Name) -> SortedMap LocalId Site -> Wrapper -> Chains -> RCExp -> Core RCExp
rewriteBody self twin sites w chains = go
  where
    ||| The function's result with these fields: each closes its chain.
    wrapped : FC -> List RCLocal -> Core RCExp
    wrapped fc fields = close [] (zip chains fields)
      where
        close : List RCLocal -> List (Maybe Chain, RCLocal) -> Core RCExp
        close done [] = pure (RCon fc w.name w.info w.tag (reverse done) Nothing)
        close done ((Nothing, x) :: rest) = close (x :: done) rest
        close done ((Just ch, x) :: rest) = do
            y <- freshVarId
            RLet fc y RBoxed <$> linked fc ch x <*> close (RCLoc y :: done) rest

    ||| A tail with no site. Another constructor than the wrapper is the result
    ||| as it stands: the chains are dropped.
    other : RCExp -> Core RCExp
    other e = case e of
        RCon fc n _ _ as Nothing => if n == w.name then wrapped fc as else pure e
        RV fc (RCConstCon n _ _ as) => if n == w.name then wrapped fc as else pure e
        RV _ RCNull => pure e
        RV _ (RCEmptyCon _ _ _) => pure e
        RCrash _ _ => pure e
        RAppName fc Nothing g as =>
            if g == self then pure (RAppName fc Nothing twin (as ++ chainArgs chains)) else unknown
        _ => unknown
      where
        unknown : Core RCExp
        unknown = do
            r <- freshVarId
            vs <- traverse (const freshVarId) (replicate w.size ())
            body <- wrapped emptyFC (map RCLoc vs)
            let taken = RLet emptyFC r RBoxed e $
                          RConCase emptyFC (RCLoc r) [MkRConAlt w.name w.info w.tag vs body] (Just (RV emptyFC (RCLoc r)))
            -- With one chain, still empty, `e` stays a tail call.
            pure $ case catMaybes chains of
                        [ch] => ifNoChain emptyFC ch.last e taken
                        _ => taken

    ||| What follows the site's call, put before it. `vs` are the wrapper's
    ||| fields and `holes` the address of the hole each one left in a cell.
    ahead : Site -> (r : LocalId) -> (vs : List LocalId) -> (holes : SortedMap LocalId LocalId) -> RCExp -> Core RCExp
    ahead s r vs holes (RLet fc x rep value@(RCon cfc n ci t as Nothing) rest) = do
        let isResult = \a => case a of { RCLoc y => elem y vs; _ => False }
        taken <- traverse (\(k, y) => (\h => (k, y, h)) <$> freshVarId)
                          (mapMaybe (\(k, a) => case a of
                                                     RCLoc y => toMaybe (elem y vs) (k, y)
                                                     _ => Nothing) (zip [0 .. length as] as))
        rest' <- ahead s r vs (foldl (\m, (_, y, h) => insert y h m) holes taken) rest
        -- Each address is taken before anything consumes the cell.
        pure $ RLet fc x rep (RCon cfc n ci t (map (\a => if isResult a then RCNull else a) as) Nothing)
             $ foldr (\(k, _, h) => RLet fc h (RNative (TPrim IntType)) (RHole fc (RCLoc x) k)) rest' taken
    ahead s r vs holes (RLet fc x rep value rest) = RLet fc x rep value <$> ahead s r vs holes rest
    ahead s r vs holes (RCmpCase fc op as pd t e) = RCmpCase fc op as pd <$> ahead s r vs holes t <*> ahead s r vs holes e
    ahead s r vs holes (RConCase {ne} fc sc alts mDef) =
        case (sc == RCLoc r, filter (not . passesThrough r) alts) of
             (True, [MkRConAlt _ _ _ fields body]) => ahead s r fields holes body
             _ => (\(alts' ** d' ** ne') => RConCase {ne = ne'} fc sc alts' d')
                    <$> traverseCase @{Applicative.CORE} (\(MkRConAlt n ci tag as b) => MkRConAlt n ci tag as <$> ahead s r vs holes b) (ahead s r vs holes) alts mDef ne
    ahead s r vs holes (RConstCase {ne} fc sc alts mDef) =
        (\(alts' ** d' ** ne') => RConstCase {ne = ne'} fc sc alts' d')
          <$> traverseCase @{Applicative.CORE} (\(MkRConstAlt c b) => MkRConstAlt c <$> ahead s r vs holes b) (ahead s r vs holes) alts mDef ne
    ahead s r vs holes (RCon fc _ _ _ as _) = call [] (zip chains (zip vs as))
      where
        call : List RCLocal -> List (Maybe Chain, LocalId, RCLocal) -> Core RCExp
        call done [] = pure (RAppName fc Nothing twin (s.args ++ reverse done))
        call done ((Nothing, _) :: rest) = call done rest
        call done ((Just ch, v, a) :: rest) = case lookup v holes of
            Nothing => call (RCLoc ch.last :: RCLoc ch.res :: done) rest
            Just h => do
                res' <- freshVarId
                RLet fc res' RBoxed <$> linked fc ch a <*> call (RCLoc h :: RCLoc res' :: done) rest
    ahead _ _ _ _ e = pure e

    go : RCExp -> Core RCExp
    go (RLet fc x rep value rest) = case lookup x sites of
        Just s => withoutFinal value <$> ahead s x [] empty rest
        Nothing => RLet fc x rep value <$> go rest
    go (RCmpCase fc op as pd t e) = RCmpCase fc op as pd <$> go t <*> go e
    go (RConCase {ne} fc sc alts mDef) =
        (\(alts' ** d' ** ne') => RConCase {ne = ne'} fc sc alts' d')
          <$> traverseCase @{Applicative.CORE} (\(MkRConAlt n ci tag as b) => MkRConAlt n ci tag as <$> go b) go alts mDef ne
    go (RConstCase {ne} fc sc alts mDef) =
        (\(alts' ** d' ** ne') => RConstCase {ne = ne'} fc sc alts' d')
          <$> traverseCase @{Applicative.CORE} (\(MkRConstAlt c b) => MkRConstAlt c <$> go b) go alts mDef ne
    go e = other e

-------------------------------------------------------------------------------
-- Whole program

||| Gives every function with a site an accumulating twin, like `applyTrmc`,
||| and returns the twins' `last` parameters too.
export
applyTrmcWrap : {auto v : Ref VarId Int} -> List (Name, RCDef) -> Core (List (Name, RCDef), List LocalId)
applyTrmcWrap defs = do
    -- Bound here, not in `where`: see `applyTrmc`.
    let newtypes : SortedSet Name := fromList (mapMaybe (\(n, d) => case d of
                                                                MkRCCon _ _ (Just _) => Just n
                                                                _ => Nothing) defs)
    let existing : SortedSet Name := fromList (map fst defs)
    let defOf : SortedMap Name RCDef := fromList defs
    _ <- newRef FreshId 0
    rs <- traverse (one newtypes existing defOf) defs
    pure (concatMap fst rs, concatMap snd rs)
  where
    fresh : {auto r : Ref FreshId Int} -> SortedSet Name -> Name -> Core Name
    fresh existing n = do
        i <- freshId
        let cand = MN ("rc2_trmcw_" ++ cName n) i
        if contains cand existing then fresh existing n else pure cand

    ||| The sites of `n`, with what they agree on.
    plan : SortedSet Name -> SortedMap Name RCDef -> Name -> Nat -> RCExp -> Maybe (SortedMap LocalId Site, Wrapper, List Bool)
    plan newtypes defOf n arity body = do
        let sites@((_, s) :: _) = findSites defOf newtypes n arity body
            | [] => Nothing
        guard (all (\(_, s') => s'.wrapper.name == s.wrapper.name) sites)
        let chained = foldl (zipWith (\x, y => x || y)) (map (const False) s.chained) (map ((.chained) . snd) sites)
        guard (any id chained && closings n s.wrapper (map fst sites) body <= maxClosings)
        pure (fromList sites, s.wrapper, chained)

    chain : Bool -> Core (Maybe Chain)
    chain False = pure Nothing
    chain True = do
        res <- freshVarId
        last <- freshVarId
        pure (Just (MkChain res last))

    one : {auto r : Ref FreshId Int} -> SortedSet Name -> SortedSet Name -> SortedMap Name RCDef -> (Name, RCDef) -> Core (List (Name, RCDef), List LocalId)
    one newtypes existing defOf nd@(n, MkRCFun args@(_ :: _) RBoxed False body0) = do
        let body = flattenCons body0
        let Just (sites, w, chained) = plan newtypes defOf n (length args) body
            | Nothing => pure ([nd], [])
        twin <- fresh existing n
        chains <- traverse chain chained
        body' <- rewriteBody n twin sites w chains body
        let open' = catMaybes chains
        let entry = RAppName emptyFC Nothing twin (map (RCLoc . fst) args ++ concatMap (const [RCNull, noHole]) open')
        pure ([ (n, MkRCFun args RBoxed False entry)
              , (twin, MkRCFun (args ++ concatMap (\ch => [(ch.res, RBoxed), (ch.last, RBoxed)]) open') RBoxed False body') ]
             , map (.last) open')
    one _ _ _ nd = pure ([nd], [])
