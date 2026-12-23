||| Tail recursion modulo constructor: a function whose recursive call
||| sits under a constructor (`x :: f xs`) gets an accumulating twin that
||| builds the cell first, fills the previous cell's hole with it, and
||| tail-calls itself, so Loop conversion turns the recursion into a
||| loop. Design, eligibility and pipeline position: `rc2/doc/trmc.md`.
||| Disable with `--directive notrmc`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.Trmc

import Compiler.RC2.Emit.Util
import Compiler.RC2.Opts.MutualLoop
import Compiler.RC2.RCExp
import Compiler.RC2.Util

import Core.CompileExpr
import Core.Context.Log

import Data.SortedMap
import Data.SortedSet

%default covering

-------------------------------------------------------------------------------
-- Finding recursive sites

||| A site's result local, mapped to the callee, the call's arguments and
||| the hole's field index.
Sites : Type
Sites = SortedMap LocalId (Name, List RCLocal, Nat)

finalOf : RCExp -> RCExp
finalOf (RLet _ _ _ _ body) = finalOf body
finalOf e = e

||| Whether evaluating `e` before instead of after a recursive call is
||| unobservable: no call, no closure application, no primitive with an
||| effect.
reorderable : RCExp -> Bool
reorderable (RLet _ _ _ value body) = reorderable value && reorderable body
reorderable (RV _ _) = True
reorderable (RCon _ _ _ _ _ _) = True
reorderable (ROp _ Nothing _ _ _) = True
reorderable (RPrimVal _ _) = True
reorderable (RErased _) = True
reorderable (RUnderApp _ _ _ _) = True
reorderable (RDelay _ _ _ _) = True
reorderable _ = False

||| Every hole candidate in `f`'s tails, whatever it calls: the
||| last-evaluated strict call to a function of `arity` bound to a field
||| of a tail heap constructor, used only there, with nothing
||| unreorderable after it. `env` maps a let-bound local to its let's
||| position and the final expression of its value; `barrier` is the
||| position of the latest let that must not move before a call bound
||| earlier (`Nothing`: none yet). The other calls of a site with several stay ordinary calls.
findSites : SortedMap Name Nat -> SortedSet Name -> RCExp -> Sites
findSites arity newtypes body = go empty 0 Nothing body
  where
    candidate : SortedMap LocalId (Int, RCExp) -> Maybe Int -> RCLocal -> Maybe (LocalId, Int, Name, List RCLocal)
    candidate env barrier (RCLoc v) = case lookup v env of
        Just (pos, RAppName _ Nothing g as') =>
            if lookup g arity == Just (length as') && maybe True (pos >=) barrier && countUsesR (RCLoc v) body == 1
               then Just (v, pos, g, as')
               else Nothing
        _ => Nothing
    candidate _ _ _ = Nothing

    latest : List (LocalId, Int, Name, List RCLocal, Nat) -> Maybe (LocalId, Name, List RCLocal, Nat)
    latest [] = Nothing
    latest (c :: cs) =
        let (v, _, g, as', k) = foldl (\a@(_, pa, _, _, _), b@(_, pb, _, _, _) => if pb > pa then b else a) c cs
        in Just (v, g, as', k)

    go : SortedMap LocalId (Int, RCExp) -> Int -> Maybe Int -> RCExp -> Sites
    go env pos barrier (RLet _ var _ value rest) =
        let barrier' = if reorderable value then barrier else Just pos
        in go (insert var (pos, finalOf value) env) (pos + 1) barrier' rest
    go env _ barrier (RCon _ n ci _ args Nothing) =
        if not (heapCon ci) || contains n newtypes then empty
        else case latest (mapMaybe (\(k, a) => map (\(v, p, g, as') => (v, p, g, as', k)) (candidate env barrier a)) (zip [0 .. length args] args)) of
                  Just (v, g, as', k) => singleton v (g, as', k)
                  Nothing => empty
    go env pos barrier (RCmpCase _ _ _ _ t e) = mergeLeft (go env pos barrier t) (go env pos barrier e)
    go env pos barrier (RConCase _ _ alts mDef) =
        foldr (\(MkRConAlt _ _ _ _ b), acc => mergeLeft (go env pos barrier b) acc) (maybe empty (go env pos barrier) mDef) alts
    go env pos barrier (RConstCase _ _ alts mDef) =
        foldr (\(MkRConstAlt _ b), acc => mergeLeft (go env pos barrier b) acc) (maybe empty (go env pos barrier) mDef) alts
    go _ _ _ _ = empty

||| The functions `e` tail-calls with their full arity.
trmcTailCallees : SortedMap Name Nat -> RCExp -> List Name
trmcTailCallees arity (RLet _ _ _ _ rest) = trmcTailCallees arity rest
trmcTailCallees arity (RAppName _ Nothing g as') = if lookup g arity == Just (length as') then [g] else []
trmcTailCallees arity (RCmpCase _ _ _ _ t e) = trmcTailCallees arity t ++ trmcTailCallees arity e
trmcTailCallees arity (RConCase _ _ alts mDef) =
    foldr (\(MkRConAlt _ _ _ _ b), acc => trmcTailCallees arity b ++ acc) (maybe [] (trmcTailCallees arity) mDef) alts
trmcTailCallees arity (RConstCase _ _ alts mDef) =
    foldr (\(MkRConstAlt _ b), acc => trmcTailCallees arity b ++ acc) (maybe [] (trmcTailCallees arity) mDef) alts
trmcTailCallees _ _ = []

-------------------------------------------------------------------------------
-- Rewriting

||| The locals of an accumulating twin: `res` is the chain's first cell and
||| `last` the cell whose hole is open, both NULL until the first site has
||| built a cell. `hk` holds that hole's field index when the group's sites
||| use more than one.
record Acc where
  constructor MkAcc
  res : LocalId
  last : LocalId
  hk : Maybe LocalId

||| `noChain` when `last` is NULL (no cell built yet), else `withChain`. A
||| `case` on a constructor represented by NULL is rc2's NULL test for a
||| value of any type (`Emit.Util.conAltCondExpr`), so no new node is needed.
ifNoChain : FC -> LocalId -> (noChain, withChain : RCExp) -> RCExp
ifNoChain fc last noChain withChain =
  RConCase fc (RCLoc last) [MkRConAlt (NS (mkNamespace "_builtin") (UN (Basic "NIL"))) NIL Nothing [] noChain] (Just withChain)

||| `value` without its final expression (the call), its leading lets
||| kept in front of `rest`.
withoutFinal : RCExp -> RCExp -> RCExp
withoutFinal (RLet fc var rep value body) rest = RLet fc var rep value (withoutFinal body rest)
withoutFinal _ rest = rest

||| `acc` maps every group member to its accumulating twin; `sites` are
||| this member's sites into the group. `ks` are the group's distinct
||| hole indexes; with more than one, every twin takes the current one
||| as an extra argument.
rewriteBody : {auto v : Ref VarId Int} -> SortedMap Name Name -> List Nat -> Sites -> Acc -> RCExp -> Core RCExp
rewriteBody acc ks sites (MkAcc res last hk) = go
  where
    -- With several hole indexes the index is `hk` itself, read at run time:
    -- one fill, not one per index under a `case` on `hk`.
    fill : FC -> LocalId -> Maybe LocalId -> RCLocal -> RCExp -> Core RCExp
    fill fc last hk value rest = do
        u <- freshVarId
        let filled = case hk of
                          Just h => RFill fc (RCLoc last) (RCLoc h) value []
                          Nothing => RFill fc (RCLoc last) (RCConst (I (cast (fromMaybe 0 (head' ks))))) value []
        pure $ RLet fc u RBoxed filled rest

    holeArg : Nat -> List RCLocal
    holeArg k = if length ks > 1 then [RCConst (I (cast k))] else []

    siteOf : List RCLocal -> Maybe (Name, List RCLocal, Nat)
    siteOf args = case mapMaybe (\a => case a of
                                           RCLoc x => lookup x sites
                                           _ => Nothing) args of
                       [site] => Just site
                       _ => Nothing

    -- With no chain yet the tail is the result as it stands, so a call that
    -- never reaches a site returns as the original would.
    finish : RCExp -> Core RCExp
    finish e = do
        r <- freshVarId
        ifNoChain emptyFC last e . RLet emptyFC r RBoxed e <$> fill emptyFC last hk (RCLoc r) (RV emptyFC (RCLoc res))

    other : RCExp -> Core RCExp
    other e = case e of
        RAppName fc Nothing g as' => case lookup g acc of
            Just g' => pure (RAppName fc Nothing g' (as' ++ [RCLoc res, RCLoc last] ++ map RCLoc (toList hk)))
            Nothing => finish e
        RCrash _ _ => pure e
        RV fc x => ifNoChain fc last e <$> fill fc last hk x (RV fc (RCLoc res))
        _ => finish e

    go : RCExp -> Core RCExp
    go (RLet fc var rep value rest) =
        if isJust (lookup var sites)
           then withoutFinal value <$> go rest
           else RLet fc var rep value <$> go rest
    go (RCmpCase fc op args pd t e) = RCmpCase fc op args pd <$> go t <*> go e
    go (RConCase {ne} fc sc alts mDef) =
        (\(alts' ** d' ** ne') => RConCase {ne = ne'} fc sc alts' d')
          <$> traverseCase @{Applicative.CORE} (\(MkRConAlt n ci tag as b) => MkRConAlt n ci tag as <$> go b) go alts mDef ne
    go (RConstCase {ne} fc sc alts mDef) =
        (\(alts' ** d' ** ne') => RConstCase {ne = ne'} fc sc alts' d')
          <$> traverseCase @{Applicative.CORE} (\(MkRConstAlt c b) => MkRConstAlt c <$> go b) go alts mDef ne
    go e@(RCon fc n ci tag args Nothing) = case siteOf args of
        Nothing => other e
        Just (g, as', k) => do
            let g' = fromMaybe g (lookup g acc)
            c <- freshVarId
            let holed = map (\a => case a of
                                        RCLoc x => if isJust (lookup x sites) then RCNull else a
                                        _ => a) args
                cell = RCon fc n ci tag holed Nothing
            -- The first cell becomes the chain's `res`; later ones fill the
            -- open hole. Only the new `res` is chosen by the `case`, so the
            -- call that continues stays one, not one per branch.
            res' <- freshVarId
            withChain <- fill fc last hk (RCLoc c) (RV fc (RCLoc res))
            pure $ RLet fc c RBoxed cell
                 $ RLet fc res' RBoxed (ifNoChain fc last (RV fc (RCLoc c)) withChain)
                 $ RAppName fc Nothing g' (as' ++ [RCLoc res', RCLoc c] ++ holeArg k)
    go e = other e

-------------------------------------------------------------------------------
-- Whole program

||| Functions linked by tail calls and holes into a strongly connected
||| group with at least one site each get an accumulating twin
||| `MN "rc2_trmc_<f>"`; the twins tail-call each other, which Loop (one
||| member) or MutualLoop (several) turns into a loop. Everything else
||| is left as is. See `rc2/doc/trmc.md`, "Phase 2 design".
export
applyTrmc : {auto c : Ref Ctxt Defs} -> {auto v : Ref VarId Int} -> List (Name, RCDef) -> Core (List (Name, RCDef))
applyTrmc defs = do
    _ <- newRef FreshId 0
    -- Bound here, not in `where`: a `where` binding is re-evaluated at
    -- every use (doc/constant-constructor-specialization.md).
    let newtypes : SortedSet Name := fromList (mapMaybe (\(n, d) => case d of
                                                                MkRCCon _ _ (Just _) => Just n
                                                                _ => Nothing) defs)
    let existing : SortedSet Name := fromList (map fst defs)
    let arity : SortedMap Name Nat := fromList (mapMaybe (\(n, d) => case d of
                                                              MkRCFun args@(_ :: _) RBoxed False _ => Just (n, length args)
                                                              _ => Nothing) defs)
    allSites <- logTime 3 "rc2: TRMC (sites)" $ pure $ the (SortedMap Name Sites) $ fromList (mapMaybe (\(n, d) => case d of
                                                                           MkRCFun _ _ _ body => if isJust (lookup n arity)
                                                                                                    then Just (n, findSites arity newtypes body)
                                                                                                    else Nothing
                                                                           _ => Nothing) defs)
    -- Only edges to other functions: a one-member group needs no SCC
    -- (doc/trmc.md, "Phase 2 results").
    graph <- logTime 3 "rc2: TRMC (graph)" $ pure $ the Graph $ fromList (mapMaybe (\(n, d) => case d of
                                                       MkRCFun _ _ _ body => do
                                                           ss <- lookup n allSites
                                                           let out = filter (/= n) (map fst (values ss) ++ trmcTailCallees arity body)
                                                           if null out then Nothing else Just (n, fromList out)
                                                       _ => Nothing) defs)
    multi <- logTime 3 "rc2: TRMC (SCC)" $ pure $ filter (\g => length g >= 2) (tarjanSCCs graph)
    let inMulti : SortedSet Name := fromList (foldr (++) [] multi)
    groups <- logTime 3 "rc2: TRMC (groups)" $ pure $ mapMaybe (group allSites) (multi ++ map (\n => [n]) (filter (\n => not (contains n inMulti)) (keys allSites)))
    twins <- the (Core (List (SortedMap Name Name, List Nat, SortedMap Name Sites))) $
                 traverse (\(members, ks, sites) => do
                              acc <- fromList <$> traverse (\m => (m,) <$> fresh existing m) members
                              pure (acc, ks, sites)) groups
    let byMember : SortedMap Name (SortedMap Name Name, List Nat, Sites) :=
          fromList (concatMap (\(acc, ks, sites) => map (\(m, ss) => (m, (acc, ks, ss))) (SortedMap.toList sites)) twins)
    logTime 3 "rc2: TRMC (rewrite)" $ foldr (++) [] <$> traverse (one byMember) defs
  where
    fresh : {auto r : Ref FreshId Int} -> SortedSet Name -> Name -> Core Name
    fresh existing n = do
        i <- freshId
        let cand = MN ("rc2_trmc_" ++ cName n) i
        if contains cand existing then fresh existing n else pure cand

    ||| A component's members, its sites into itself and their distinct
    ||| hole indexes, if it has any site.
    group : SortedMap Name Sites -> List Name -> Maybe (List Name, List Nat, SortedMap Name Sites)
    group allSites members =
        let intoGroup : Sites -> Sites
            intoGroup ss = SortedMap.fromList (filter (\(_, (g, _, _)) => elem g members) (SortedMap.toList ss))
            own : List (Name, Sites)
            own = map (\m => (m, intoGroup (fromMaybe SortedMap.empty (lookup m allSites)))) members
            ks : List Nat
            ks = nub (foldr (++) [] (map (\(_, ss) => map (\(_, _, k) => k) (values ss)) own))
        in if null ks then Nothing else Just (members, ks, SortedMap.fromList own)

    one : SortedMap Name (SortedMap Name Name, List Nat, Sites) -> (Name, RCDef) -> Core (List (Name, RCDef))
    one byMember (n, d@(MkRCFun args ret w body)) = case lookup n byMember of
        Nothing => pure [(n, d)]
        Just (acc, ks, sites) => do
            let n' = fromMaybe n (lookup n acc)
            res <- freshVarId
            last <- freshVarId
            hk <- if length ks > 1 then Just <$> freshVarId else pure Nothing
            accBody <- rewriteBody acc ks sites (MkAcc res last hk) body
            -- The entry only starts the twin with no chain (`res`, `last`
            -- NULL), so the body exists once; LateInline splices the call.
            let entry = RAppName emptyFC Nothing n' (map (RCLoc . fst) args ++ [RCNull, RCNull]
                                                       ++ map (const (RCConst (I 0))) (toList hk))
            pure [ (n, MkRCFun args ret w entry)
                 , (n', MkRCFun (args ++ [(res, RBoxed), (last, RBoxed)] ++ map (, RBoxed) (toList hk)) RBoxed False accBody) ]
    one _ nd = pure [nd]
