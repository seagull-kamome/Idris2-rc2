||| World arity raising on the named case trees, before lambda lifting: a
||| function whose every tail is a lambda (the world's, for an `IO` or
||| `Core` function) gets a version taking that argument itself, the
||| lambdas' bodies in place, and a call applied at once calls it.
||| Design: `rc2/doc/world-arity-raising.md`. Disable with
||| `--directive noarityraise`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.ArityRaiseCExp

import Compiler.RC2.Emit.Util
import Compiler.RC2.Opts.Acting
import Compiler.RC2.Util

import Core.CompileExpr
import Core.Context
import Core.FC
import Core.Name

import Data.SortedMap
import Data.SortedSet
import Data.Vect

%default covering

-------------------------------------------------------------------------------
-- Plan

data Tail = TLam | TCrash | TCall Name Nat | TOther

||| Check what runs on the way to each tail. A tail call passes control
||| to another producer, but evaluates its arguments here.
tails : (acting : NamedCExp -> Bool) -> NamedCExp -> List (Tail, Bool)
tails _ (NmLam _ _ _) = [(TLam, False)]
tails acting (NmLet _ _ v b) =
    let here = acting v
    in map (\(t, acted) => (t, acted || here)) (tails acting b)
tails acting (NmConCase _ sc alts def) =
    let here = acting sc
    in map (\(t, acted) => (t, acted || here))
           (foldr (\(MkNConAlt _ _ _ _ b), acc => tails acting b ++ acc) (maybe [] (tails acting) def) alts)
tails acting (NmConstCase _ sc alts def) =
    let here = acting sc
    in map (\(t, acted) => (t, acted || here))
           (foldr (\(MkNConstAlt _ b), acc => tails acting b ++ acc) (maybe [] (tails acting) def) alts)
tails _ (NmCrash _ _) = [(TCrash, False)]
tails acting (NmApp _ (NmRef _ g) args) = [(TCall g (length args), any acting args)]
tails _ _ = [(TOther, False)]

||| The functions to raise: every tail a lambda, a crash, or a
||| saturated tail call to another such function (a greatest fixpoint),
||| reaching at least one lambda. A CAF is left alone: its closure is
||| built once and shared.
raisePlan : SortedMap Name Nat -> (NamedCExp -> Bool) -> List (Name, NamedDef) -> SortedSet Name
raisePlan arity check defs =
    raiseFixpoint calleeOf isLam (fromList (mapMaybe tailsOf defs))
  where
    ok : Tail -> Bool
    ok TLam = True
    ok TCrash = True
    ok (TCall g k) = lookup g arity == Just k
    ok TOther = False

    tailsOf : (Name, NamedDef) -> Maybe (Name, List Tail)
    tailsOf (n, MkNmFun (_ :: _) b) =
        let ts = tails check b
        in if all (\(t, blocked) => not blocked && ok t) ts then Just (n, map fst ts) else Nothing
    tailsOf _ = Nothing

    isLam : Tail -> Bool
    isLam TLam = True
    isLam _ = False

    calleeOf : Tail -> Maybe Name
    calleeOf (TCall g _) = Just g
    calleeOf _ = Nothing

-------------------------------------------------------------------------------
-- Rewrite

||| The name of `n`'s copy that takes the world as one more argument.
export
raisedName : Name -> Name
raisedName n = MN ("rc2_raised_" ++ cName n) 0

||| `body`'s tails handed `w`: a lambda binds its parameter to it, a tail
||| call to a function of the plan `r` calls the raised version (any other
||| callee has none), a crash stays.
raiseTails : SortedSet Name -> FC -> Name -> NamedCExp -> NamedCExp
raiseTails r fc w (NmLam lfc x b) = NmLet lfc x (NmLocal fc w) b
raiseTails r fc w (NmLet lfc x v b) = NmLet lfc x v (raiseTails r fc w b)
raiseTails r fc w (NmConCase cfc sc alts def) =
    NmConCase cfc sc (map (\(MkNConAlt n ci t as b) => MkNConAlt n ci t as (raiseTails r fc w b)) alts)
              (map (raiseTails r fc w) def)
raiseTails r fc w (NmConstCase cfc sc alts def) =
    NmConstCase cfc sc (map (\(MkNConstAlt c b) => MkNConstAlt c (raiseTails r fc w b)) alts)
                (map (raiseTails r fc w) def)
raiseTails r fc w e@(NmApp afc (NmRef rfc g) args) =
    if contains g r
       then NmApp afc (NmRef rfc (raisedName g)) (args ++ [NmLocal fc w])
       else e
raiseTails _ _ _ e = e

mutual
  ||| Occurrences of the local `x` in `e` (not minding shadowing; a
  ||| rebinding of `x` makes `moveInto` give up anyway).
  export
  uses : Name -> NamedCExp -> Nat
  uses x (NmLocal _ y) = if x == y then 1 else 0
  uses x (NmLam _ _ b) = uses x b
  uses x (NmLet _ _ v b) = uses x v + uses x b
  uses x (NmApp _ g args) = uses x g + usesAll x args
  uses x (NmCon _ _ _ _ args) = usesAll x args
  uses x (NmOp _ _ args) = usesAll x (toList args)
  uses x (NmExtPrim _ _ args) = usesAll x args
  uses x (NmForce _ _ t) = uses x t
  uses x (NmDelay _ _ t) = uses x t
  uses x (NmConCase _ sc alts def) =
      uses x sc + sum (map (\(MkNConAlt _ _ _ _ b) => uses x b) alts) + maybe 0 (uses x) def
  uses x (NmConstCase _ sc alts def) =
      uses x sc + sum (map (\(MkNConstAlt _ b) => uses x b) alts) + maybe 0 (uses x) def
  uses _ _ = 0

  usesAll : Name -> List NamedCExp -> Nat
  usesAll x = sum . map (uses x)

||| Every local `e` names.
localsIn : NamedCExp -> List Name
localsIn (NmLocal _ y) = [y]
localsIn (NmLam _ _ b) = localsIn b
localsIn (NmLet _ _ v b) = localsIn v ++ localsIn b
localsIn (NmApp _ g args) = localsIn g ++ concatMap localsIn args
localsIn (NmCon _ _ _ _ args) = concatMap localsIn args
localsIn (NmOp _ _ args) = concatMap localsIn (toList args)
localsIn (NmExtPrim _ _ args) = concatMap localsIn args
localsIn (NmForce _ _ t) = localsIn t
localsIn (NmDelay _ _ t) = localsIn t
localsIn (NmConCase _ sc alts def) =
    localsIn sc ++ concatMap (\(MkNConAlt _ _ _ _ b) => localsIn b) alts ++ maybe [] localsIn def
localsIn (NmConstCase _ sc alts def) =
    localsIn sc ++ concatMap (\(MkNConstAlt _ b) => localsIn b) alts ++ maybe [] localsIn def
localsIn _ = []

||| Sharing matters even for a pure call. Building another closure or
||| delay does not run its body.
work : NamedCExp -> Bool
work (NmApp {}) = True
work (NmForce {}) = True
work (NmExtPrim {}) = True
work (NmLam {}) = False
work (NmDelay {}) = False
work e = any work (subs e)

||| `e` with its one use of `x`, an application `x w rest`, replaced by
||| `mk w rest`; `Nothing` if that use is anything else, or if a binder
||| on the way to it rebinds a name in `bad` (`x` and the names the moved
||| expression reads), which would capture them.
moveInto : Bool -> Name -> List Name -> (NamedCExp -> List NamedCExp -> NamedCExp) -> NamedCExp -> Maybe NamedCExp
moveInto cross x bad mk e = go e
  where
    has : NamedCExp -> Bool
    has t = uses x t > 0

    binds : Name -> Bool
    binds y = elem y bad

    -- The one argument holding the use, rewritten; the others as they are.
    goList : List NamedCExp -> Maybe (List NamedCExp)

    go : NamedCExp -> Maybe NamedCExp
    go (NmApp fc h@(NmLocal _ y) (w :: rest)) =
        if y == x && not (has w) && not (any has rest)
           then Just (mk w rest)
           else NmApp fc h <$> goList (w :: rest)
    go (NmLam fc y b) = if not cross || binds y then Nothing else NmLam fc y <$> go b
    go (NmLet fc y v b) =
        if has v then (\v' => NmLet fc y v' b) <$> go v
        else if binds y then Nothing else NmLet fc y v <$> go b
    go (NmApp fc g args) =
        if has g then (\g' => NmApp fc g' args) <$> go g else NmApp fc g <$> goList args
    go (NmCon fc n ci t args) = NmCon fc n ci t <$> goList args
    go (NmExtPrim fc p args) = NmExtPrim fc p <$> goList args
    go (NmForce fc lr t) = NmForce fc lr <$> go t
    go (NmDelay fc lr t) = if cross then NmDelay fc lr <$> go t else Nothing
    go (NmConCase fc sc alts def) =
        if has sc then (\sc' => NmConCase fc sc' alts def) <$> go sc
        else case break (\(MkNConAlt _ _ _ _ b) => has b) alts of
                  (pre, MkNConAlt n ci t as b :: post) =>
                      if any binds as then Nothing
                      else (\b' => NmConCase fc sc (pre ++ MkNConAlt n ci t as b' :: post) def) <$> go b
                  (_, []) => (\d => NmConCase fc sc alts (Just d)) <$> (def >>= go)
    go (NmConstCase fc sc alts def) =
        if has sc then (\sc' => NmConstCase fc sc' alts def) <$> go sc
        else case break (\(MkNConstAlt _ b) => has b) alts of
                  (pre, MkNConstAlt c b :: post) =>
                      (\b' => NmConstCase fc sc (pre ++ MkNConstAlt c b' :: post) def) <$> go b
                  (_, []) => (\d => NmConstCase fc sc alts (Just d)) <$> (def >>= go)
    -- Anything else (an `NmOp`'s argument, say) is left alone.
    go _ = Nothing

    goList [] = Nothing
    goList (a :: as) = if has a then (:: as) <$> go a else (a ::) <$> goList as

||| Every `(f xs) w` with `f` raised and `xs` saturating it calls the
||| raised version instead.
rewriteSites : SortedSet Name -> SortedSet Name -> SortedMap Name Nat -> NamedCExp -> NamedCExp
rewriteSites cheap r arity = go
  where
    mutual
      go : NamedCExp -> NamedCExp
      go (NmApp fc (NmApp ifc (NmRef rfc f) xs) (w :: rest)) =
          let xs' = map go xs
              w' = go w
              rest' = map go rest
          in if contains f r && lookup f arity == Just (length xs)
                then let call = NmApp ifc (NmRef rfc (raisedName f)) (xs' ++ [w'])
                     in if null rest' then call else NmApp fc call rest'
                else NmApp fc (NmApp ifc (NmRef rfc f) xs') (w' :: rest')
      go (NmLam fc x b) = NmLam fc x (go b)
      -- `let x = f xs in ... x w ...`, `x`'s only use: the closure is
      -- applied at once there too, so that use calls the raised version
      -- unless that would repeat work. A single use under a lambda or
      -- delay can run many times, including the arguments of `f`.
      go (NmLet fc x v b) =
          let v' = go v
              b' = go b
              kept = NmLet fc x v' b'
          in case v' of
                  NmApp ifc (NmRef rfc f) xs =>
                      if contains f r && lookup f arity == Just (length xs) && uses x b' == 1
                         then fromMaybe kept $
                                moveInto (contains f cheap && not (any work xs)) x (x :: concatMap localsIn xs)
                                  (\w', rest => let call = NmApp ifc (NmRef rfc (raisedName f)) (xs ++ [w'])
                                                in if null rest then call else NmApp ifc call rest)
                                  b'
                         else kept
                  _ => kept
      go (NmApp fc g args) = NmApp fc (go g) (map go args)
      go (NmCon fc n ci t args) = NmCon fc n ci t (map go args)
      go (NmOp fc op args) = NmOp fc op (map go args)
      go (NmExtPrim fc p args) = NmExtPrim fc p (map go args)
      go (NmForce fc lr t) = NmForce fc lr (go t)
      go (NmDelay fc lr t) = NmDelay fc lr (go t)
      go (NmConCase fc sc alts def) =
          NmConCase fc (go sc) (map (\(MkNConAlt n ci t as b) => MkNConAlt n ci t as (go b)) alts) (map go def)
      go (NmConstCase fc sc alts def) =
          NmConstCase fc (go sc) (map (\(MkNConstAlt c b) => MkNConstAlt c (go b)) alts) (map go def)
      go e = e

data Shared : Type where

||| A stored closure and the direct call can share the body of a tail
||| lambda. Keep it in place if binding its argument first can expose a
||| direct call to another producer (in particular a recursive call).
share : {auto h : Ref Shared (List (Name, FC, NamedDef))} -> {auto i : Ref FreshId Int} ->
        SortedSet Name -> Name -> List Name -> NamedCExp -> Core NamedCExp
share r n env (NmLam fc x b) = do
    i <- freshId
    let f = MN ("rc2_shared_" ++ cName n) i
        caps = Prelude.toList (SortedSet.fromList (filter (\y => y /= x && mentions y b) env))
    update Shared ((f, fc, MkNmFun (caps ++ [x]) b) ::)
    -- Keep both calls saturated. The inliner counts only direct calls,
    -- so a partial application would let it copy the body into the worker.
    pure (NmLam fc x (NmApp fc (NmRef fc f) (map (NmLocal fc) (caps ++ [x]))))
share r n env e@(NmLet fc x v b) =
    case v of
        NmApp _ (NmRef _ f) _ => if contains f r && uses x b == 1 then pure e else next
        _ => next
  where
    next : Core NamedCExp
    next = NmLet fc x v <$> share r n (x :: env) b
share r n env (NmConCase fc sc alts def) =
    NmConCase fc sc <$> traverse (\(MkNConAlt c ci t as b) => MkNConAlt c ci t as <$> share r n (as ++ env) b) alts
                    <*> traverseOpt (share r n env) def
share r n env (NmConstCase fc sc alts def) =
    NmConstCase fc sc <$> traverse (\(MkNConstAlt c b) => MkNConstAlt c <$> share r n env b) alts
                      <*> traverseOpt (share r n env) def
share _ _ _ e = pure e

||| A producer with work to share keeps its prefix for callers storing
||| the closure. A cheap one only needs a wrapper of the raised version.
export
applyArityRaiseCExp : Maybe NamedCExp -> List (Name, FC, NamedDef) -> Core (Maybe NamedCExp, List (Name, FC, NamedDef))
applyArityRaiseCExp main defs = do
    let named = map (\(n, _, d) => (n, d)) defs
        arity : SortedMap Name Nat :=
            fromList (mapMaybe (\(n, d) => case d of
                                               MkNmFun args _ => Just (n, length args)
                                               _ => Nothing) named)
        quiet = quietNamed named
        r = raisePlan arity (mayActNamed quiet) named
        cheap = raisePlan arity work named
        site = rewriteSites cheap r arity
    _ <- newRef Shared []
    _ <- newRef FreshId 0
    raised <- traverse (raise cheap r site) defs
    shared <- get Shared
    pure (map site main, foldr (++) shared raised)
  where
    w : Name
    w = MN "rc2world" 0

    raise : {auto h : Ref Shared (List (Name, FC, NamedDef))} -> {auto i : Ref FreshId Int} ->
            SortedSet Name -> SortedSet Name -> (NamedCExp -> NamedCExp) ->
            (Name, FC, NamedDef) -> Core (List (Name, FC, NamedDef))
    raise cheap r site (n, fc, MkNmFun args b) =
        if not (contains n r) then pure [(n, fc, MkNmFun args (site b))]
        else do
            let thin = contains n cheap
                target = raisedName n
                wrapper = NmLam fc w (NmApp fc (NmRef fc target) (map (NmLocal fc) args ++ [NmLocal fc w]))
            body <- if thin then pure b else share r n args (site b)
            -- Binding `w` first lets a single-use recursive call in the
            -- raised body become a direct call without crossing a lambda.
            let raised = site (raiseTails r fc w body)
            pure [ (n, fc, MkNmFun args (if thin then wrapper else body))
                 , (target, fc, MkNmFun (args ++ [w]) raised) ]
    raise _ _ site (n, fc, MkNmError b) = pure [(n, fc, MkNmError (site b))]
    raise _ _ _ d = pure [d]
