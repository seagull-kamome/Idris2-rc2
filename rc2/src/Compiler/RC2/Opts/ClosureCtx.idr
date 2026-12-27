||| Difference lists carried by a self-recursive function: a parameter
||| extended with `c . (y ::)` on every recursive call and applied once
||| at the end is kept as a chain of cells with an open hole instead of
||| a chain of closures, so extending and applying it are both O(1) and
||| use no stack. Design, eligibility and pipeline position:
||| `rc2/doc/closure-accumulator.md`. Disable with `--directive noctx`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.ClosureCtx

import Compiler.RC2.Emit.Util
import Compiler.RC2.RCExp
import Compiler.RC2.Util

import Core.CompileExpr
import Core.Context

import Data.List1
import Data.SortedMap
import Data.SortedSet
import Data.Vect

%default covering

-------------------------------------------------------------------------------
-- Lambdas that extend a context

||| `L caps.. x = let cell = C fields; apply c [cell]`: `x` fills field
||| `hole` of `C`, and `c` is the capture at position `cPos`.
record Extender where
  constructor MkExtender
  params : List LocalId
  cPos : Nat
  con : (FC, Name, ConInfo, Maybe Int)
  fields : List RCLocal
  hole : Nat

extenderOf : SortedSet Name -> RCDef -> Maybe Extender
extenderOf newtypes (MkRCFun params _ False
                      (RLet _ cell _ (RCon fc n ci tag fields Nothing)
                            (RApp _ Nothing (RCLoc c) (RCLoc cell' ::: [])))) = do
    let ids = map fst params
    guard (cell == cell' && heapCon ci && not (contains n newtypes))
    x <- last' ids
    cPos <- findIndex (== c) ids
    guard (c /= x)
    [hole] <- pure (findIndices (== RCLoc x) fields)
        | _ => Nothing
    guard (all (\f => case f of
                          RCLoc i => i /= c && elem i ids
                          _ => True) fields)
    pure (MkExtender ids (finToNat cPos) (fc, n, ci, tag) fields hole)
extenderOf _ _ = Nothing

||| The extender's cell for one site, `x` left as the hole.
cellFor : Extender -> List RCLocal -> RCExp
cellFor e caps =
    let (fc, n, ci, tag) = e.con
        sub : SortedMap LocalId RCLocal
        sub = fromList (zip e.params caps)
        field = \f => case f of
                          RCLoc i => fromMaybe RCNull (SortedMap.lookup i sub)
                          _ => f
    in RCon fc n ci tag (map field e.fields) Nothing

-------------------------------------------------------------------------------
-- Finding a context parameter

mentions : LocalId -> RCExp -> Bool
mentions c = mentionsLocal (RCLoc c)

||| Whether `c` (parameter `j` of `f`) is used only as a context:
||| extended at self tail calls, passed unchanged at self tail calls,
||| applied at most once per path and never after that. Returns the
||| extension sites (their let-bound partials) on success.
|||
||| A node with children it does not walk (a wrapper such as `RDrop`)
||| makes `f` ineligible: `rewriteBody` walks every child, and would
||| otherwise rewrite a self call no check here has seen.
export
contextSites : Name -> Nat -> LocalId -> SortedMap Name Extender -> RCExp -> Maybe (SortedMap LocalId (Name, List RCLocal))
contextSites f j c exts body = go empty body
  where
    selfArgOk : SortedMap LocalId (Name, List RCLocal) -> List RCLocal -> Maybe (SortedMap LocalId (Name, List RCLocal))
    selfArgOk pending args = do
        a <- getAt j args
        guard (length (filter (== RCLoc c) args) == (if a == RCLoc c then 1 else 0))
        case a of
             RCLoc v => if v == c then pure empty
                        else map (singleton v) (lookup v pending)
             _ => Nothing

    go : SortedMap LocalId (Name, List RCLocal) -> RCExp -> Maybe (SortedMap LocalId (Name, List RCLocal))
    go pending (RLet _ v _ value rest) = case value of
        RUnderApp _ l 1 caps =>
            case lookup l exts of
                 Just e =>
                     if getAt e.cPos caps == Just (RCLoc c)
                        && length (filter (== RCLoc c) caps) == 1
                        && countUsesR (RCLoc v) rest == 1
                        then do r <- go (insert v (l, caps) pending) rest
                                -- The partial must reach a self call, or `c` escapes in it.
                                guard (isJust (lookup v r))
                                pure r
                        else if mentions c value then Nothing else go pending rest
                 Nothing => if mentions c value then Nothing else go pending rest
        RApp _ Nothing (RCLoc c') (a ::: []) =>
            if c' == c
               then if a /= RCLoc c && not (mentions c rest) then go pending rest else Nothing
               else if mentions c value then Nothing else go pending rest
        _ => if mentions c value then Nothing else go pending rest
    go pending (RAppName _ Nothing g args) =
        if g == f then selfArgOk pending args
        else if any (== RCLoc c) args then Nothing else pure empty
    go _ (RApp _ Nothing (RCLoc c') (a ::: [])) =
        if c' == c && a /= RCLoc c then pure empty
        else if a == RCLoc c then Nothing else pure empty
    go pending (RCmpCase _ _ args _ t e) =
        if any (== RCLoc c) (toList args) then Nothing else mergeLeft <$> go pending t <*> go pending e
    go pending (RConCase _ sc alts mDef) =
        if sc == RCLoc c then Nothing
        else foldl (\acc, (MkRConAlt _ _ _ _ b) => mergeLeft <$> acc <*> go pending b)
                   (maybe (pure empty) (go pending) mDef) alts
    go pending (RConstCase _ sc alts mDef) =
        if sc == RCLoc c then Nothing
        else foldl (\acc, (MkRConstAlt _ b) => mergeLeft <$> acc <*> go pending b)
                   (maybe (pure empty) (go pending) mDef) alts
    go _ e = if null (children e) && not (mentions c e) then pure empty else Nothing

-------------------------------------------------------------------------------
-- Rewriting

data Mode = Entry | Acc LocalId LocalId

rewriteBody : {auto v : Ref VarId Int} -> Name -> Name -> Nat -> LocalId -> Nat
           -> SortedMap Name Extender -> SortedMap LocalId (Name, List RCLocal) -> Mode -> RCExp -> Core RCExp
rewriteBody f f' j c k exts sites mode = go
  where
    fill : FC -> LocalId -> RCLocal -> RCExp -> Core RCExp
    fill fc last value rest = do
        u <- freshVarId
        pure $ RLet fc u RBoxed (RFill fc (RCLoc last) value []) rest

    ||| `rest` given the address of the hole of the new cell `v`, taken
    ||| before `rest` consumes `v`.
    withHole : FC -> LocalId -> (LocalId -> Core RCExp) -> Core RCExp
    withHole fc v rest = do
        h <- freshVarId
        RLet fc h (RNative (TPrim IntType)) (RHole fc (RCLoc v) k) <$> rest h

    replaceAt : Nat -> RCLocal -> List RCLocal -> List RCLocal
    replaceAt _ _ [] = []
    replaceAt Z x (_ :: xs) = x :: xs
    replaceAt (S n) x (y :: ys) = y :: replaceAt n x ys

    applied : FC -> RCLocal -> Core RCExp
    applied fc a = case mode of
        Entry => pure (RApp fc Nothing (RCLoc c) (a ::: []))
        Acc res last => fill fc last a (RApp fc Nothing (RCLoc c) (RCLoc res ::: []))

    go : RCExp -> Core RCExp
    go (RLet fc v rep value rest) = case lookup v sites of
        Just (l, caps) => case lookup l exts of
            Just e => do
                rest' <- go rest
                case mode of
                     Entry => pure (RLet fc v RBoxed (cellFor e caps) rest')
                     Acc _ _ => pure (RLet fc v RBoxed (cellFor e caps) rest')
            Nothing => RLet fc v rep value <$> go rest
        Nothing => case value of
            RApp afc Nothing (RCLoc c') (a ::: []) =>
                if c' == c then RLet fc v rep <$> applied afc a <*> go rest
                else RLet fc v rep value <$> go rest
            _ => RLet fc v rep value <$> go rest
    go e@(RAppName fc Nothing g args) =
        if g /= f then pure e
        else case getAt j args of
            Just (RCLoc v) =>
                if v == c
                   then case mode of
                             Entry => pure e
                             Acc res last => pure (RAppName fc Nothing f' (args ++ [RCLoc res, RCLoc last]))
                   else let args' = replaceAt j (RCLoc c) args
                        in case mode of
                                Entry => withHole fc v $ \h => pure (RAppName fc Nothing f' (args' ++ [RCLoc v, RCLoc h]))
                                Acc res last => withHole fc v $ \h =>
                                    fill fc last (RCLoc v) (RAppName fc Nothing f' (args' ++ [RCLoc res, RCLoc h]))
            _ => pure e
    go e@(RApp fc Nothing (RCLoc c') (a ::: [])) = if c' == c then applied fc a else pure e
    -- `contextSites` has walked every node with children in an eligible body.
    go e = traverseChildren @{Applicative.CORE} go e

-------------------------------------------------------------------------------
-- Whole program

||| The first parameter of `f` that qualifies as a context, with its
||| extension sites and the hole's field index.
contextParam : Name -> List (LocalId, Rep) -> SortedMap Name Extender -> RCExp -> Maybe (Nat, LocalId, Nat, SortedMap LocalId (Name, List RCLocal))
contextParam f params exts body = 
    if hasExtender body then head' (mapMaybe try (zip [0 .. length params] params)) else Nothing
  where
    -- Cheap pre-check: most functions build no extender partial at all.
    hasExtender : RCExp -> Bool
    hasExtender (RLet _ _ _ value rest) = hasExtender value || hasExtender rest
    hasExtender (RUnderApp _ l _ _) = isJust (lookup l exts)
    hasExtender (RCmpCase _ _ _ _ t e) = hasExtender t || hasExtender e
    hasExtender (RConCase _ _ alts mDef) = any (\(MkRConAlt _ _ _ _ b) => hasExtender b) alts || maybe False hasExtender mDef
    hasExtender (RConstCase _ _ alts mDef) = any (\(MkRConstAlt _ b) => hasExtender b) alts || maybe False hasExtender mDef
    hasExtender _ = False

  where
    try : (Nat, (LocalId, Rep)) -> Maybe (Nat, LocalId, Nat, SortedMap LocalId (Name, List RCLocal))
    try (j, (c, RBoxed)) = do
        sites <- contextSites f j c exts body
        guard (not (null sites))
        let holes = nub (mapMaybe (\(l, _) => map hole (lookup l exts)) (values sites))
            cons = nub (mapMaybe (\(l, _) => map (\e => let (_, n, _, _) = e.con in n) (lookup l exts)) (values sites))
        case (holes, cons) of
             ([k], [_]) => pure (j, c, k, sites)
             _ => Nothing
    try _ = Nothing

||| Every function with a context parameter becomes an entry plus its
||| accumulating twin `MN "rc2_ctx_<f>"`; everything else is left as is.
||| Also returns the twins' `last` parameters, as `Trmc.applyTrmc`.
export
applyClosureCtx : {auto v : Ref VarId Int} -> List (Name, RCDef) -> Core (List (Name, RCDef), List LocalId)
applyClosureCtx defs = do
    _ <- newRef FreshId 0
    -- Bound here, not in `where`: a `where` binding is re-evaluated at
    -- every use (doc/constant-constructor-specialization.md).
    let newtypes : SortedSet Name := fromList (mapMaybe (\(n, d) => case d of
                                                                MkRCCon _ _ (Just _) => Just n
                                                                _ => Nothing) defs)
    let exts : SortedMap Name Extender := fromList (mapMaybe (\(n, d) => map (n,) (extenderOf newtypes d)) defs)
    let existing : SortedSet Name := fromList (map fst defs)
    if null exts then pure (defs, []) else do
        rs <- traverse (one exts existing) defs
        pure (foldr (++) [] (map fst rs), mapMaybe snd rs)
  where
    fresh : {auto r : Ref FreshId Int} -> SortedSet Name -> Name -> Core Name
    fresh existing n = do
        i <- freshId
        let cand = MN ("rc2_ctx_" ++ cName n) i
        if contains cand existing then fresh existing n else pure cand

    one : {auto r : Ref FreshId Int} -> SortedMap Name Extender -> SortedSet Name -> (Name, RCDef) -> Core (List (Name, RCDef), Maybe LocalId)
    one exts existing (n, d@(MkRCFun params@(_ :: _) RBoxed False body)) =
        case contextParam n params exts body of
             Nothing => pure ([(n, d)], Nothing)
             Just (j, c, k, sites) => do
                 n' <- fresh existing n
                 res <- freshVarId
                 last <- freshVarId
                 entry <- rewriteBody n n' j c k exts sites Entry body
                 acc <- rewriteBody n n' j c k exts sites (Acc res last) body
                 pure ([ (n, MkRCFun params RBoxed False entry)
                       , (n', MkRCFun (params ++ [(res, RBoxed), (last, RBoxed)]) RBoxed False acc) ], Just last)
    one _ _ nd = pure ([nd], Nothing)
