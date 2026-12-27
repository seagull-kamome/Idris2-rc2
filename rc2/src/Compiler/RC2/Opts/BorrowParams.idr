||| A worker that only reads its Boxed arguments and returns a native value
||| takes them borrowed (`RBorrowed`): its body has no `dup`, `drop` or reuse
||| test left, and a caller that owned an argument drops it after the call.
||| See `rc2/doc/borrow-params.md`. Disable with `--directive noborrowparams`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.BorrowParams

import Compiler.RC2.Emit.Util
import Compiler.RC2.Opts.DeadVars
import Compiler.RC2.RCExp
import Compiler.RC2.Util
import Compiler.RC2.WorkerName

import Core.FC
import Core.TT

import Data.List
import Data.Maybe
import Data.SortedMap
import Data.SortedSet
import Data.Vect
import Decidable.Equality

%default covering

||| The `Rep` of each local in scope; one without an entry is Boxed.
Reps : Type
Reps = SortedMap LocalId Rep

bindReps : List (LocalId, Rep) -> Reps -> Reps
bindReps ps reps = foldl (\m, (i, r) => insert i r m) reps ps

||| `reps` with the fields an alternative reads natively out of a struct.
bindFields : Reps -> RCLocal -> RConAlt -> Reps
bindFields reps sc (MkRConAlt _ _ tag args _) = case (localRepIn reps sc, tag) of
    (RRet _ layout, Just t) =>
        bindReps (mapMaybe (\(k, a) => (\ty => (a, RNative (TPrim ty))) <$> retFieldType layout t k)
                           (zip [0 .. length args] args)) reps
    _ => reps

isNative : Rep -> Bool
isNative (RNative _) = True
isNative (RInlineNative _) = True
isNative _ = False

||| Whether reading `a` as an `IDRIS2RC2_Value *` makes no new cell, which a
||| callee that only borrows it would leave to nobody.
borrowable : Reps -> RCLocal -> Bool
borrowable reps a@(RCLoc _) = isBoxed (localRepIn reps a)
borrowable _ a = safeConst a

||| The workers `e` hands one of its Boxed values to, or `Nothing` when it does
||| more than read them. `boxed`: whether the value of `e` is itself Boxed; then
||| it can only be one that was borrowed already. `slots`: what a `continue` in
||| `e` assigns to.
readOnlyCalls : Reps -> (boxed : Bool) -> (slots : List Rep) -> RCExp -> Maybe (List Name)
readOnlyCalls reps boxed slots e = case e of
    RV _ a => toMaybe (not boxed || borrowable reps a) []
    RPrimVal _ c => toMaybe (not boxed || safeConst (RCConst c)) []
    RCrash _ _ => Just []
    ROp _ Nothing f _ _ => toMaybe (not (boxed || isReuseConsumingOp f)) []
    RAppNameRep _ n argReps retRep _ args =>
        let boxedArgs = map snd (filter (isBoxed . fst) (zip argReps args))
        in if boxed || not (isNative retRep && all (borrowable reps) boxedArgs) then Nothing
              else Just (if null boxedArgs then [] else [n])
    RCmpCase _ _ _ _ t f => [| tail t ++ tail f |]
    RConCase _ sc alts mDef =>
        [| (concat <$> traverse (\alt@(MkRConAlt _ _ _ _ b) => readOnlyCalls (bindFields reps sc alt) boxed slots b) alts)
             ++ maybe (Just []) tail mDef |]
    RConstCase _ _ alts mDef => concat <$> traverse tail (map (\(MkRConstAlt _ b) => b) alts ++ toList mDef)
    RDup _ _ _ k => tail k
    RDrop _ _ k => tail k
    RReleaseReuse _ _ k => tail k
    RReuseOffer _ _ _ _ k => tail k
    RLet _ x rep value body => do
        guard (isBoxed rep || isNative rep)
        [| readOnlyCalls reps (isBoxed rep) [] value ++ readOnlyCalls (insert x rep reps) boxed slots body |]
    RLoop _ ps initial _ k => do
        guard (all fits (zip (map snd ps) initial))
        readOnlyCalls (bindReps ps reps) boxed (map snd ps) k
    RLoopContinue _ args _ => toMaybe (all fits (zip slots args)) []
    _ => Nothing
  where
    tail : RCExp -> Maybe (List Name)
    tail = readOnlyCalls reps boxed slots

    fits : (Rep, RCLocal) -> Bool
    fits (r, a) = isNative r || (isBoxed r && borrowable reps a)

||| The read-only workers: the greatest set in which each one hands its Boxed
||| values only to others of the set.
readOnlyWorkers : List (Name, RCDef) -> SortedSet Name
readOnlyWorkers defs = shrink (SortedMap.fromList (mapMaybe candidate defs))
  where
    candidate : (Name, RCDef) -> Maybe (Name, List Name)
    candidate (n@(MN _ _), MkRCFun args retRep True body) =
        if isNative retRep && any (isBoxed . snd) args
           then (n,) <$> readOnlyCalls (SortedMap.fromList args) False [] body
           else Nothing
    candidate _ = Nothing

    shrink : SortedMap Name (List Name) -> SortedSet Name
    shrink cands =
        let kept = SortedMap.fromList (filter (all (\g => isJust (lookup g cands)) . snd) (SortedMap.toList cands))
        in if length (SortedMap.toList kept) == length (SortedMap.toList cands)
              then SortedSet.fromList (keys cands)
              else shrink kept

||| The functions something calls directly: the others are only reached through
||| their Boxed entry, where a borrowed twin would only add a call.
directlyCalled : List (Name, RCDef) -> SortedSet Name
directlyCalled = foldl (\acc, (_, d) => case d of
                                             MkRCFun _ _ _ body => go acc body
                                             _ => acc) empty
  where
    go : SortedSet Name -> RCExp -> SortedSet Name
    go acc e = foldl go (case e of
                              RAppNameRep _ n _ _ _ _ => insert n acc
                              _ => acc) (children e)

borrowedRep : Rep -> Rep
borrowedRep RBoxed = RBorrowed
borrowedRep r = r

||| The call to the borrowed twin of `n`, when it has one: it drops what the
||| caller handed over. `Nothing` too when an argument would be boxed for the
||| call alone.
borrowedCall : SortedMap Name Name -> Reps -> FC -> Name -> List Rep -> Rep -> List LocalId -> List RCLocal -> Maybe RCExp
borrowedCall twins reps fc n argReps retRep postDrop args = do
    twin <- lookup n twins
    let boxedArgs = map snd (filter (isBoxed . fst) (zip argReps args))
    guard (all (borrowable reps) boxedArgs)
    repCall fc twin (map borrowedRep argReps) retRep (postDrop ++ mapMaybe idOf boxedArgs) args

||| `e` with its calls sent to the borrowed twins.
callTwins : SortedMap Name Name -> Reps -> RCExp -> RCExp
callTwins twins reps e@(RAppNameRep fc n argReps retRep postDrop args) =
    fromMaybe e (borrowedCall twins reps fc n argReps retRep postDrop args)
callTwins twins reps (RLet fc x rep value body) =
    RLet fc x rep (callTwins twins reps value) (callTwins twins (insert x rep reps) body)
callTwins twins reps (RLoop {sameLen} fc ps initial pd k) =
    RLoop fc ps initial pd (callTwins twins (bindReps ps reps) k)
callTwins twins reps (RConCase {ne} fc sc alts mDef) =
    RConCase {ne = nonEmptyMap ne} fc sc
             (map (\alt@(MkRConAlt n ci t as b) => MkRConAlt n ci t as (callTwins twins (bindFields reps sc alt) b)) alts)
             (map (callTwins twins reps) mDef)
callTwins twins reps e = mapChildren (callTwins twins reps) e

||| The body of a read-only worker, its calls already sent to the twins, with
||| every Boxed local borrowed: nothing in it owns a reference.
borrowBody : RCExp -> RCExp
borrowBody (RDup _ _ _ k) = borrowBody k
borrowBody (RDrop _ _ k) = borrowBody k
borrowBody (RReleaseReuse _ _ k) = borrowBody k
borrowBody (RReuseOffer _ _ _ _ k) = borrowBody k
borrowBody (RLet fc x rep value body) = RLet fc x (borrowedRep rep) (borrowBody value) (borrowBody body)
borrowBody (RLoop {sameLen} fc ps initial _ k) = mapLoop fc ps initial (mapSnd borrowedRep) id [] (borrowBody k)
borrowBody e = mapChildren borrowBody (mapPostDrops (const []) e)

||| Gives every read-only worker that is called directly a borrowed twin, which
||| takes over its body and its direct calls. The worker stays, for its Boxed
||| entry and for a call the twin cannot take.
export
applyBorrowParams : List (Name, RCDef) -> List (Name, RCDef)
applyBorrowParams defs =
    let called = directlyCalled defs
        twins : SortedMap Name Name :=
            SortedMap.fromList (mapMaybe (\n => if contains n called then (n,) <$> twinOf n else Nothing)
                                         (Prelude.toList (readOnlyWorkers defs)))
    in concatMapLinear (convert twins) defs
  where
    twinOf : Name -> Maybe Name
    twinOf (MN s i) = Just (MN (s ++ borrowedSuffix) i)
    twinOf _ = Nothing

    convert : SortedMap Name Name -> (Name, RCDef) -> List (Name, RCDef)
    convert twins (n, MkRCFun args retRep w body) =
        let body' = callTwins twins (SortedMap.fromList args) body
            owned = mapMaybe (\(i, r) => toMaybe (isBoxed r) i) args
            split : Maybe (List (Name, RCDef)) := do
                twin <- lookup n twins
                entry <- repCall emptyFC twin (map (borrowedRep . snd) args) retRep owned (map (RCLoc . fst) args)
                pure [(twin, MkRCFun (map (mapSnd borrowedRep) args) retRep w (borrowBody body')),
                      (n, MkRCFun args retRep w entry)]
        in fromMaybe [(n, MkRCFun args retRep w body')] split
    convert _ d = [d]
