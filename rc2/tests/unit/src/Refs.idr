||| The walks that `nodeRefs` and `mapPostDrops` replaced, kept as they were (`directReads`, `mentionedLocals`,
||| `freeLocalsR`, `mentionsLocal`, `countUsesR`, `stripOwnership`, `dropOwnership`, `usesInvariant`), and the shapes
||| they are compared on: one node of every kind of `RCExp`, each naming locals that no other names, plus the nodes
||| nested in each other. A kind of node added to `RCExp` has to be added to `corpus` too.
module Refs

import Compiler.RC2.RCExp
import Compiler.RC2.Pretty
import Compiler.RC2.Rewrite
import Compiler.RC2.Util

import Core.CompileExpr
import Core.Core
import Core.TT

import Data.List
import Data.DPair
import Data.List1
import Data.SortedSet
import Data.String
import Data.Vect

%default covering

insertAll : List RCLocal -> SortedSet RCLocal -> SortedSet RCLocal
insertAll xs acc = foldl (flip insert) acc xs

oldDirectReads : RCExp -> List RCLocal
oldDirectReads (RV _ l) = [l]
oldDirectReads (RAppName _ _ _ args) = args
oldDirectReads (RAppNameRep _ _ _ _ pd args) = map RCLoc pd ++ args
oldDirectReads (RAppFFIInline _ _ _ _ pd args) = map RCLoc pd ++ args
oldDirectReads (RUnderApp _ _ _ args) = args
oldDirectReads (RDelay _ _ _ caps) = caps
oldDirectReads (RForce _ _ v pd) = v :: map RCLoc pd
oldDirectReads (RApp _ _ c args) = c :: forget args
oldDirectReads (RCon _ _ _ _ args _) = args
oldDirectReads (RRetPack _ _ _ fields) = fields
oldDirectReads (RStackCon _ _ _ _ args) = args
oldDirectReads (ROp _ _ _ args pd) = toList args ++ map RCLoc pd
oldDirectReads (RExtPrim _ _ _ args pd) = args ++ map RCLoc pd
oldDirectReads (RStructGet _ sv _ pd) = sv :: map RCLoc pd
oldDirectReads (RStructSet _ sv _ val pd) = sv :: val :: map RCLoc pd
oldDirectReads (RFill _ cell field val pd) = cell :: field :: val :: map RCLoc pd
oldDirectReads (RCmpCase _ _ args pd _ _) = toList args ++ map RCLoc pd
oldDirectReads (RConCase _ sc _ _) = [sc]
oldDirectReads (RConstCase _ sc _ _) = [sc]
oldDirectReads (RDup _ x _ _) = [RCLoc x]
oldDirectReads (RFree _ x _) = [RCLoc x]
oldDirectReads (RReuseOffer _ _ ds us _) = map RCLoc (ds ++ us)
oldDirectReads (RLoop _ _ initial pd _) = initial ++ map RCLoc pd
oldDirectReads (RLoopContinue _ args pd) = args ++ map RCLoc pd
oldDirectReads (RJump _ _ args) = args
oldDirectReads _ = []

oldMentionedAcc : SortedSet RCLocal -> RCExp -> SortedSet RCLocal
oldMentionedAcc acc (RV _ v) = insert v acc
oldMentionedAcc acc (RAppName _ _ _ args) = insertAll args acc
oldMentionedAcc acc (RAppNameRep _ _ _ _ postDrop args) = insertAll args (insertAll (map RCLoc postDrop) acc)
oldMentionedAcc acc (RAppFFIInline _ _ _ _ postDrop args) = insertAll args (insertAll (map RCLoc postDrop) acc)
oldMentionedAcc acc (RUnderApp _ _ _ args) = insertAll args acc
oldMentionedAcc acc (RApp _ _ c args) = insertAll (forget args) (insert c acc)
oldMentionedAcc acc (RLet _ _ _ value body) =
    oldMentionedAcc (oldMentionedAcc acc value) body
oldMentionedAcc acc (RCon _ _ _ _ args reuseFrom) =
    insertAll args (maybe acc (\r => insert r acc) reuseFrom)
oldMentionedAcc acc (RRetPack _ _ _ fields) = foldl (\a, f => insert f a) acc fields
oldMentionedAcc acc (RStackCon _ _ _ _ args) = insertAll args acc
oldMentionedAcc acc (ROp _ _ _ args postDrop) = insertAll (toList args) (insertAll (map RCLoc postDrop) acc)
oldMentionedAcc acc (RExtPrim _ _ _ args postDrop) = insertAll args (insertAll (map RCLoc postDrop) acc)
oldMentionedAcc acc (RStructGet _ structVar _ postDrop) = insert structVar (insertAll (map RCLoc postDrop) acc)
oldMentionedAcc acc (RStructSet _ structVar _ value postDrop) =
    insert structVar (insert value (insertAll (map RCLoc postDrop) acc))
oldMentionedAcc acc (RFill _ cell field value postDrop) =
    insert cell (insert field (insert value (insertAll (map RCLoc postDrop) acc)))
oldMentionedAcc acc (RCmpCase _ _ args postDrop t f) =
    oldMentionedAcc (oldMentionedAcc (insertAll (toList args) (insertAll (map RCLoc postDrop) acc)) t) f
oldMentionedAcc acc (RConCase _ sc alts mDef) =
    let acc' = foldl (\a, (MkRConAlt _ _ _ _ body) => oldMentionedAcc a body) (insert sc acc) alts
    in maybe acc' (oldMentionedAcc acc') mDef
oldMentionedAcc acc (RConstCase _ sc alts mDef) =
    let acc' = foldl (\a, (MkRConstAlt _ body) => oldMentionedAcc a body) (insert sc acc) alts
    in maybe acc' (oldMentionedAcc acc') mDef
oldMentionedAcc acc (RDup _ v _ body) = oldMentionedAcc (insert (RCLoc v) acc) body
oldMentionedAcc acc (RDrop _ vars body) = oldMentionedAcc (insertAll (map RCLoc vars) acc) body
oldMentionedAcc acc (RFree _ v body) = oldMentionedAcc (insert (RCLoc v) acc) body
oldMentionedAcc acc (RReleaseReuse _ v body) = oldMentionedAcc (insert (RCLoc v) acc) body
oldMentionedAcc acc (RReuseOffer _ sc dupOnShared dropOnUnique body) =
    oldMentionedAcc (insertAll (map RCLoc dupOnShared) (insertAll (map RCLoc dropOnUnique) (insert (RCLoc sc) acc))) body
oldMentionedAcc acc (RLoop _ _ initial prologueDrop body) =
    oldMentionedAcc (insertAll initial (insertAll (map RCLoc prologueDrop) acc)) body
oldMentionedAcc acc (RLoopContinue _ args postDrop) = insertAll args (insertAll (map RCLoc postDrop) acc)
oldMentionedAcc acc (RMemoize _ _ _ body) = oldMentionedAcc acc body
oldMentionedAcc acc (RDelay _ _ _ caps) = insertAll caps acc
oldMentionedAcc acc (RForce _ _ v postDrop) = insertAll (v :: map RCLoc postDrop) acc
oldMentionedAcc acc (RJoin _ _ _ scope body) = oldMentionedAcc (oldMentionedAcc acc scope) body
oldMentionedAcc acc (RJump _ _ args) = insertAll args acc
-- RPrimVal/RErased/RCrash: no locals at all.
oldMentionedAcc acc _ = acc

--
------------------------------------------------------------------------
-- freeLocalsR, mentionsLocal and countUsesR as they were (before they were written on nodeRefs)

oldFree : RCExp -> SortedSet RCLocal
oldFree (RV _ v) = singleton v
oldFree (RAppName _ _ _ args) = fromList args
oldFree (RUnderApp _ _ _ args) = fromList args
oldFree (RApp _ _ c args) = fromList (c :: forget args)
oldFree (RLet _ var _ value body) =
    union (oldFree value) (delete (RCLoc var) (oldFree body))
-- `reuseFrom` isn't counted here (or in countUsesR below) -- like
-- ROp's postDrop, the local it names is already counted via its own
-- real binding site (the enclosing RConCase's `sc`), so adding it
-- again would only be redundant, never additive.
oldFree (RCon _ _ _ _ args _) = fromList args
oldFree (RRetPack _ _ _ fields) = fromList fields
oldFree (RStackCon _ _ _ _ args) = fromList args
oldFree (ROp _ _ _ args _) = fromList (toList args)
oldFree (RExtPrim _ _ _ args _) = fromList args
oldFree (RStructGet _ structVar _ _) = singleton structVar
oldFree (RStructSet _ structVar _ value _) = fromList [structVar, value]
oldFree (RFill _ cell field value _) = fromList [cell, field, value]
oldFree (RCmpCase _ _ args _ t f) =
    union (fromList (toList args)) (union (oldFree t) (oldFree f))
oldFree (RConCase _ sc alts mDef) =
    let altsFree = map (\(MkRConAlt _ _ _ args body) =>
                          difference (oldFree body) (fromList (map RCLoc args))) alts
        allFree = maybe altsFree (\d => oldFree d :: altsFree) mDef
    in insert sc (concat allFree)
oldFree (RConstCase _ sc alts mDef) =
    let altsFree = map (\(MkRConstAlt _ body) => oldFree body) alts
        allFree = maybe altsFree (\d => oldFree d :: altsFree) mDef
    in insert sc (concat allFree)
oldFree (RDup _ v _ body) = insert (RCLoc v) (oldFree body)
oldFree (RDrop _ vars body) = union (fromList (map RCLoc vars)) (oldFree body)
oldFree (RFree _ v body) = insert (RCLoc v) (oldFree body)
oldFree (RReleaseReuse _ v body) = insert (RCLoc v) (oldFree body)
oldFree (RReuseOffer _ sc dupOnShared dropOnUnique body) =
    union (insert (RCLoc sc) (fromList (map RCLoc dupOnShared) `union` fromList (map RCLoc dropOnUnique))) (oldFree body)
oldFree (RMemoize _ _ _ body) = oldFree body
oldFree (RDelay _ _ _ caps) = fromList caps
oldFree (RForce _ _ v _) = fromList [v]
oldFree (RJoin _ _ params scope body) =
    union (oldFree scope)
          (difference (oldFree body) (fromList (map (RCLoc . fst) params)))
oldFree (RJump _ _ args) = fromList args
oldFree _ = empty

oldMentions : RCLocal -> RCExp -> Bool
oldMentions l (RV _ v) = v == l
oldMentions l (RAppName _ _ _ args) = elem l args
oldMentions l (RUnderApp _ _ _ args) = elem l args
oldMentions l (RApp _ _ c args) = c == l || elem l args
oldMentions l (RLet _ var _ value body) =
    oldMentions l value || (l /= RCLoc var && oldMentions l body)
oldMentions l (RCon _ _ _ _ args _) = elem l args
oldMentions l (RRetPack _ _ _ fields) = elem l fields
oldMentions l (RStackCon _ _ _ _ args) = elem l args
oldMentions l (ROp _ _ _ args _) = elem l (toList args)
oldMentions l (RExtPrim _ _ _ args _) = elem l args
oldMentions l (RStructGet _ structVar _ _) = structVar == l
oldMentions l (RStructSet _ structVar _ value _) = structVar == l || value == l
oldMentions l (RFill _ cell field value _) = cell == l || field == l || value == l
oldMentions l (RCmpCase _ _ args _ t f) =
    elem l (toList args) || oldMentions l t || oldMentions l f
oldMentions l (RConCase _ sc alts mDef) =
    sc == l
    || any (\(MkRConAlt _ _ _ args body) => not (elem l (map RCLoc args)) && oldMentions l body) alts
    || maybe False (oldMentions l) mDef
oldMentions l (RConstCase _ sc alts mDef) =
    sc == l
    || any (\(MkRConstAlt _ body) => oldMentions l body) alts
    || maybe False (oldMentions l) mDef
oldMentions l (RDup _ v _ body) = RCLoc v == l || oldMentions l body
oldMentions l (RDrop _ vars body) = elem l (map RCLoc vars) || oldMentions l body
oldMentions l (RFree _ v body) = RCLoc v == l || oldMentions l body
oldMentions l (RReleaseReuse _ v body) = RCLoc v == l || oldMentions l body
oldMentions l (RReuseOffer _ sc dupOnShared dropOnUnique body) =
    RCLoc sc == l || elem l (map RCLoc dupOnShared) || elem l (map RCLoc dropOnUnique) || oldMentions l body
oldMentions l (RMemoize _ _ _ body) = oldMentions l body
oldMentions l (RDelay _ _ _ caps) = elem l caps
oldMentions l (RForce _ _ v _) = v == l
oldMentions _ _ = False

oldCount : RCLocal -> RCExp -> Nat
oldCount l (RV _ v) = if v == l then 1 else 0
oldCount l (RAppName _ _ _ args) = length (filter (== l) args)
oldCount l (RUnderApp _ _ _ args) = length (filter (== l) args)
oldCount l (RApp _ _ c args) = length (filter (== l) (c :: forget args))
oldCount l (RLet _ _ _ value body) = oldCount l value + oldCount l body
oldCount l (RCon _ _ _ _ args _) = length (filter (== l) args)
oldCount l (RRetPack _ _ _ fields) = length (filter (== l) fields)
oldCount l (RStackCon _ _ _ _ args) = length (filter (== l) args)
oldCount l (ROp _ _ _ args _) = length (filter (== l) (toList args))
oldCount l (RExtPrim _ _ _ args _) = length (filter (== l) args)
oldCount l (RStructGet _ structVar _ _) = if structVar == l then 1 else 0
oldCount l (RStructSet _ structVar _ value _) = length (filter (== l) [structVar, value])
oldCount l (RFill _ cell field value _) = length (filter (== l) [cell, field, value])
oldCount l (RCmpCase _ _ args _ t f) =
    length (filter (== l) (toList args)) + oldCount l t + oldCount l f
oldCount l (RConCase _ sc alts mDef) =
    (if sc == l then 1 else 0)
    + sum (map (\(MkRConAlt _ _ _ _ body) => oldCount l body) alts)
    + maybe 0 (oldCount l) mDef
oldCount l (RConstCase _ sc alts mDef) =
    (if sc == l then 1 else 0)
    + sum (map (\(MkRConstAlt _ body) => oldCount l body) alts)
    + maybe 0 (oldCount l) mDef
oldCount l (RDup _ v extra body) = (if RCLoc v == l then S extra else 0) + oldCount l body
oldCount l (RDrop _ vars body) = length (filter (== l) (map RCLoc vars)) + oldCount l body
oldCount l (RFree _ v body) = (if RCLoc v == l then 1 else 0) + oldCount l body
oldCount l (RReleaseReuse _ v body) = (if RCLoc v == l then 1 else 0) + oldCount l body
oldCount l (RReuseOffer _ sc dupOnShared dropOnUnique body) =
    (if RCLoc sc == l then 1 else 0) + length (filter (== l) (map RCLoc dupOnShared))
    + length (filter (== l) (map RCLoc dropOnUnique)) + oldCount l body
oldCount l (RMemoize _ _ _ body) = oldCount l body
oldCount l (RDelay _ _ _ caps) = length (filter (== l) caps)
oldCount l (RForce _ _ v _) = if v == l then 1 else 0
oldCount l _ = 0


------------------------------------------------------------------------
-- stripOwnership, dropOwnership and usesInvariant as they were

oldKeep : SortedSet LocalId -> LocalId -> Bool
oldKeep ids i = not (contains i ids)

oldStrip : SortedSet LocalId -> RCExp -> RCExp
oldStrip ids (RDup fc v extra body) =
    let body' = oldStrip ids body
    in if oldKeep ids v then RDup fc v extra body' else body'
oldStrip ids (RDrop fc vs body) =
    let vs' = filter (oldKeep ids) vs
        body' = oldStrip ids body
    in if null vs' then body' else RDrop fc vs' body'
oldStrip ids (RFree fc v body) =
    let body' = oldStrip ids body
    in if oldKeep ids v then RFree fc v body' else body'
oldStrip ids (RLet fc var rep value body) =
    RLet fc var rep (oldStrip ids value) (oldStrip ids body)
oldStrip ids (ROp fc lazy op args postDrop) =
    ROp fc lazy op args (filter (oldKeep ids) postDrop)
oldStrip ids (RCmpCase fc op args postDrop t f) =
    RCmpCase fc op args (filter (oldKeep ids) postDrop)
      (oldStrip ids t) (oldStrip ids f)
oldStrip ids (RConCase {ne} fc sc alts mDef) =
    RConCase {ne = nonEmptyMap ne} fc sc (map (\(MkRConAlt n ci tag as body) => MkRConAlt n ci tag as (oldStrip ids body)) alts)
      (map (oldStrip ids) mDef)
oldStrip ids (RConstCase {ne} fc sc alts mDef) =
    RConstCase {ne = nonEmptyMap ne} fc sc (map (\(MkRConstAlt c body) => MkRConstAlt c (oldStrip ids body)) alts)
      (map (oldStrip ids) mDef)
oldStrip ids (RReleaseReuse fc v body) = RReleaseReuse fc v (oldStrip ids body)
oldStrip ids (RReuseOffer fc sc dupOnShared dropOnUnique body) = RReuseOffer fc sc dupOnShared dropOnUnique (oldStrip ids body)
oldStrip ids (RLoopContinue fc args postDrop) =
    RLoopContinue fc args (filter (oldKeep ids) postDrop)
-- Unlike every other case in this module, `RLoop` genuinely does show up
-- here: `Compiler.RC2.DualABI`'s own `synthesizeWorker` calls this
-- function over a whole worker body that may already be `RLoop`-wrapped
-- (by this same module's own `applyLoop`, having already run earlier in
-- the pipeline). `loopParams`/`initial` need no filtering of their own
-- (a promoted top-level param's shadow id was already minted fresh by
-- `applyLoop` and never re-promoted itself), but `prologueDrop` must be
-- filtered exactly like an ordinary `RDrop`'s var list above, or a
-- worker whose own signature now renders one of these ids natively
-- would still emit a drop for a value that was never boxed in that
-- worker's own rendering at all.
oldStrip ids (RLoop {sameLen} fc loopParams initial prologueDrop body) =
    RLoop fc loopParams initial
      (filter (oldKeep ids) prologueDrop)
      (oldStrip ids body)
oldStrip ids (RStructGet fc structVar sf postDrop) =
    RStructGet fc structVar sf (filter (oldKeep ids) postDrop)
oldStrip ids (RForce fc lr v postDrop) =
    RForce fc lr v (filter (oldKeep ids) postDrop)
oldStrip ids (RStructSet fc structVar sf value postDrop) =
    RStructSet fc structVar sf value (filter (oldKeep ids) postDrop)
oldStrip ids (RFill fc cell k value postDrop) =
    RFill fc cell k value (filter (oldKeep ids) postDrop)
-- A worker call made before the promotion (struct return, doc/struct-return.md)
-- already lists its Boxed arguments in `postDrop`.
oldStrip ids (RAppNameRep {sameLen} fc n argReps retRep postDrop args) =
    RAppNameRep fc n argReps retRep (filter (oldKeep ids) postDrop) args
oldStrip ids (RExtPrim fc lazy p args postDrop) =
    RExtPrim fc lazy p args (filter (oldKeep ids) postDrop)
oldStrip ids (RJoin fc label params scope body) =
    RJoin fc label params (oldStrip ids scope) (oldStrip ids body)
-- RV, RAppName, RUnderApp, RApp, RCon, RPrimVal, RErased, RCrash, RJump: no
-- ownership-tracking positions of their own.
oldStrip _ e = e

oldDrop : LocalId -> RCExp -> RCExp
oldDrop f (RDup fc x n k) = if x == f then oldDrop f k else RDup fc x n (oldDrop f k)
oldDrop f (RDrop fc vs k) =
    let vs' = filter (/= f) vs
    in (if null vs' then id else RDrop fc vs') (oldDrop f k)
oldDrop f (RFree fc x k) = if x == f then oldDrop f k else RFree fc x (oldDrop f k)
oldDrop f (ROp fc lazy op args pd) = ROp fc lazy op args (filter (/= f) pd)
oldDrop f (RExtPrim fc lazy p args pd) = RExtPrim fc lazy p args (filter (/= f) pd)
oldDrop f (RAppNameRep {sameLen} fc n argReps retRep pd args) = RAppNameRep fc n argReps retRep (filter (/= f) pd) args
oldDrop f (RAppFFIInline fc ccs fargs ret pd args) = RAppFFIInline fc ccs fargs ret (filter (/= f) pd) args
oldDrop f (RStructGet fc sv sf pd) = RStructGet fc sv sf (filter (/= f) pd)
oldDrop f (RForce fc lr v pd) = RForce fc lr v (filter (/= f) pd)
oldDrop f (RStructSet fc sv sf val pd) = RStructSet fc sv sf val (filter (/= f) pd)
oldDrop f (RFill fc cell k val pd) = RFill fc cell k val (filter (/= f) pd)
oldDrop f (RCmpCase fc op args pd t e) =
    RCmpCase fc op args (filter (/= f) pd) (oldDrop f t) (oldDrop f e)
oldDrop f (RLoopContinue fc args pd) = RLoopContinue fc args (filter (/= f) pd)
oldDrop f (RLoop {sameLen} fc ps initial pd k) = RLoop fc ps initial (filter (/= f) pd) (oldDrop f k)
oldDrop f (RReuseOffer fc sc ds us k) =
    RReuseOffer fc sc (filter (/= f) ds) (filter (/= f) us) (oldDrop f k)
oldDrop f e = mapChildren (oldDrop f) e

oldUses : LocalId -> RCExp -> Bool
oldUses p e = existsInvariantUse e
  where
    existsInvariantUse : RCExp -> Bool
    existsInvariantUse (RV _ v) = v == RCLoc p
    existsInvariantUse (RAppName _ _ _ args) = any (== RCLoc p) args
    existsInvariantUse (RUnderApp _ _ _ args) = any (== RCLoc p) args
    existsInvariantUse (RDelay _ _ _ caps) = any (== RCLoc p) caps
    existsInvariantUse (RApp _ _ c args) = c == RCLoc p || any (== RCLoc p) args
    existsInvariantUse (RLet _ _ _ value body) =
        existsInvariantUse value || existsInvariantUse body
    existsInvariantUse (RCon _ _ _ _ args _) = any (== RCLoc p) args
    existsInvariantUse (ROp _ _ _ args _) = any (== RCLoc p) (toList args)
    existsInvariantUse (RExtPrim _ _ _ args _) = any (== RCLoc p) args
    existsInvariantUse (RStructGet _ structVar _ _) = structVar == RCLoc p
    existsInvariantUse (RForce _ _ v _) = v == RCLoc p
    existsInvariantUse (RStructSet _ structVar _ value _) =
        structVar == RCLoc p || value == RCLoc p
    existsInvariantUse (RFill _ cell field value _) = cell == RCLoc p || field == RCLoc p || value == RCLoc p
    existsInvariantUse (RCmpCase _ _ args _ t f) =
        any (== RCLoc p) (toList args) || existsInvariantUse t || existsInvariantUse f
    existsInvariantUse (RConCase _ sc alts mDef) =
        sc == RCLoc p || any (\(MkRConAlt _ _ _ _ body) => existsInvariantUse body) alts || maybe False existsInvariantUse mDef
    existsInvariantUse (RConstCase _ sc alts mDef) =
        sc == RCLoc p || any (\(MkRConstAlt _ body) => existsInvariantUse body) alts || maybe False existsInvariantUse mDef
    existsInvariantUse (RDup _ v _ body) =
        v == p || existsInvariantUse body
    existsInvariantUse (RDrop _ vars body) =
        any (== p) vars || existsInvariantUse body
    existsInvariantUse (RFree _ v body) =
        v == p || existsInvariantUse body
    existsInvariantUse (RReleaseReuse _ v body) =
        v == p || existsInvariantUse body
    existsInvariantUse (RReuseOffer _ sc dupOnShared dropOnUnique body) =
        sc == p || any (== p) dupOnShared || any (== p) dropOnUnique || existsInvariantUse body
    existsInvariantUse (RLoop _ _ initial prologueDrop body) =
        any (== RCLoc p) initial || any (== p) prologueDrop || existsInvariantUse body
    existsInvariantUse (RLoopContinue _ args postDrop) =
        any (== RCLoc p) args || any (== p) postDrop
    existsInvariantUse _ = False

----------------------------------------------------------------------
-- The shapes: one node of each kind of `RCExp`, and a few nested

l : Int -> RCLocal
l i = RCLoc (MkLocalId i)

i : Int -> LocalId
i = MkLocalId

f : Name
f = UN (Basic "f")

leaf : RCExp
leaf = RPrimVal EmptyFC (I 0)

field : StructField
field = MkStructField "S" [("x", CFInt)] "x" CFInt Here

-- n lets, each using the one before, and a use of an outer local at the end.
chain : Nat -> RCExp
chain Z = RAppName EmptyFC Nothing f [l 1000, l 1]
chain (S k) = RLet EmptyFC (i (cast (S k) + 1)) RBoxed (RAppName EmptyFC Nothing f [l (cast k + 1), l 2000]) (chain k)

-- Every kind of node, with locals of its own (10, 11, ... per node).
corpus : List (String, RCExp)
corpus =
  [ ("RV", RV EmptyFC (l 10))
  , ("RAppName", RAppName EmptyFC Nothing f [l 10, l 11])
  , ("RAppNameRep", RAppNameRep EmptyFC f [RBoxed, RBoxed] RBoxed [i 12] [l 10, l 11])
  , ("RAppFFIInline", RAppFFIInline EmptyFC ["C"] [CFInt] CFInt [i 12] [l 10, l 11])
  , ("RUnderApp", RUnderApp EmptyFC f 1 [l 10, l 11])
  , ("RApp", RApp EmptyFC Nothing (l 10) (l 11 ::: [l 12]))
  , ("RLet", RLet EmptyFC (i 10) RBoxed (RV EmptyFC (l 11)) (RV EmptyFC (l 12)))
  , ("RCon", RCon EmptyFC f DATACON (Just 0) [l 10, l 11] (Just (l 12)))
  , ("RCon, no reuse", RCon EmptyFC f DATACON (Just 0) [l 10, l 11] Nothing)
  , ("RRetPack", RRetPack EmptyFC f 0 [l 10, l 11])
  , ("RStackCon", RStackCon EmptyFC f DATACON 0 [l 10, l 11])
  , ("ROp", ROp EmptyFC Nothing (Neg IntType) [l 10] [i 11])
  , ("RExtPrim", RExtPrim EmptyFC Nothing f [l 10, l 11] [i 12])
  , ("RStructGet", RStructGet EmptyFC (l 10) field [i 11])
  , ("RStructSet", RStructSet EmptyFC (l 10) field (l 11) [i 12])
  , ("RFill", RFill EmptyFC (l 10) (l 11) (l 12) [i 13])
  , ("RFill, constant index", RFill EmptyFC (l 10) (RCConst (I 0)) (l 12) [i 13])
  , ("RCmpCase", RCmpCase EmptyFC (Element (LT IntType) IsLT) [l 10, l 11] [i 12] (RV EmptyFC (l 13)) (RV EmptyFC (l 14)))
  , ("RConCase", RConCase EmptyFC (l 10) [MkRConAlt f DATACON (Just 0) [i 11, i 12] (RV EmptyFC (l 13))] (Just (RV EmptyFC (l 14))))
  , ("RConstCase", RConstCase EmptyFC (l 10) [MkRConstAlt (I 0) (RV EmptyFC (l 11))] (Just (RV EmptyFC (l 12))))
  , ("RPrimVal", leaf)
  , ("RErased", RErased EmptyFC)
  , ("RCrash", RCrash EmptyFC "x")
  , ("RDup", RDup EmptyFC (i 10) 1 (RV EmptyFC (l 11)))
  , ("RDrop", RDrop EmptyFC [i 10, i 11] (RV EmptyFC (l 12)))
  , ("RFree", RFree EmptyFC (i 10) (RV EmptyFC (l 11)))
  , ("RReleaseReuse", RReleaseReuse EmptyFC (i 10) (RV EmptyFC (l 11)))
  , ("RLoop", RLoop EmptyFC [(i 10, RBoxed)] [l 11] [i 12] (RV EmptyFC (l 13)))
  , ("RLoopContinue", RLoopContinue EmptyFC [l 10] [i 11])
  , ("RReuseOffer", RReuseOffer EmptyFC (i 10) [i 11] [i 12] (RV EmptyFC (l 13)))
  , ("RMemoize", RMemoize EmptyFC f RBoxed (RV EmptyFC (l 10)))
  , ("RDelay", RDelay EmptyFC LLazy f [l 10, l 11])
  , ("RForce", RForce EmptyFC LLazy (l 10) [i 11])
  , ("RJoin", RJoin EmptyFC 0 [(i 10, RBoxed)] (RJump EmptyFC 0 [l 11]) (RV EmptyFC (l 12)))
  , ("RJump", RJump EmptyFC 0 [l 10, l 11])
  , ("a let hides its variable from its body", RLet EmptyFC (i 10) RBoxed (RV EmptyFC (l 11)) (RV EmptyFC (l 10)))
  , ("a let does not hide its variable from its value", RLet EmptyFC (i 10) RBoxed (RV EmptyFC (l 10)) (RV EmptyFC (l 11)))
  , ("an alt hides its fields from itself, not from the default",
       RConCase EmptyFC (l 10) [MkRConAlt f DATACON (Just 0) [i 11] (RV EmptyFC (l 11))] (Just (RV EmptyFC (l 11))))
  , ("an alt hides only its own fields",
       RConCase EmptyFC (l 10)
                [ MkRConAlt f DATACON (Just 0) [i 11] (RV EmptyFC (l 11))
                , MkRConAlt f DATACON (Just 1) [i 12] (RV EmptyFC (l 11)) ] Nothing)
  , ("a case in the value of a let, a use after it", RLet EmptyFC (i 10) RBoxed (RConstCase EmptyFC (l 11) [MkRConstAlt (I 0) (RV EmptyFC (l 12))] Nothing) (RAppName EmptyFC Nothing f [l 10, l 12, l 13]))
  , ("dup, drop and offer around a read", RDup EmptyFC (i 10) 2 (RDrop EmptyFC [i 11] (RReuseOffer EmptyFC (i 12) [i 13] [i 14] (RAppName EmptyFC Nothing f [l 10, l 10]))))
  , ("a chain of lets", chain 60)
  , ("RLoop whose body reads its parameter", RLoop EmptyFC [(i 10, RBoxed)] [l 11] [i 12] (RV EmptyFC (l 10)))
  , ("RLoop whose initial value is an outer local of the parameter's id", RLoop EmptyFC [(i 10, RBoxed)] [l 10] [] (RV EmptyFC (l 10)))
  , ("RJoin whose body reads its parameter", RJoin EmptyFC 0 [(i 10, RBoxed)] (RJump EmptyFC 0 [l 11]) (RV EmptyFC (l 10)))
  , ("a case of two alts and a default", RConCase EmptyFC (l 10)
        [ MkRConAlt f DATACON (Just 0) [i 11] (RV EmptyFC (l 11))
        , MkRConAlt f DATACON (Just 1) [i 12] (RV EmptyFC (l 12)) ] (Just (RV EmptyFC (l 13))))
  , ("RMemoize around a drop",
 RMemoize EmptyFC f RBoxed (RDrop EmptyFC [i 10] (RV EmptyFC (l 11))))
  , ("a node with an RCNull, an RCErased and an RCWorld operand", RAppName EmptyFC Nothing f [RCNull, RCErased, RCWorld, l 10])
  ]

-- The nodes that exist only after RC annotation, Loop and DualABI: the old walks did not look at their
-- operands (or, for `RLoop` and `RJoin`, inside them); the new ones do.
laterNodes : List String
laterNodes =
  [ "RAppNameRep", "RAppFFIInline", "RLoop", "RLoopContinue", "RJoin", "RJump"
  , "RLoop whose body reads its parameter"
  , "RLoop whose initial value is an outer local of the parameter's id"
  , "RJoin whose body reads its parameter" ]

agrees : RCExp -> Bool
agrees e = oldDirectReads e == directReads e
           && Data.SortedSet.toList (oldMentionedAcc empty e) == Data.SortedSet.toList (mentionedLocals e)
           && Data.SortedSet.toList (oldFree e) == Data.SortedSet.toList (freeLocalsR e)
           && all (\n => oldMentions (l n) e == mentionsLocal (l n) e && oldCount (l n) e == countUsesR (l n) e) ([0 .. 20] ++ [1000, 2000])

||| `e` as the dump prints it (`RCExp` has no `Eq`): every constructor, its names, `Rep`s, tags and locals, in
||| order. Two expressions with the same fingerprint are the same up to the `FC`s.
fingerprint : RCExp -> String
fingerprint e = prettyProgram empty [(UN (Basic "f"), MkRCFun [] RBoxed False e)]

ids : List Int
ids = [10, 11, 12, 13, 14]

-- Whether the node's own `postDrop` lists, taken away, are exactly the `PostDrop` entries `nodeRefs` lists.
postDropsMatch : RCExp -> Bool
postDropsMatch e =
    map snd (filter (\(k, _) => not (isPostDrop k)) (nodeRefs e)) == map snd (nodeRefs (mapPostDrops (const []) e))
    && all (\(k, _) => not (isPostDrop k)) (nodeRefs (mapPostDrops (const []) e))
    && (not (any (\(k, _) => isPostDrop k) (nodeRefs e)) || mapPostDropsChanges e)
  where
    isPostDrop : RefKind -> Bool
    isPostDrop PostDrop = True
    isPostDrop _ = False
    mapPostDropsChanges : RCExp -> Bool
    mapPostDropsChanges x = length (nodeRefs (mapPostDrops (const []) x)) < length (nodeRefs x)

export
checkRefs : IO ()
checkRefs = do
  putStrLn ("-- nodeRefs: the walks as they were, on " ++ show (length corpus) ++ " shapes")
  traverse_ (\(n, e) => putStrLn (n ++ ": " ++ (if agrees e then "same"
                                                  else if elem n laterNodes then "differs (a later node, expected)"
                                                  else "DIFFERENT"))) corpus
  putStrLn "-- mapPostDrops names exactly the PostDrop entries of nodeRefs"
  putStrLn (if all (postDropsMatch . snd) corpus then "agree on every shape" else "DIFFERENT on: " ++ joinBy ", " (map fst (filter (not . postDropsMatch . snd) corpus)))
  putStrLn "-- namedAnywhere is contains l (mentionedLocals e)"
  putStrLn (if all (\(_, e) => all (\n => namedAnywhere (l n) e == contains (l n) (mentionedLocals e)) ([0 .. 20] ++ [1000, 2000])) corpus then "agree on every shape" else "DIFFERENT")
  putStrLn "-- stripOwnership (ids 10..14 one at a time), dropOwnership, usesInvariant: old against new"
  traverse_ (\(n, e) =>
      let strip = all (\i => fingerprint (oldStrip (fromList [MkLocalId i]) e) == fingerprint (stripOwnership (fromList [MkLocalId i]) e)) ids
          dropO = all (\i => fingerprint (oldDrop (MkLocalId i) e) == fingerprint (stripOwnershipWith True (fromList [MkLocalId i]) e)) ids
          uses = foldl (\w, i => let o = oldUses (MkLocalId i) e
                                     nw = namedAnywhere (l i) e
                                 in if o && not nw then "LESS" else if w == "LESS" then w else if o /= nw then "more" else w) "same" ids
      in putStrLn (n ++ ": strip " ++ (if strip then "same" else "differs") ++ ", drop " ++ (if dropO then "same" else "DIFFERENT") ++ ", uses " ++ uses)) corpus
  putStrLn "-- usedLocals: every local mentionsLocal finds is in it; with no binder in the expression it is freeLocalsR"
  let usedBad = filter (\(_, e) =>
                          not (all (\n => not (mentionsLocal (l n) e) || contains (l n) (usedLocals e)) ([0 .. 20] ++ [1000, 2000]))
                          || (not (anyBinder e) && Data.SortedSet.toList (usedLocals e) /= Data.SortedSet.toList (freeLocalsR e))) corpus
  putStrLn (if null usedBad then "agree on every shape" else "DIFFERENT on: " ++ joinBy ", " (map fst usedBad))
  putStrLn "-- children, childScopes, withChildren and mapChildren agree"
  let treeBad = filter (\(_, e) => fingerprint (withChildren e (children e)) /= fingerprint e
                                   || fingerprint (mapChildren id e) /= fingerprint e
                                   || map (fingerprint . snd) (childScopes e) /= map fingerprint (children e)) corpus
  putStrLn (if null treeBad then "agree on every shape" else "DIFFERENT on: " ++ joinBy ", " (map fst treeBad))
  putStrLn "-- what the walks say of the nodes that exist after RC annotation (the old walks said nothing)"
  traverse_ (\(n, k, wanted) =>
      case lookup n corpus of
           Nothing => putStrLn (n ++ ": no such shape")
           Just e => let seen = (contains (l k) (freeLocalsR e), mentionsLocal (l k) e, countUsesR (l k) e > 0)
                     in putStrLn (n ++ ", local " ++ show k ++ ": " ++ (if seen == wanted then "as expected" else "WRONG " ++ show seen)))
    expectations
 where
  -- (shape, local, (in freeLocalsR, mentionsLocal, countUsesR > 0)): an operand is seen by all three; a
  -- loop's or join's parameter is hidden in its body by the first two (`countUsesR` looks at no binder).
  expectations : List (String, Int, (Bool, Bool, Bool))
  expectations =
    [ ("RAppNameRep", 10, (True, True, True)), ("RAppNameRep", 12, (False, False, False))
    , ("RAppFFIInline", 10, (True, True, True))
    , ("RLoopContinue", 10, (True, True, True))
    , ("RJump", 10, (True, True, True))
    , ("RLoop", 11, (True, True, True))
    , ("RLoop whose body reads its parameter", 11, (True, True, True))
    , ("RLoop whose body reads its parameter", 10, (False, False, True))
    , ("RLoop whose initial value is an outer local of the parameter's id", 10, (True, True, True))
    , ("RJoin", 11, (True, True, True))
    , ("RJoin whose body reads its parameter", 11, (True, True, True))
    , ("RJoin whose body reads its parameter", 10, (False, False, True))
    ]
  anyBinder : RCExp -> Bool
  anyBinder e = any (\(bs, c) => not (null bs) || anyBinder c) (childScopes e)
