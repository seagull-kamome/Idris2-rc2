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

import Data.DPair
import Data.SortedMap
import Data.SortedSet
import Data.Vect

%default covering

-------------------------------------------------------------------------------
-- Finding recursive sites

||| A recursive call under a tail constructor.
record Site where
  constructor MkSite
  callee : Name
  args : List RCLocal
  ||| The hole's field index, in the cell that has it.
  field : Nat
  ||| The argument of the tail constructor that is the hole or leads to it.
  outer : LocalId
  ||| The cell with the hole, when it is one the tail constructor holds
  ||| (`x :: y :: f xs`) and not the tail one itself.
  holder : Maybe LocalId

||| A site's result local, mapped to the site.
Sites : Type
Sites = SortedMap LocalId Site

||| The calls one tail could make its hole, the last-evaluated first.
Candidates : Type
Candidates = List (LocalId, Site)

finalOf : RCExp -> RCExp
finalOf (RLet _ _ _ _ body) = finalOf body
finalOf e = e

||| `let w = (let y = a in con C ..) in c` as `let y = a in let w = con C .. in c`,
||| everywhere: a cell that holds another one's hole is then a `let` of its own.
flattenCons : RCExp -> RCExp
flattenCons (RLet fc v rep value body) =
    let value' = flattenCons value
        body' = flattenCons body
    in case finalOf value' of
            RCon _ _ _ _ _ _ => lift value' body'
            _ => RLet fc v rep value' body'
  where
    lift : RCExp -> RCExp -> RCExp
    lift (RLet fc' y rep' a b) c = RLet fc' y rep' a (lift b c)
    lift e c = RLet fc v rep e c
flattenCons e = mapChildren flattenCons e

||| What `e` calls, after `acc`, if evaluating it earlier is otherwise
||| unobservable: no closure application, no primitive with an effect.
||| `Nothing` if it is not.
movable : (acc : List Name) -> RCExp -> Maybe (List Name)
movable acc (RAppName _ Nothing g _) = Just (g :: acc)
movable acc (RV _ _) = Just acc
movable acc (RCon _ _ _ _ _ _) = Just acc
movable acc (ROp _ Nothing _ _ _) = Just acc
movable acc (RPrimVal _ _) = Just acc
movable acc (RErased _) = Just acc
movable acc (RUnderApp _ _ _ _) = Just acc
movable acc (RDelay _ _ _ _) = Just acc
movable acc e@(RLet _ _ _ _ _) = foldlM movable acc (children e)
movable acc e@(RCmpCase _ _ _ _ _ _) = foldlM movable acc (children e)
movable acc e@(RConCase _ _ _ _) = foldlM movable acc (children e)
movable acc e@(RConstCase _ _ _ _) = foldlM movable acc (children e)
movable _ _ = Nothing

||| Whether the functions `ns` have no effect whatever they are applied to:
||| `movable` holds of every body they can reach. The world cannot stand in
||| for this: a program can thread a token of its own, and an effect of
||| something a function was given (a closure, a lazy value) does not show in it.
effectFree : SortedMap Name RCDef -> List Name -> Bool
effectFree defOf = go empty
  where
    go : SortedSet Name -> List Name -> Bool
    go _ [] = True
    go seen (n :: ns) =
        if contains n seen then go seen ns
        else case lookup n defOf of
                  Just (MkRCFun _ _ _ body) => maybe False (go (insert n seen)) (movable ns body)
                  _ => False

||| Every hole candidate in `f`'s tails, whatever it calls: a strict call to
||| a function of `arity` bound to a field of a tail heap constructor, or of a
||| heap constructor that one holds, at any depth. The call and each cell on
||| the way are used only there, and nothing after the call has an effect
||| (`calm`). `env` maps a let-bound local to its let's position and the final
||| expression of its value; `barrier` is the position of the latest let that
||| must not move before a call bound earlier (`Nothing`: none yet), and
||| `later` the lets that may if what they call is `calm`. The other calls of
||| a site with several stay ordinary calls.
findSites : SortedMap Name Nat -> SortedSet Name -> (calm : List Name -> Bool) -> RCExp -> List Candidates
findSites arity newtypes calm body = go empty 0 Nothing [] body
  where
    Env : Type
    Env = SortedMap LocalId (Int, RCExp)

    -- The candidates at or under the fields `args` of the cell `holder`;
    -- `outer` is the tail constructor's own argument, `Nothing` at its level.
    under : Env -> (movesPast : Int -> Bool) -> (outer : Maybe LocalId) -> (holder : Maybe LocalId) -> List RCLocal -> List (Int, LocalId, Site)
    under env movesPast outer holder args = concatMap at (zip [0 .. length args] args)
      where
        at : (Nat, RCLocal) -> List (Int, LocalId, Site)
        at (k, RCLoc v) = case lookup v env of
            Just (pos, RAppName _ Nothing g as') =>
                if lookup g arity == Just (length as') && countUsesR (RCLoc v) body == 1 && movesPast pos
                   then [(pos, v, MkSite g as' k (fromMaybe v outer) holder)]
                   else []
            Just (_, RCon _ n ci _ inner Nothing) =>
                if heapCon ci && not (contains n newtypes) && countUsesR (RCLoc v) body == 1
                   then under env movesPast (Just (fromMaybe v outer)) (Just v) inner
                   else []
            _ => []
        at _ = []

    go : Env -> Int -> Maybe Int -> (later : List (Int, List Name)) -> RCExp -> List Candidates
    go env pos barrier later (RLet _ var _ value rest) =
        let (barrier', later') = the (Maybe Int, List (Int, List Name)) $ case movable [] value of
                                      Nothing => (Just pos, [])
                                      Just [] => (barrier, later)
                                      Just ns => (barrier, (pos, ns) :: later)
        in go (insert var (pos, finalOf value) env) (pos + 1) barrier' later' rest
    go env _ barrier later (RCon _ n ci _ args Nothing) =
        if not (heapCon ci) || contains n newtypes then []
        else let movesPast = \pos => maybe True (pos >=) barrier && all (\(p, ns) => p <= pos || calm ns) later
             in case sortBy (\a, b => compare (fst b) (fst a)) (under env movesPast Nothing Nothing args) of
                     [] => []
                     cs => [map snd cs]
    go env pos barrier later e@(RCmpCase _ _ _ _ _ _) = concatMap (go env pos barrier later) (children e)
    go env pos barrier later e@(RConCase _ _ _ _) = concatMap (go env pos barrier later) (children e)
    go env pos barrier later e@(RConstCase _ _ _ _) = concatMap (go env pos barrier later) (children e)
    go _ _ _ _ _ = []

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
||| `last` the address of its open hole, both null until the first site has
||| built a cell. `last` is a native `Int` that owns nothing: `res` keeps the
||| whole chain alive.
record Acc where
  constructor MkAcc
  res : LocalId
  last : LocalId

||| The `last` of a chain with no cell yet.
noHole : RCLocal
noHole = RCConst (I 0)

||| `noChain` when no cell is built yet, else `withChain`.
ifNoChain : FC -> LocalId -> (noChain, withChain : RCExp) -> RCExp
ifNoChain fc last noChain withChain =
  RCmpCase fc (Element (EQ IntType) IsEQ) [RCLoc last, noHole] [] noChain withChain

||| `value` without its final expression (the call), its leading lets
||| kept in front of `rest`.
withoutFinal : RCExp -> RCExp -> RCExp
withoutFinal (RLet fc var rep value body) rest = RLet fc var rep value (withoutFinal body rest)
withoutFinal _ rest = rest

||| `acc` maps every group member to its accumulating twin; `sites` are
||| this member's sites into the group.
rewriteBody : {auto v : Ref VarId Int} -> SortedMap Name Name -> Sites -> Acc -> RCExp -> Core RCExp
rewriteBody acc sites (MkAcc res last) body = do
    held <- traverse (\(h, k) => map (\x => (h, k, x)) freshVarId)
                     (mapMaybe (\s => map (, s.field) s.holder) (values sites))
    go (fromList held) body
  where
    ||| A cell held by a tail constructor, mapped to its hole's field index
    ||| and the local for the hole's address.
    Held : Type
    Held = SortedMap LocalId (Nat, LocalId)

    fill : FC -> RCLocal -> RCExp -> Core RCExp
    fill fc value rest = do
        u <- freshVarId
        pure $ RLet fc u RBoxed (RFill fc (RCLoc last) value []) rest

    siteOf : List RCLocal -> Maybe Site
    siteOf args = case filter (\s => elem (RCLoc s.outer) args) (values sites) of
                       [site] => Just site
                       _ => Nothing

    ||| A site's result among a cell's fields becomes the hole.
    holed : List RCLocal -> List RCLocal
    holed = map (\a => case a of
                            RCLoc x => if isJust (lookup x sites) then RCNull else a
                            _ => a)

    ||| Taken before anything consumes `cell`.
    withHole : FC -> (hole, cell : LocalId) -> Nat -> RCExp -> RCExp
    withHole fc hole cell k = RLet fc hole (RNative (TPrim IntType)) (RHole fc (RCLoc cell) k)

    -- With no chain yet the tail is the result as it stands, so a call that
    -- never reaches a site returns as the original would.
    finish : RCExp -> Core RCExp
    finish e = do
        r <- freshVarId
        ifNoChain emptyFC last e . RLet emptyFC r RBoxed e <$> fill emptyFC (RCLoc r) (RV emptyFC (RCLoc res))

    other : RCExp -> Core RCExp
    other e = case e of
        RAppName fc Nothing g as' => case lookup g acc of
            Just g' => pure (RAppName fc Nothing g' (as' ++ [RCLoc res, RCLoc last]))
            Nothing => finish e
        RCrash _ _ => pure e
        RV fc x => ifNoChain fc last e <$> fill fc x (RV fc (RCLoc res))
        _ => finish e

    go : Held -> RCExp -> Core RCExp
    go held (RLet fc var rep value rest) =
        if isJust (lookup var sites)
           then withoutFinal value <$> go held rest
           else case (lookup var held, value) of
                     (Just (k, hole), RCon cfc n ci tag args reuse) =>
                         RLet fc var rep (RCon cfc n ci tag (holed args) reuse) . withHole fc hole var k <$> go held rest
                     _ => RLet fc var rep value <$> go held rest
    go held (RCmpCase fc op args pd t e) = RCmpCase fc op args pd <$> go held t <*> go held e
    go held (RConCase {ne} fc sc alts mDef) =
        (\(alts' ** d' ** ne') => RConCase {ne = ne'} fc sc alts' d')
          <$> traverseCase @{Applicative.CORE} (\(MkRConAlt n ci tag as b) => MkRConAlt n ci tag as <$> go held b) (go held) alts mDef ne
    go held (RConstCase {ne} fc sc alts mDef) =
        (\(alts' ** d' ** ne') => RConstCase {ne = ne'} fc sc alts' d')
          <$> traverseCase @{Applicative.CORE} (\(MkRConstAlt c b) => MkRConstAlt c <$> go held b) (go held) alts mDef ne
    go held e@(RCon fc n ci tag args Nothing) = case siteOf args of
        Nothing => other e
        Just site => do
            let g' = fromMaybe site.callee (lookup site.callee acc)
            c <- freshVarId
            own <- freshVarId
            -- The hole of a cell that `c` holds has its address already.
            let (hole, takeHole) = case site.holder >>= \h => lookup h held of
                                        Just (_, h) => (h, id)
                                        Nothing => (own, withHole fc own c site.field)
            -- The first cell becomes the chain's `res`; later ones fill the
            -- open hole. Only the new `res` is chosen by the test, so the
            -- call that continues stays one, not one per branch.
            res' <- freshVarId
            withChain <- fill fc (RCLoc c) (RV fc (RCLoc res))
            pure $ RLet fc c RBoxed (RCon fc n ci tag (holed args) Nothing)
                 $ takeHole
                 $ RLet fc res' RBoxed (ifNoChain fc last (RV fc (RCLoc c)) withChain)
                 $ RAppName fc Nothing g' (site.args ++ [RCLoc res', RCLoc hole])
    go _ e = other e

-------------------------------------------------------------------------------
-- Whole program

||| Functions linked by tail calls and holes into a strongly connected
||| group with at least one site each get an accumulating twin
||| `MN "rc2_trmc_<f>"`; the twins tail-call each other, which Loop (one
||| member) or MutualLoop (several) turns into a loop. Everything else
||| is left as is. Also returns the twins' `last` parameters, each a native
||| `Int` by construction (`NativeUse.showNatives`). See `rc2/doc/trmc.md`,
||| "Phase 2 design".
export
applyTrmc : {auto c : Ref Ctxt Defs} -> {auto v : Ref VarId Int} -> List (Name, RCDef) -> Core (List (Name, RCDef), List LocalId)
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
    let defOf : SortedMap Name RCDef := fromList defs
    allSites <- logTime 3 "rc2: TRMC (sites)" $ pure $ the (SortedMap Name (List Candidates)) $ fromList (mapMaybe (\(n, d) => case d of
                                                                           MkRCFun _ _ _ body => if isJust (lookup n arity)
                                                                                                    then Just (n, findSites arity newtypes (effectFree defOf) (flattenCons body))
                                                                                                    else Nothing
                                                                           _ => Nothing) defs)
    -- Only edges to other functions: a one-member group needs no SCC
    -- (doc/trmc.md, "Phase 2 results").
    graph <- logTime 3 "rc2: TRMC (graph)" $ pure $ the Graph $ fromList (mapMaybe (\(n, d) => case d of
                                                       MkRCFun _ _ _ body => do
                                                           ss <- lookup n allSites
                                                           let out = filter (/= n) (map (\c => (snd c).callee) (concat ss) ++ trmcTailCallees arity body)
                                                           if null out then Nothing else Just (n, fromList out)
                                                       _ => Nothing) defs)
    multi <- logTime 3 "rc2: TRMC (SCC)" $ pure $ filter (\g => length g >= 2) (tarjanSCCs graph)
    let inMulti : SortedSet Name := fromList (foldr (++) [] multi)
    groups <- logTime 3 "rc2: TRMC (groups)" $ pure $ mapMaybe (group allSites) (multi ++ map (\n => [n]) (filter (\n => not (contains n inMulti)) (keys allSites)))
    twins <- the (Core (List (SortedMap Name Name, SortedMap Name Sites))) $
                 traverse (\(members, sites) => do
                              acc <- fromList <$> traverse (\m => (m,) <$> fresh existing m) members
                              pure (acc, sites)) groups
    let byMember : SortedMap Name (SortedMap Name Name, Sites) :=
          fromList (concatMap (\(acc, sites) => map (\(m, ss) => (m, (acc, ss))) (SortedMap.toList sites)) twins)
    logTime 3 "rc2: TRMC (rewrite)" $ do
        rs <- traverse (one byMember) defs
        pure (foldr (++) [] (map fst rs), mapMaybe snd rs)
  where
    fresh : {auto r : Ref FreshId Int} -> SortedSet Name -> Name -> Core Name
    fresh existing n = do
        i <- freshId
        let cand = MN ("rc2_trmc_" ++ cName n) i
        if contains cand existing then fresh existing n else pure cand

    ||| A component's members and its sites into itself, if it has any.
    ||| Of a tail's candidates, the last-evaluated one that calls a member is
    ||| the site.
    group : SortedMap Name (List Candidates) -> List Name -> Maybe (List Name, SortedMap Name Sites)
    group allSites members =
        let intoGroup : List Candidates -> Sites
            intoGroup ss = SortedMap.fromList (mapMaybe (find (\c => elem (snd c).callee members)) ss)
            own : List (Name, Sites)
            own = map (\m => (m, intoGroup (fromMaybe [] (lookup m allSites)))) members
        in if all (null . snd) own then Nothing else Just (members, SortedMap.fromList own)

    one : SortedMap Name (SortedMap Name Name, Sites) -> (Name, RCDef) -> Core (List (Name, RCDef), Maybe LocalId)
    one byMember (n, d@(MkRCFun args ret w body)) = case lookup n byMember of
        Nothing => pure ([(n, d)], Nothing)
        Just (acc, sites) => do
            let n' = fromMaybe n (lookup n acc)
            res <- freshVarId
            last <- freshVarId
            accBody <- rewriteBody acc sites (MkAcc res last) (flattenCons body)
            -- The entry only starts the twin with no chain, so the body
            -- exists once; LateInline splices the call.
            let entry = RAppName emptyFC Nothing n' (map (RCLoc . fst) args ++ [RCNull, noHole])
            pure ([ (n, MkRCFun args ret w entry)
                  , (n', MkRCFun (args ++ [(res, RBoxed), (last, RBoxed)]) RBoxed False accBody) ], Just last)
    one _ nd = pure ([nd], Nothing)
