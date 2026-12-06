||| The last stage of `DualABI`: a worker's `NULL`-typed parameters (the world,
||| an erased value) go from its signature and from every call to it, and a
||| wrapper's world becomes native (`rc2/doc/null-params.md`, "Out of the
||| worker's signature"). Runs once every worker and every call to one is in
||| place, so it imports `DualABI` for the worker table and the call-site
||| rewrite.
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Compiler.RC2.DropNullParams

import Compiler.RC2.RCExp
import Compiler.RC2.Types
import Compiler.RC2.Rewrite
import Compiler.RC2.NullParams
import Compiler.RC2.DualABI
import Compiler.RC2.Emit.Util
import Compiler.RC2.WorkerName

import Core.TT

import Data.List
import Data.Maybe
import Data.SortedMap
import Data.SortedSet

%default covering

||| The type of a `Rep` that is always C `NULL`: the world or an erased value.
nullTyOf : Rep -> Maybe NativeTy
nullTyOf (RNative ty) = toMaybe (nullTy ty) ty
nullTyOf (RInlineNative ty) = toMaybe (nullTy ty) ty
nullTyOf _ = Nothing

||| A `Rep` that is always C `NULL`: the world or an erased value.
nullRep : Rep -> Bool
nullRep = isJust . nullTyOf

||| A generated wrapper forwards all its formals in order in one eager worker
||| call. A boxed argument at a NULL position therefore owns nothing on entry.
||| A caller that dispatches or releases the value on another path keeps its
||| original ownership. Its executed calls are handled locally by `dropNullArgs`.
total
nullHeldParams : List (LocalId, Rep) -> RCExp -> List (LocalId, NativeTy)
nullHeldParams formals (RAppNameRep _ n reps _ _ actuals) =
    if isWorkerName n && traverse idOf actuals == Just (map fst formals)
       then mapMaybe (\case
                         ((p, RBoxed), r) => map (p,) (nullTyOf r)
                         _ => Nothing) (zip formals reps)
       else []
nullHeldParams _ _ = []

||| Every call to a worker without the arguments at a `NULL`-typed position.
||| The positions are read off the call's own `argReps`, a copy of the
||| worker's parameter `Rep`s, so caller and callee agree without either
||| looking at the other (also across modules compiled apart).
|||
||| A boxed local passed there was handed over to the worker (which owns it
||| and, its parameter being `NULL`, never drops it), unless the call's
||| `postDrop` releases it. Once it is not passed, the caller still owns it, so
||| it joins the `postDrop`, once per occurrence handed over. A native local
||| (`natives`) owns nothing.
dropNullArgs : SortedSet LocalId -> RCExp -> RCExp
dropNullArgs natives e =
    case mapChildren (dropNullArgs natives) e of
         e'@(RAppNameRep fc n argReps retRep postDrop args) =>
             if not (isWorkerName n) || not (any nullRep argReps)
                then e'
                else let pairs = zip argReps args
                         kept = filter (not . nullRep . fst) pairs
                         handed = concatMap (handedOver postDrop pairs) (nub (mapMaybe (boxedVar . snd) (filter (nullRep . fst) pairs)))
                     in RAppNameRep fc n (map fst kept) retRep (postDrop ++ handed) (map snd kept)
                                    {sameLen = trans (lengthMap kept) (sym (lengthMap kept))}
         e' => e'
  where
    boxedVar : RCLocal -> Maybe LocalId
    boxedVar (RCLoc v) = if contains v natives then Nothing else Just v
    boxedVar _ = Nothing

    count : LocalId -> List LocalId -> Nat
    count v = length . filter (== v)

    -- `v` at the `NULL` positions, less the `postDrop` entries the call has
    -- for it beyond those of the other native positions (`postDropFor` lists
    -- a boxed local read natively once per such position).
    handedOver : List LocalId -> List (Rep, RCLocal) -> LocalId -> List LocalId
    handedOver pd pairs v =
        let atNull = count v (mapMaybe (\(r, a) => if nullRep r then boxedVar a else Nothing) pairs)
            atNative = count v (mapMaybe (\(r, a) => if anyNative r && not (nullRep r) then boxedVar a else Nothing) pairs)
            released = minus (count v pd) atNative
        in replicate (minus atNull released) v

||| `e` without the arguments at the positions `keep` says no to in each
||| `continue` of the loop `e` is the body of; a nested loop's are its own.
continuesKeeping : List Bool -> RCExp -> RCExp
continuesKeeping keep e =
    case e of
         RLoopContinue fc args pd => RLoopContinue fc (map snd (filter fst (zip keep args))) pd
         RLoop {} => e
         _ => mapChildren (continuesKeeping keep) e

||| Every loop without its `NULL`-typed slots. Every read of such a slot is a
||| constant already (`nullReads`), so it only passes `NULL` round from each
||| `continue` to the next: a C variable assigned each time and read by
||| nobody. A slot still read in the loop (passed on in another slot, say)
||| stays. A loop left with no slot is a label and a jump, which is all a loop
||| whose state lives in the world (an `IORef`, a file) is.
dropNullSlots : RCExp -> RCExp
dropNullSlots e =
    case mapChildren dropNullSlots e of
         e'@(RLoop fc ps initial pd body) =>
             let keep = settle (map (\(_, r) => not (nullRep r)) ps) body ps
             in if all id keep then e'
                   else let pairs = map snd (filter fst (zip keep (zip ps initial)))
                        in RLoop fc (map fst pairs) (map snd pairs) pd (continuesKeeping keep body)
                                 {sameLen = trans (lengthMap pairs) (sym (lengthMap pairs))}
         e' => e'
  where
    -- Keep again a slot still read once the others are gone.
    settle : List Bool -> RCExp -> List (LocalId, Rep) -> List Bool
    settle keep body ps =
        let used = mentionedLocals (continuesKeeping keep body)
            keep' = zipWith (\k, (p, _) => k || contains (RCLoc p) used) keep ps
        in if keep' == keep then keep else settle keep' body ps

||| The workers without their `NULL`-typed parameters, and every call to one
||| without the arguments in those places (`rc2/doc/null-params.md`, "Out of
||| the worker's signature"). A worker's body reads those parameters as
||| constants already (`nullReads`), and a loop slot that carries one under the
||| same id goes too (`dropNullSlots`).
|||
||| A function that is not a worker keeps its arity (a closure or `ArityRaise`
||| sees it), but a boxed parameter of it that only ever holds `NULL`
||| (`nullHeldParams`: a wrapper's world, mostly) becomes native: it owns
||| nothing, so it needs no drop where it is no longer handed to the worker.
||| A call to such a function that is not in tail position passes the native
||| argument as such (`applyCallSiteRewriteBody`, as for a worker), and so does a
||| direct tail call `LeafTail` makes later; a tail call that builds a closure
||| passes every argument as a boxed pointer (the same bits, `NULL`).
export
applyDropNullParams : (roots : List Name) -> List (Name, RCDef) -> List (Name, RCDef)
applyDropNullParams roots defs =
    let rootSet : SortedSet Name := fromList roots
        held : SortedMap Name (List (LocalId, NativeTy)) := fromList (mapMaybe (heldIn rootSet) defs)
        table : WorkerTable := fromList (mapMaybe (\(n, d) => case (d, lookup n held) of
                                                                   (MkRCFun args ret _ _, Just ps) =>
                                                                       Just (n, MkWorkerInfo n (map snd (retype ps args)) ret OrdinaryWorker)
                                                                   _ => Nothing) defs)
    in map (dropIn held table) defs
  where
    retype : List (LocalId, NativeTy) -> List (LocalId, Rep) -> List (LocalId, Rep)
    retype ps = map (\(p, r) => maybe (p, r) (\ty => (p, RNative ty)) (lookup p ps))

    heldIn : SortedSet Name -> (Name, RCDef) -> Maybe (Name, List (LocalId, NativeTy))
    heldIn rootSet (n, MkRCFun args _ False body) =
        if isWorkerName n || isMutualLoopMerged n || contains n rootSet || length args > MaxExtractFunArgs
           then Nothing
           else case nullHeldParams args body of
                     [] => Nothing
                     ps => Just (n, ps)
    heldIn _ _ = Nothing

    rewriteCalls : WorkerTable -> SortedMap LocalId Rep -> RCExp -> RCExp
    rewriteCalls table reps body = if null table then body else applyCallSiteRewriteBody table reps Nothing True body

    finish : List (LocalId, Rep) -> RCExp -> RCExp
    finish args body = dropNullSlots (dropNullArgs (nativeBoundLocals args body) body)

    dropIn : SortedMap Name (List (LocalId, NativeTy)) -> WorkerTable -> (Name, RCDef) -> (Name, RCDef)
    dropIn held table (n, MkRCFun args retRep isWorker body) =
        let ps = fromMaybe [] (lookup n held)
            args1 = retype ps args
            body1 = if null ps then body else stripOwnership (fromList (map fst ps)) body
            body2 = rewriteCalls table (fromList args1) body1
            args2 = if isWorker && isWorkerName n then filter (not . nullRep . snd) args1 else args1
        in (n, MkRCFun args2 retRep isWorker (finish args1 body2))
    dropIn _ table (n, MkRCError body) = (n, MkRCError (finish [] (rewriteCalls table empty body)))
    dropIn _ _ nd = nd
