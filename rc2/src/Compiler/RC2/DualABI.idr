||| Dual calling convention: promotes eligible function parameters/
||| return values to native (unboxed) representations across an
||| *ordinary* call boundary, not just a self-tail-call loop's own
||| `goto` (`Compiler.RC2.Loop`). Both eligibility analyses are purely
||| local to one function's own body -- see `rc2/doc/dual-abi.md`'s "Why
||| no whole-program fixed point is needed" -- except the Bool return
||| (`boolReturnPlan`), a fixpoint over tail calls ("Bool return").
|||
||| Tail-position calls to an ordinary worker are a deliberate,
||| permanent scope boundary (unbounded C-stack-growth risk if
||| rewritten -- see the doc's "Scope: non-tail-position calls only,
||| permanently" under "Stage 4"); a tail call to an FFI worker is the
||| one exception (see the doc's "Stage 4b"), handled in
||| `applyCallSiteRewriteBody`'s own tail-position clause below.
|||
||| See `rc2/doc/dual-abi.md` for the full design and the
||| `Compiler.RC2.MutualLoop`-merged-function exclusion Stage 3 needs
||| (that doc's "A finding that changed Stage 3's own plan").
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Compiler.RC2.DualABI

import Compiler.RC2.RCExp
import Compiler.RC2.Types
import Compiler.RC2.CalleeTable
import Compiler.RC2.NativeUse
import Compiler.RC2.Rewrite
import Compiler.RC2.NullParams
import Compiler.RC2.MutualLoop
import Compiler.RC2.Emit.Util
import Compiler.RC2.ForeignSpec
import Compiler.RC2.Util
import Compiler.RC2.WorkerName

import Core.CompileExpr
import Core.Context.Log

import Data.SortedMap
import Data.SortedSet
import Data.String
import Data.Vect

%default covering

||| Find every `RLoop` reachable through a prefix of ordinary `RLet`s,
||| genuinely *nested* one inside another's own body -- `applyLoop`'s
||| own loop-invariant-parameter elision wraps an `RLoop` in exactly
||| this shape (`doc/loop-conversion.md`'s "Loop-invariant parameter
||| elision") -- collecting every id bound along the way, plus every
||| nested loop's own `loopParams` too (`Compiler.RC2.LateInline` can
||| splice a loop-converted callee into a caller's own loop body --
||| rc2/doc/inlining.md's "Known limitation" section). A *sibling*
||| loop elsewhere in the body (not nested inside this one) can't be
||| reached this way regardless -- `RLoop` has no "and then" field of
||| its own to continue past -- `paramEligibility`'s own fallback to
||| `nativeArgTypeBatch` covers that shape instead.
||| `Nothing` if no `RLoop` is reachable at all (the common, non-looping
||| case).
findLoopThroughLets : SortedMap LocalId Rep -> RCExp -> Maybe (SortedMap LocalId Rep, List (LocalId, Rep))
findLoopThroughLets acc (RLet _ var rep _ body) = findLoopThroughLets (insert var rep acc) body
findLoopThroughLets acc (RLoop _ loopParams _ _ body) =
    case findLoopThroughLets acc body of
         Just (innerAcc, innerLoopParams) => Just (innerAcc, loopParams ++ innerLoopParams)
         Nothing => Just (acc, loopParams)
findLoopThroughLets _ _ = Nothing

||| Every top-level parameter's own native eligibility: `Just ty` where
||| `Compiler.RC2.NativeUse`'s `nativeArgType` (or, for an `RLoop`-wrapped
||| body, `loopParams`/its wrapping `RLet`s via `findLoopThroughLets`)
||| finds it eligible, `Nothing` otherwise -- an id lookup rather than a
||| positional `zip`, since loop-invariant-parameter elision can leave
||| `loopParams` a strict subset of the top-level parameters (see
||| `doc/loop-conversion.md`'s "Loop-invariant parameter elision", its
||| own "DualABI interaction"). The `Nothing` branch uses
||| `nativeArgTypeBatch` (one shared walk of `body` for every one of
||| `argIds`, not one walk per id) -- see
||| `Compiler.RC2.CalleeTable.callArgOrOpNativeTy`'s own "Batched, multi-id
||| native-type analysis" section.
export
paramEligibility : Maybe Strict -> List LocalId -> RCExp -> List (LocalId, Maybe PrimType)
paramEligibility strict argIds body =
    case findLoopThroughLets empty body of
         -- The loop slots' types may come from a loop spliced in after `Loop` ran, so they are checked
         -- here; `nativeArgTypeBatch` checks its own (rc2/doc/native-type-inference.md's "Types that
         -- depend on a value").
         Just (letReps, loopParams) =>
             let m = foldl (\mp, (i, r) => insert i r mp) letReps loopParams
                 chosen = SortedMap.fromList (mapMaybe (\p => case lookup p m of
                                                                  Just (RNative ty) => Just (p, ty)
                                                                  Just (RInlineNative ty) => Just (p, ty)
                                                                  _ => Nothing) argIds)
                 ok = consistentNatives strict body chosen
             in map (\p => (p, case lookup p ok of
                                     Just (TPrim ty) => Just ty
                                     _ => Nothing)) argIds
         Nothing => let found = nativeArgTypeBatch strict argIds body
                    in map (\p => (p, lookup p found)) argIds


||| Every genuine (non-`RLoopContinue`) tail-position leaf of `e`, mapped
||| by `leaf` (given `reps`, the natives known so far: threaded through
||| `RLet`/`RLoop` bindings). The walk `tailValueReps` and
||| `boolReturnPlan` share.
export
tailLeaves : (SortedMap LocalId Rep -> RCExp -> a) -> SortedMap LocalId Rep -> RCExp -> List a
tailLeaves leaf reps (RLet _ var rep _ body) = tailLeaves leaf (insert var rep reps) body
tailLeaves leaf reps (RDup _ _ _ cont) = tailLeaves leaf reps cont
tailLeaves leaf reps (RDrop _ _ cont) = tailLeaves leaf reps cont
tailLeaves leaf reps (RFree _ _ cont) = tailLeaves leaf reps cont
tailLeaves leaf reps (RReleaseReuse _ _ cont) = tailLeaves leaf reps cont
tailLeaves leaf reps (RReuseOffer _ _ _ _ cont) = tailLeaves leaf reps cont
tailLeaves leaf reps (RCmpCase _ _ _ _ t f) = tailLeaves leaf reps t ++ tailLeaves leaf reps f
tailLeaves leaf reps (RConCase _ _ alts mDef) =
    concatMap (\(MkRConAlt _ _ _ _ body) => tailLeaves leaf reps body) alts
      ++ maybe [] (tailLeaves leaf reps) mDef
tailLeaves leaf reps (RConstCase _ _ alts mDef) =
    concatMap (\(MkRConstAlt _ body) => tailLeaves leaf reps body) alts
      ++ maybe [] (tailLeaves leaf reps) mDef
tailLeaves leaf reps (RLoop _ loopParams _ _ body) =
    tailLeaves leaf (foldl (\m, (i, r) => insert i r m) reps loopParams) body
tailLeaves _ _ (RLoopContinue _ _ _) = []
-- A crash returns no value, so it says nothing about the type the others share.
tailLeaves _ _ (RCrash _ _) = []
tailLeaves leaf reps e = [leaf reps e]

||| `tailValueReps` over `NativeTy`, and, given `ffiRets` (each usable
||| `%foreign` declaration with a native return: that type and its argument
||| count), also counting a still-bare tail call to one as native: Stage 4
||| rewrites exactly such a saturated call into a worker call with a native
||| return (`applyCallSiteRewriteBody`'s tail-position clause), so a function
||| ending in one can return natively (`doc/native-pointer.md`).
export
tailValueRepsWith : SortedMap Name (NativeTy, Nat) -> SortedMap LocalId Rep -> RCExp -> List (Maybe NativeTy)
tailValueRepsWith ffiRets = tailLeaves leafRep
  where
    leafRep : SortedMap LocalId Rep -> RCExp -> Maybe NativeTy
    leafRep reps (RV _ (RCLoc i)) =
        case lookup i reps of
             Just (RNative ty) => Just ty
             Just (RInlineNative ty) => Just ty
             _ => Nothing
    leafRep _ (RV _ (RCConst c)) = TPrim <$> litRep c
    leafRep _ (ROp _ _ op _ _) = TPrim <$> opResultRep op
    leafRep _ (RPrimVal _ c) = TPrim <$> litRep c
    -- Reachable after Stage 4's call-site rewrite has minted one:
    -- `branchValueNativeType` asks this question post-rewrite, about a branch
    -- arm ending in a worker call whose own result is already native.
    leafRep _ (RAppNameRep _ _ _ retRep _ _) =
        case retRep of
             RNative ty => Just ty
             RInlineNative ty => Just ty
             _ => Nothing
    leafRep _ (RAppName _ _ n args) =
        case lookup n ffiRets of
             Just (ty, k) => if length args == k then Just ty else Nothing
             Nothing => Nothing
    -- RUnderApp, RApp, RCon, RExtPrim, RErased, RStructGet, RStructSet,
    -- any other RV: never a native value regardless of context.
    leafRep _ _ = Nothing

||| Every `Rep` a genuine (non-`RLoopContinue`) tail-position value of
||| `e` would have, given `reps` (natives known so far, seeded from
||| `paramEligibility`, extended through `RLet`/`RLoop` bindings) --
||| `Nothing` for a leaf never native regardless of context (a call,
||| closure, constructor, extprim, erasure), which is what makes
||| the whole return ineligible the moment any exit can't be native.
||| See `doc/dual-abi.md`'s "returnEligibility / tailValueReps".
||| `RLoopContinue` and `RCrash` contribute nothing (no value returned). Exported
||| for `Compiler.RC2.LateInline`'s own reuse (the same "what native
||| type, if any, does every tail-position exit of this body agree on"
||| question, asked there about a spliced-in callee's own tail value
||| instead of a whole function's own return) -- one definition of
||| this analysis, not two kept in sync by hand.
export
tailValueReps : SortedMap LocalId Rep -> RCExp -> List (Maybe PrimType)
tailValueReps reps e = map (\case
                                 Just (TPrim ty) => Just ty
                                 _ => Nothing) (tailValueRepsWith empty reps e)

||| `Just ty` iff `xs` is non-empty and every element is `Just ty` for
||| the *same* `ty` -- the same "consistent single type, else give up"
||| shape `Compiler.RC2.NativeUse`'s own `nativeArgType` uses.
allJustSame : Eq ty => List (Maybe ty) -> Maybe ty
allJustSame [] = Nothing
allJustSame (Just ty :: rest) = if all (== Just ty) rest then Just ty else Nothing
allJustSame (Nothing :: _) = Nothing

||| The function's own return-value eligibility: `Just ty` iff *every*
||| genuine tail-position value is native at the same `ty`, given the
||| already-decided `params` (so a bare tail return of an eligible
||| parameter counts as native too, not just a locally-computed one).
export
returnEligibility : SortedMap Name (NativeTy, Nat) -> List (LocalId, Maybe PrimType) -> RCExp -> Maybe NativeTy
returnEligibility ffiRets params body =
    let seeded = fromList $ mapMaybe (\(p, mty) => map (\ty => (p, RNative (TPrim ty))) mty) params
    in allJustSame (tailValueRepsWith ffiRets seeded body)

||| One line per `MkRCFun` def: `paramEligibility`/`returnEligibility`'s
||| own results, written to `<outfile>.dualabi` by `--directive
||| dumpdualabi` -- Stage 2's own verification tool
||| (`doc/dual-abi.md`'s "Stage 2: eligibility analysis"), nothing in
||| the main pipeline reads it back.
export
describeEligibility : Name -> RCDef -> Maybe String
describeEligibility n (MkRCFun args _ _ body) =
    let argIds = map fst args
        params = paramEligibility Nothing argIds body
        ret = returnEligibility empty params body
    in Just $ show n ++ ": params=" ++
         show (map (\(p, mty) => "\{show p.num}:\{maybe "Boxed" show mty}") params) ++
         " ret=" ++ maybe "Boxed" show ret
describeEligibility _ _ = Nothing

------------------------------------------------------------------------
-- Struct return: eligibility (doc/struct-return.md, step 1).

||| How the original function built one constructor it returns, so the
||| wrapper can build the same cell from the worker's struct.
data ConShape = ||| A constructor of 1 to `maxRetFields` fields, and how many.
                ShapeFields Name ConInfo Nat
              | ||| The original nullary tail itself (`RCon` with no field,
                ||| `RCEmptyCon`, a fieldless `RCConstCon`, or `RCNull`):
                ||| the wrapper returns exactly that value.
                ShapeNullary Name ConInfo RCExp

||| Placeholder constructor name for an `RCNull` tail, which carries
||| none; only ever printed.
nullConName : Name
nullConName = UN (Basic "rc2_null")

||| Two shapes for one tag must agree, or the wrapper can't rebuild it.
sameShape : ConShape -> ConShape -> Bool
sameShape (ShapeFields n _ k) (ShapeFields m _ j) = n == m && k == j
sameShape (ShapeNullary n _ _) (ShapeNullary m _ _) = n == m
sameShape _ _ = False

||| How one tail of a function body ends, as far as returning it by
||| value is concerned. `TailCon`'s `Bool` is False only for `RCNull`.
data RetTail = TailCon Bool Int ConShape | TailCall Name | TailCrash | TailOther
             | ||| A tail that is itself a native `Bits8` Bool (`boolReturnPlan` only;
               ||| `retTails` never builds one): a real producer, carrying no shape.
               TailProducer

||| The widest constructor a struct return carries (`IDRIS2RC2_Ret8`).
maxRetFields : Nat
maxRetFields = 8

||| A constructor tail of `k` (at least one) fields.
fieldsTail : Name -> ConInfo -> Int -> Nat -> RetTail
fieldsTail n ci t k = if k <= maxRetFields then TailCon True t (ShapeFields n ci k) else TailOther

||| Every tail of `body`, through the RC wrappers, branches and loop
||| exits (`RLoopContinue` is not a tail). A constructor tail counts only
||| with a known tag and at most `maxRetFields` fields. `RCNull` is an erased
||| value or one of Nil/Nothing/Z/MkUnit, all tag 0 (`Compiler.RC2.RC`'s
||| `bindOne`): acceptable in a tail, but never evidence on its own that
||| the function returns a constructor.
retTails : RCExp -> List RetTail
retTails (RLoop _ _ _ _ body) = retTails body
retTails (RLoopContinue _ _ _) = []
retTails (RCon fc n ci (Just t) args _) = case args of
    [] => [TailCon True t (ShapeNullary n ci (RCon fc n ci (Just t) [] Nothing))]
    _ => [fieldsTail n ci t (length args)]
retTails e@(RV _ (RCEmptyCon n ci t)) = [TailCon True t (ShapeNullary n ci e)]
retTails e@(RV _ (RCConstCon n ci (Just t) args)) = case args of
    [] => [TailCon True t (ShapeNullary n ci e)]
    _ => [fieldsTail n ci t (length args)]
retTails e@(RV _ RCNull) = [TailCon False 0 (ShapeNullary nullConName DATACON e)]
retTails e@(RV _ RCErased) = [TailCon False 0 (ShapeNullary nullConName DATACON e)]
retTails e@(RV _ RCWorld) = [TailCon False 0 (ShapeNullary nullConName DATACON e)]
retTails (RAppName _ Nothing n _) = [TailCall n]
retTails (RAppNameRep _ n _ _ _ _) = [TailCall n]
retTails (RCrash _ _) = [TailCrash]
-- Past that, a node that passes its value on (`tailChildren`) contributes its
-- arms. Anything else is RMemoize (a CAF: moved, never copied, see
-- doc/caf-memoization.md), a lazy call, closure, apply, FFI, prim, literal
-- or a bare local.
retTails e = maybe [TailOther] (concatMap retTails) (tailChildren e)

isOther : RetTail -> Bool
isOther TailOther = True
isOther _ = False

isRealCon : RetTail -> Bool
isRealCon (TailCon real _ _) = real
isRealCon TailProducer = True
isRealCon _ = False

callees : List RetTail -> List Name
callees = mapMaybe (\t => case t of { TailCall g => Just g; _ => Nothing })

okIn : SortedSet Name -> RetTail -> Bool
okIn el (TailCall g) = contains g el
okIn _ _ = True

tailsOf : SortedMap Name (List RetTail) -> Name -> List RetTail
tailsOf tbl n = fromMaybe [] (lookup n tbl)

||| Every name that tail-calls `g`, for each `g`: what `shrink` and
||| `reach` revisit when `g` leaves or joins their set.
tailCallers : SortedMap Name (List RetTail) -> SortedMap Name (List Name)
tailCallers tbl =
    foldl (\m, (n, ts) => foldl (\m', g => insert g (n :: fromMaybe [] (lookup g m')) m') m (callees ts))
          empty (SortedMap.toList tbl)

||| The largest subset of `el` whose every tail call stays inside it.
||| A worklist: removing a name rechecks only its tail callers.
shrink : SortedMap Name (List RetTail) -> SortedMap Name (List Name) -> SortedSet Name -> SortedSet Name
shrink tbl rev el = go el (Prelude.toList el)
  where
    go : SortedSet Name -> List Name -> SortedSet Name
    go s [] = s
    go s (n :: q) =
        if contains n s && not (all (okIn s) (tailsOf tbl n))
           then go (delete n s) (fromMaybe [] (lookup n rev) ++ q)
           else go s q

||| `ps` plus every name in `el` that tail-calls, directly or through
||| others in `el`, a name in `ps`: a walk up `rev` from `ps`.
reach : SortedMap Name (List Name) -> SortedSet Name -> SortedSet Name -> SortedSet Name
reach rev el ps = go ps (Prelude.toList ps)
  where
    go : SortedSet Name -> List Name -> SortedSet Name
    go s [] = s
    go s (g :: q) =
        let new = filter (\n => contains n el && not (contains n s)) (fromMaybe [] (lookup g rev))
        in go (foldl (flip insert) s new) (new ++ q)

isCycle : Graph -> List Name -> Bool
isCycle g [n] = contains n (fromMaybe empty (lookup n g))
isCycle _ c = length c > 1

edgesOf : SortedMap Name (List RetTail) -> SortedSet Name -> Name -> (Name, SortedSet Name)
edgesOf tbl ps n = (n, fromList (filter (\g => contains g ps) (callees (tailsOf tbl n))))

||| The functions every tail of which is acceptable (no `TailOther`, every
||| tail call inside the set -- a greatest fixpoint), at least one of them
||| a real producer (`isRealCon`) reachable through tail calls, split into
||| (those reaching a producer, those among them in a tail-call cycle).
eligibleParts : SortedMap Name (List RetTail) -> SortedMap Name (List Name) -> SortedSet Name -> (SortedSet Name, SortedSet Name)
eligibleParts tbl rev excluded =
    let entries : List (Name, List RetTail) := SortedMap.toList tbl
        shaped : SortedSet Name := fromList (mapMaybe (\e => if contains (fst e) excluded || any isOther (snd e) then Nothing else Just (fst e)) entries)
        closed : SortedSet Name := shrink tbl rev shaped
        seeds : SortedSet Name := fromList (mapMaybe (\e => if contains (fst e) closed && any isRealCon (snd e) then Just (fst e) else Nothing) entries)
        producing : SortedSet Name := reach rev closed seeds
        graph : Graph := fromList (map (edgesOf tbl producing) (Prelude.toList producing))
        cyclic : SortedSet Name := fromList (concat (filter (isCycle graph) (tarjanSCCs graph)))
    in (producing, cyclic)

eligible : SortedMap Name (List RetTail) -> SortedMap Name (List Name) -> SortedSet Name -> SortedSet Name
eligible tbl rev excluded = let (producing, cyclic) = eligibleParts tbl rev excluded in difference producing cyclic

||| The functions that may return by value, each with the constructors
||| its wrapper rebuilds, by tag. Every tail is an eligible constructor,
||| a crash, or a tail call to another such function (a greatest
||| fixpoint); at least one real constructor is reachable; the function
||| is in no cycle of tail calls among them -- the bound that lets their
||| tail calls become direct C calls (doc/struct-return.md's "Tail
||| calls"); and every constructor reachable for one tag has one shape.
||| `MutualLoop`'s merged functions take part only when `mergedToo` (they
||| are excluded from every other DualABI worker): after `Loop` their
||| calls among the group are `goto`s, so what remains is judged like any
||| other function's tail calls (doc/struct-return.md's "Eligibility").
export
structReturnPlan : (mergedToo : Bool) -> List (Name, RCDef) -> SortedMap Name (SortedMap Int ConShape)
structReturnPlan mergedToo defs =
    let tbl : SortedMap Name (List RetTail) := SortedMap.fromList (mapMaybe funTails defs)
    in settle tbl (tailCallers tbl) empty
  where
    funTails : (Name, RCDef) -> Maybe (Name, List RetTail)
    funTails (n, MkRCFun _ _ _ body) = if isMutualLoopMerged n && not mergedToo then Nothing else Just (n, retTails body)
    funTails _ = Nothing
    ownShapes : List RetTail -> List (Int, ConShape)
    ownShapes = mapMaybe (\t => case t of { TailCon _ tag s => Just (tag, s); _ => Nothing })

    ||| Adds `(tag, s)`; `Nothing` when `tag` already has another shape.
    addShape : SortedMap Int ConShape -> (Int, ConShape) -> Maybe (SortedMap Int ConShape)
    addShape m (tag, s) = case lookup tag m of
        Nothing => Just (insert tag s m)
        Just s' => if sameShape s s' then Just m else Nothing

    ||| One round: every function's own shapes plus its callees' current
    ||| ones, or `Nothing` for a function whose shapes disagree.
    ||| `n`'s shapes: its own tails' plus what `cur` holds for its tail callees.
    shapeOf : SortedMap Name (List RetTail) -> SortedMap Name (SortedMap Int ConShape) -> Name -> Maybe (SortedMap Int ConShape)
    shapeOf tbl cur n =
        foldlM addShape empty
               (ownShapes (tailsOf tbl n)
                ++ concatMap (\g => maybe [] SortedMap.toList (lookup g cur)) (callees (tailsOf tbl n)))

    ||| Rounds of `shapeOf` over `el`, each reading only the previous
    ||| round's shapes, until one has a conflict (those names are returned
    ||| as bad) or nothing grows. A shape map only ever gains tags, so a
    ||| round recomputes just the tail callers of the names that grew in
    ||| the round before: every other name would get its old map again.
    shapeFix : SortedMap Name (List RetTail) -> SortedMap Name (List Name) -> SortedSet Name
             -> (SortedSet Name, SortedMap Name (SortedMap Int ConShape))
    shapeFix tbl rev el = go (Prelude.toList el) empty
      where
        size : SortedMap Int ConShape -> Nat
        size = length . SortedMap.toList

        callersOf : Name -> List Name
        callersOf g = fromMaybe [] (lookup g rev)

        go : List Name -> SortedMap Name (SortedMap Int ConShape) -> (SortedSet Name, SortedMap Name (SortedMap Int ConShape))
        go todo cur =
            let results = map (\n => (n, shapeOf tbl cur n)) todo
                bad : List Name := mapMaybe (\(n, r) => if isJust r then Nothing else Just n) results
                fresh : List (Name, SortedMap Int ConShape) := mapMaybe (\(n, r) => map (\m => (n, m)) r) results
                cur' = foldl (\acc, (n, m) => insert n m acc) cur fresh
                grown : List Name := mapMaybe (\(n, m) => if size m > maybe 0 size (lookup n cur) then Just n else Nothing) fresh
                next : SortedSet Name := foldl (\s, g => foldl (\s', n => if contains n el then insert n s' else s') s (callersOf g))
                                               (the (SortedSet Name) empty) grown
            in if not (null bad) then (fromList bad, cur')
               else if null grown then (empty, cur')
               else go (Prelude.toList next) cur'

    settle : SortedMap Name (List RetTail) -> SortedMap Name (List Name) -> SortedSet Name -> SortedMap Name (SortedMap Int ConShape)
    settle tbl rev excluded =
        let el = eligible tbl rev excluded
            (bad, shapes) = shapeFix tbl rev el
        in if null (Prelude.toList bad) then shapes else settle tbl rev (union bad excluded)

------------------------------------------------------------------------
-- Bool return (doc/dual-abi.md, "Bool return").

||| How one tail of `body` bears on returning a native `Bits8` Bool:
||| `TailProducer` for a tail that is one by its own constant kind (a
||| `B8` literal, a native `Bits8` local, a `Bits8` op; a comparison is
||| never a bare tail, the front end wraps it in a `case` yielding the
||| `B8` literals, doc/dual-abi.md); `TailCall g` for a saturated, non-lazy call to a function
||| of `arities`; `TailOther` for everything else, including an `Int`
||| literal, a crash, a Boxed local, and any call this table cannot
||| see saturated. Nothing is ever inferred from a consumer.
boolTail : SortedMap Name Nat -> SortedMap LocalId Rep -> RCExp -> RetTail
boolTail _ reps (RV _ (RCLoc i)) = case lookup i reps of
    Just (RNative (TPrim Bits8Type)) => TailProducer
    Just (RInlineNative (TPrim Bits8Type)) => TailProducer
    _ => TailOther
boolTail _ _ (RV _ (RCConst c)) = producerIf (litRep c)
  where
    producerIf : Maybe PrimType -> RetTail
    producerIf (Just Bits8Type) = TailProducer
    producerIf _ = TailOther
boolTail _ _ (RPrimVal _ c) = case litRep c of
    Just Bits8Type => TailProducer
    _ => TailOther
boolTail _ _ (ROp _ _ op _ _) = case opResultRep op of
    Just Bits8Type => TailProducer
    _ => TailOther
boolTail arities _ (RAppName _ Nothing g args) = case lookup g arities of
    Just k => if k == length args then TailCall g else TailOther
    Nothing => TailOther
boolTail _ _ _ = TailOther

||| The functions whose worker returns a native `Bits8` through the
||| Bool return: every tail is a `boolTail` producer or a saturated tail
||| call to another such function (a greatest fixpoint, `shrink`); at
||| least one producer is reachable through the tail calls (`reach`, so
||| a pure delegation chain `f x = g x` qualifies and a cycle of
||| delegations proves nothing); and no function is in a cycle of tail
||| calls among them, the bound that lets those tail calls become
||| direct C calls (as struct return, doc/struct-return.md's "Tail
||| calls"). Removing a cyclic function can strand its tail callers,
||| so the whole is redone with it excluded until none is cyclic.
||| `MutualLoop`'s merged functions are excluded, as they are from every
||| other DualABI worker.
export
boolReturnPlan : Maybe Strict -> List (Name, RCDef) -> SortedSet Name
boolReturnPlan strict defs =
    let arities : SortedMap Name Nat := SortedMap.fromList (mapMaybe arityOf defs)
        tbl : SortedMap Name (List RetTail) := SortedMap.fromList (mapMaybe (funTails arities) defs)
        -- `strictnative`: a function whose declared result is not shown a Bool-like enumeration never
        -- joins, and nor does one that tail-calls it
        notShown : SortedSet Name := fromList (filter (\n => not (returnShown strict n (TPrim Bits8Type))) (keys tbl))
    in settle tbl (tailCallers tbl) notShown
  where
    arityOf : (Name, RCDef) -> Maybe (Name, Nat)
    arityOf (n, MkRCFun args _ _ _) = if isMutualLoopMerged n then Nothing else Just (n, length args)
    arityOf _ = Nothing

    funTails : SortedMap Name Nat -> (Name, RCDef) -> Maybe (Name, List RetTail)
    funTails arities (n, MkRCFun args _ _ body) =
        if isMutualLoopMerged n then Nothing
        else let params = paramEligibility strict (map fst args) body
                 seeded : SortedMap LocalId Rep := fromList (mapMaybe (\(p, mty) => map (\ty => (p, RNative (TPrim ty))) mty) params)
             in Just (n, tailLeaves (boolTail arities) seeded body)
    funTails _ _ = Nothing

    settle : SortedMap Name (List RetTail) -> SortedMap Name (List Name) -> SortedSet Name -> SortedSet Name
    settle tbl rev excluded =
        let (producing, cyclic) = eligibleParts tbl rev excluded
        in if null (Prelude.toList cyclic) then producing else settle tbl rev (union cyclic excluded)

||| The native types a struct's field can carry in an
||| `IDRIS2RC2_RetField`: every fixed-width integer, `Char` and `Double`.
retCarries : PrimType -> Bool
retCarries ty = case ty of
    IntType => True; Int8Type => True; Int16Type => True; Int32Type => True; Int64Type => True
    Bits8Type => True; Bits16Type => True; Bits32Type => True; Bits64Type => True
    CharType => True; DoubleType => True
    _ => False

||| Every constructor tail of a body with fields, by tag, with how each
||| field arrives: the native type of a native local or literal, or
||| `Nothing` for a Boxed value.
tailFields : SortedMap LocalId Rep -> RCExp -> List (Int, List (Maybe PrimType))
tailFields reps (RLet _ x rep _ body) = tailFields (insert x rep reps) body
tailFields reps (RDup _ _ _ k) = tailFields reps k
tailFields reps (RDrop _ _ k) = tailFields reps k
tailFields reps (RFree _ _ k) = tailFields reps k
tailFields reps (RReleaseReuse _ _ k) = tailFields reps k
tailFields reps (RReuseOffer _ _ _ _ k) = tailFields reps k
tailFields reps (RCmpCase _ _ _ _ t f) = tailFields reps t ++ tailFields reps f
tailFields reps (RConCase _ _ alts mDef) =
    foldr (\(MkRConAlt _ _ _ _ b), acc => tailFields reps b ++ acc) (maybe [] (tailFields reps) mDef) alts
tailFields reps (RConstCase _ _ alts mDef) =
    foldr (\(MkRConstAlt _ b), acc => tailFields reps b ++ acc) (maybe [] (tailFields reps) mDef) alts
tailFields reps (RLoop _ ps _ _ body) = tailFields (foldl (\m, (i, r) => insert i r m) reps ps) body
tailFields reps (RCon _ _ _ (Just t) args@(_ :: _) _) = [(t, map (fieldKind reps) args)]
  where
    fieldKind : SortedMap LocalId Rep -> RCLocal -> Maybe PrimType
    fieldKind reps (RCLoc i) = case lookup i reps of
        Just (RNative (TPrim ty)) => if retCarries ty then Just ty else Nothing
        Just (RInlineNative (TPrim ty)) => if retCarries ty then Just ty else Nothing
        _ => Nothing
    fieldKind _ (RCConst c) = litRep c >>= \ty => if retCarries ty then Just ty else Nothing
    fieldKind _ _ = Nothing
tailFields reps (RV _ (RCConstCon _ _ (Just t) args@(_ :: _))) = [(t, map constKind args)]
  where
    constKind : RCLocal -> Maybe PrimType
    constKind (RCConst c) = litRep c >>= \ty => if retCarries ty then Just ty else Nothing
    constKind _ = Nothing
tailFields _ _ = []

||| `fs` as exactly `n` entries, `Nothing` past its own end.
padFields : (n : Nat) -> List (Maybe PrimType) -> Vect n (Maybe PrimType)
padFields Z _ = []
padFields (S n) [] = Nothing :: padFields n []
padFields (S n) (f :: fs) = f :: padFields n fs

||| Each planned function's struct type, an `RRet`: a field is carried
||| natively only when every tail building its tag, in this function and
||| in every function its struct passes through unchanged by a tail
||| call, delivers the same native type there. Tail-call neighbours share
||| one struct, since it crosses between them as it is: the widest
||| constructor any of them returns sets the width. `Nothing` when that
||| width has no struct type.
retLayouts : List (Name, RCDef) -> SortedSet Name -> SortedMap Name (Maybe Rep)
retLayouts defs planned =
    let own : SortedMap Name (SortedMap Int (List (Maybe PrimType))) :=
            fromList (mapMaybe ownOf defs)
        edges : List (Name, Name) :=
            concatMap (\(n, d) => case d of
                                       MkRCFun _ _ _ body => if contains n planned then map (\g => (n, g)) (filter (\g => contains g planned) (callees (retTails body))) else []
                                       _ => []) defs
    in map toRep (settle edges own)
  where
    meet : Maybe PrimType -> Maybe PrimType -> Maybe PrimType
    meet (Just a) (Just b) = if a == b then Just a else Nothing
    meet _ _ = Nothing

    meetFields : List (Maybe PrimType) -> List (Maybe PrimType) -> List (Maybe PrimType)
    meetFields (a :: as) (b :: bs) = meet a b :: meetFields as bs
    meetFields as [] = map (const Nothing) as
    meetFields [] bs = map (const Nothing) bs

    addField : SortedMap Int (List (Maybe PrimType)) -> (Int, List (Maybe PrimType)) -> SortedMap Int (List (Maybe PrimType))
    addField m (t, fs) = insert t (maybe fs (meetFields fs) (lookup t m)) m

    ownOf : (Name, RCDef) -> Maybe (Name, SortedMap Int (List (Maybe PrimType)))
    ownOf (n, MkRCFun args _ _ body) =
        if contains n planned then Just (n, foldl addField empty (tailFields (fromList args) body)) else Nothing
    ownOf _ = Nothing

    merged : SortedMap Int (List (Maybe PrimType)) -> SortedMap Int (List (Maybe PrimType)) -> SortedMap Int (List (Maybe PrimType))
    merged a b = foldl addField a (SortedMap.toList b)

    step : SortedMap Name (SortedMap Int (List (Maybe PrimType))) -> (Name, Name) -> SortedMap Name (SortedMap Int (List (Maybe PrimType)))
    step cur (f, g) =
        let m = merged (fromMaybe empty (lookup f cur)) (fromMaybe empty (lookup g cur))
        in insert g m (insert f m cur)

    flat : SortedMap Name (SortedMap Int (List (Maybe PrimType))) -> List (Name, List (Int, List (Maybe PrimType)))
    flat m = map (\(n, fm) => (n, SortedMap.toList fm)) (SortedMap.toList m)

    settle : List (Name, Name) -> SortedMap Name (SortedMap Int (List (Maybe PrimType))) -> SortedMap Name (SortedMap Int (List (Maybe PrimType)))
    settle es cur =
        let next = foldl step cur es
        in if flat next == flat cur then next else settle es next

    toRep : SortedMap Int (List (Maybe PrimType)) -> Maybe Rep
    toRep m =
        let tags : List (Int, List (Maybe PrimType)) := SortedMap.toList m
            width : Nat := foldl (\w, tf => max w (length (snd tf))) 1 tags
        in case (isItSucc width, isLT width 9) of
               (Yes nz, Yes lt) => Just (RRet width {nz} {lt} (mapMaybe (\(t, fs) => if any isJust fs then Just (t, padFields width fs) else Nothing) tags))
               _ => Nothing

||| `describeEligibility`'s lines, each marked ` ret1` when
||| `structReturnPlan` accepts the function, after a count of those.
export
dumpDualABI : List (Name, RCDef) -> String
dumpDualABI defs =
    let ret1 = structReturnPlan True defs
        mark : (Name, RCDef) -> Maybe String
        mark (n, d) = map (\l => if isJust (lookup n ret1) then l ++ " ret1" else l) (describeEligibility n d)
    in fastConcat $ map (++ "\n") $
         ("-- struct return (doc/struct-return.md): \{show (length (SortedMap.toList ret1))} eligible") :: mapMaybe mark defs

------------------------------------------------------------------------
-- Stage 3a: worker synthesis (parameters only) + wrapper rewrite.

||| A fresh name for `original`'s own worker: `pfx` (`workerPrefix`
||| for an ordinary `MkRCFun` worker, `ffiWorkerPrefix` for an FFI
||| one) plus `original`'s own mangled C name (`cName`, `export`ed for
||| this reuse) plus a disambiguating counter -- see `doc/dual-abi.md`'s
||| "Stage 3a" step 1 for the full naming-scheme rationale.
freshName : {auto r : Ref FreshId Int} -> (pfx : String) -> SortedSet Name -> Name -> Core Name
freshName pfx existing original = do
    i <- freshId
    let cand = MN (pfx ++ cName original) i
    if contains cand existing then freshName pfx existing original else pure cand

||| A parameter made `NULL`-typed (`Compiler.RC2.NullParams`) that an `RLoop`
||| carries under the same id: the loop parameter takes the same native
||| type, or one C variable would hold both a `Boxed` and a native value.
retypeNullLoopParams : SortedMap LocalId NativeTy -> RCExp -> RCExp
retypeNullLoopParams m (RLoop {sameLen} fc loopParams initial prologueDrop body) =
    mapLoop fc loopParams initial (\case (i, RBoxed) => (i, maybe RBoxed RNative (lookup i m))
                                         p => p)
            id prologueDrop (retypeNullLoopParams m body)
retypeNullLoopParams m e = mapChildren (retypeNullLoopParams m) e

||| `known` and every `let` below that only renames one of its locals (the
||| alias is `NULL` too), leaving out the `banned` ids.
nullAliasTypes : SortedSet LocalId -> SortedMap LocalId NativeTy -> RCExp -> SortedMap LocalId NativeTy
nullAliasTypes banned known (RLet _ var _ (RV _ (RCLoc p)) body) =
    nullAliasTypes banned (if contains var banned then known else maybe known (\ty => insert var ty known) (lookup p known)) body
nullAliasTypes banned known e = foldl (nullAliasTypes banned) known (children e)

||| The `continue`s that belong to the loop whose body is `e` (a nested loop
||| owns its own).
loopContinues : RCExp -> List (List RCLocal)
loopContinues (RLoopContinue _ args _) = [args]
loopContinues (RLoop {}) = []
loopContinues e = concatMap loopContinues (children e)

||| The ids of `m` that some loop of `e` carries in a slot it also feeds with
||| something else (a loop `MutualLoop` merged and `LateInline` inlined reuses
||| one slot for different values in different states): such a slot cannot be
||| `NULL`-typed.
mixedSlots : SortedMap LocalId NativeTy -> RCExp -> SortedSet LocalId
mixedSlots m e =
    let own : SortedSet LocalId := case e of
            RLoop _ loopParams initial _ body =>
                let feeds := initial :: loopContinues body
                in SortedSet.fromList (mapMaybe (\(k, (i, _)) => if isJust (lookup i m) && not (all (nullAt k) feeds) then Just i else Nothing)
                                                (withIndex loopParams))
            _ => empty
    in foldl (\acc, c => union acc (mixedSlots m c)) own (children e)
  where
    nullAt : Nat -> List RCLocal -> Bool
    nullAt k args = case getAt k args of
                         Just (RCLoc j) => isJust (lookup j m)
                         Just RCNull => True
                         Just RCErased => True
                         Just RCWorld => True
                         _ => False

||| The `NULL`-typed locals of a worker body: its `seeds` (the parameters) and
||| their aliases, less every slot of a loop that is not `NULL` throughout.
safeNullTypes : SortedMap LocalId NativeTy -> RCExp -> SortedMap LocalId NativeTy
safeNullTypes seeds body = go empty
  where
    go : SortedSet LocalId -> SortedMap LocalId NativeTy
    go banned =
        let m = nullAliasTypes banned (fromList (filter (\(i, _) => not (contains i banned)) (SortedMap.toList seeds))) body
            bad = mixedSlots m body
        in if null bad then m else go (union banned bad)

||| Each of those aliases becomes a native local of its own type, read from
||| the native parameter, instead of a `Boxed` one that would be dup'd and
||| dropped.
nativeAliasLets : SortedMap LocalId NativeTy -> RCExp -> RCExp
nativeAliasLets m e@(RLet fc var RBoxed value@(RV _ (RCLoc _)) body) =
    case lookup var m of
         Just ty => RLet fc var (RNative ty) value (nativeAliasLets m body)
         Nothing => mapChildren (nativeAliasLets m) e
nativeAliasLets m e = mapChildren (nativeAliasLets m) e

||| Reads of the `NULL`-typed locals in `m` as the constants they are.
nullReads : SortedMap LocalId NativeTy -> RCExp -> RCExp
nullReads m = flip mapLocalsRCExp id $ \case
    RCLoc i => case lookup i m of
                    Just TErased => RCErased
                    Just _ => RCWorld
                    Nothing => RCLoc i
    l => l

||| A worker body with its `NULL`-typed locals (`m`: the parameters and their
||| aliases) made native and read as constants.
nullLocals : SortedMap LocalId NativeTy -> RCExp -> RCExp
nullLocals m e = if null m then e else nullReads m (nativeAliasLets m (retypeNullLoopParams m e))

||| Synthesise `original`'s own worker (each parameter promoted to
||| `RNative` at its eligible position, `RBoxed` elsewhere; `retRep`
||| promoted when `retEligible` found one; body is the original's own
||| body, ownership-stripped for the promoted ids via `stripOwnership`
||| -- no id renaming needed, unlike `Compiler.RC2.Loop`'s own use of it
||| for a loop's shadow ids: a worker is a brand-new C function with
||| nothing existing to collide with) and rewrite `original` into a thin
||| wrapper (unchanged signature/id; body a single `RAppNameRep` call
||| into the worker, each natively-rendered argument explicitly
||| `postDrop`'d since the wrapper's own params stay `RBoxed`). See
||| `doc/dual-abi.md`'s "Stage 3a" for the full six-step design this
||| implements.
synthesizeWorker : {auto r : Ref FreshId Int}
                 -> SortedSet Name -> Name -> List (LocalId, NativeTy) -> Maybe NativeTy -> List (LocalId, Rep) -> Rep -> RCExp
                 -> Core (Name, RCDef, RCDef)
synthesizeWorker existingNames original eligible0 retEligible args wrapperRetRep body = do
    workerName <- freshName workerPrefix existingNames original
    let nullSeeds : SortedMap LocalId NativeTy := fromList (filter (\(_, ty) => nullTy ty) eligible0)
        aliasTypes : SortedMap LocalId NativeTy := if null nullSeeds then empty else safeNullTypes nullSeeds body
        eligible : List (LocalId, NativeTy) := filter (\(p, ty) => not (nullTy ty) || isJust (lookup p aliasTypes)) eligible0
        eligibleOf : LocalId -> Maybe NativeTy
        eligibleOf p = Data.SortedMap.lookup p (Data.SortedMap.fromList eligible)
        workerArgs : List (LocalId, Rep)
        workerArgs = map (\(p, _) => case eligibleOf p of
                                           Just ty => (p, RNative ty)
                                           Nothing => (p, RBoxed)) args
        promotedIds : SortedSet LocalId := fromList (map fst eligible ++ map fst (SortedMap.toList aliasTypes))
        workerBody : RCExp
        workerBody = nullLocals aliasTypes (stripOwnership promotedIds body)
        workerRetRep : Rep
        workerRetRep = maybe wrapperRetRep RNative retEligible
        workerDef : RCDef
        workerDef = MkRCFun workerArgs workerRetRep True workerBody
        wrapperArgIds : List LocalId
        wrapperArgIds = map fst args
        wrapperPostDrop : List LocalId
        wrapperPostDrop = (mapMaybe (\(p, ty) => if tyAlwaysUnboxed ty then Nothing else Just p) eligible)
        wrapperBody : RCExp
        wrapperBody = RAppNameRep emptyFC workerName (map snd workerArgs) workerRetRep wrapperPostDrop (map RCLoc wrapperArgIds)
                      {sameLen = trans (lengthMap workerArgs) (trans (lengthMap args) (trans (sym (lengthMap args)) (sym (lengthMap wrapperArgIds))))}
        wrapperDef : RCDef
        wrapperDef = MkRCFun args wrapperRetRep False wrapperBody
    pure (workerName, wrapperDef, workerDef)

||| A `CFType`'s own intrinsic `Rep` -- a pure, non-analytical fact of
||| the type alone (`Compiler.RC2.Types.cfTypeNative`), unlike a
||| `MkRCFun` parameter's eligibility (`paramEligibility`/
||| `returnEligibility` above), which genuinely depends on how a whole
||| function body uses it.
repOf : CFType -> Rep
repOf ty = maybe RBoxed RNative (cfTypeNativeTy ty)

anyNative : Rep -> Bool
anyNative RBoxed = False
anyNative _ = True

||| Whether a call site may be rewritten even in tail position.
public export
data WorkerKind : Type where
     ||| A `synthesizeWorker` worker: it can chain into further deferred
     ||| tail calls, so `applyCallSiteRewriteBody`'s tail-position clause
     ||| leaves calls to it alone.
     OrdinaryWorker : WorkerKind
     ||| A `%foreign` worker: always a leaf, safe to rewrite in tail
     ||| position too (`doc/dual-abi.md`, "Stage 4b").
     FfiWorker : WorkerKind

||| The worker a call to some function is rewritten to call, with the
||| representation of each argument and of the result it takes.
public export
record WorkerInfo where
  constructor MkWorkerInfo
  workerName : Name
  workerArgReps : List Rep
  workerRetRep : Rep
  workerKind : WorkerKind

||| `WorkerInfo` by the name of the function it stands in for.
public export
WorkerTable : Type
WorkerTable = SortedMap Name WorkerInfo

||| Every native type at which `var` is read as a direct, saturated call
||| argument somewhere in `e`, at a position `workers` says its callee reads
||| natively -- extends the same "skip the box-then-unbox round trip" idea to a
||| *call* consuming the value, not just an `ROp`/bare tail
||| (`ffiCall2 (ffiCall1 x) y`-shaped chains). Whether the callee's own tag is
||| FFI or ordinary doesn't matter -- an occurrence in a still-deferred
||| tail-position call to an ordinary worker just gets reboxed on the way in,
||| same "reboxed on demand" reasoning `nativePromotionFor` relies on. See
||| `doc/dual-abi.md`'s "Extending the promotion to call-argument chains".
covering
callArgNativeReads : WorkerTable -> LocalId -> RCExp -> SortedSet NativeTy
callArgNativeReads workers var e =
    fromMaybe empty (lookup var (callArgNativeReadsFor workerPositions (SortedSet.singleton var) e))
  where
    repTy : Rep -> Maybe NativeTy
    repTy (RNative ty) = Just ty
    repTy (RInlineNative ty) = Just ty
    repTy _ = Nothing

    workerPositions : Name -> Maybe (List (Maybe NativeTy))
    workerPositions n = map (\w => map repTy w.workerArgReps) (lookup n workers)

||| Each usable `%foreign` declaration with a native return: that type and its
||| argument count (`tailValueRepsWith`).
ffiReturns : List (Name, RCDef) -> SortedMap Name (NativeTy, Nat)
ffiReturns defs = fromList (mapMaybe entry defs)
  where
    entry : (Name, RCDef) -> Maybe (Name, (NativeTy, Nat))
    entry (n, MkRCForeign ccs fargs ret) =
        if foreignUsable ccs then map (\ty => (n, (ty, length fargs))) (cfTypeNativeTy (peelIORes ret)) else Nothing
    entry _ = Nothing

||| Whole-program pass: synthesises a worker + thin wrapper for every
||| eligible `MkRCFun` (`Compiler.RC2.MutualLoop`-merged functions
||| excluded, see `isMutualLoopMerged`); everything else passes through
||| unchanged.
|||
||| No width limit on a worker's own parameter count: a worker is only
||| ever reached via a direct, statically-named `RAppNameRep` call,
||| never dispatched through a `Closure` the way its own always-Boxed
||| wrapper still can be -- `MkRCFun`'s `isWorker` field is exactly this
||| distinction, telling `createCFunctions` whether to fall back to
||| `var_arglist[]` past `MaxExtractFunArgs`. See `doc/dual-abi.md`'s
||| "Bugs found and fixed" #6-9 for the crash this fixes and how far the
||| exemption was carried (closure-dispatch typedefs to arity 20, the
||| FFI worker path too).
export
applyDualABI : Maybe Strict -> (boolReturn : Bool) -> (nullTable : SortedMap Name (SortedMap LocalId NativeTy)) -> List (Name, RCDef) -> Core (List (Name, RCDef))
applyDualABI strict boolReturn nullTable defs = do
    _ <- newRef FreshId 0
    let boolPlan : SortedSet Name := if boolReturn then boolReturnPlan strict defs else empty
    let existingNames = SortedSet.fromList (map fst defs)
    let ptrTable = ptrCalleeTable strict defs
    let ffiRets = ffiReturns defs
    -- `foldr (++) []`, not `concat`: `Foldable List` overrides
    -- `foldMap` with `foldl (\acc, x => acc <+> f x) neutral`, so
    -- `concat` (and `concatMap`) left-nest `++` and copy the whole
    -- accumulated result once per element -- quadratic across a
    -- whole-program def list. See `code-style-Idris2.md`.
    foldr (++) [] <$> traverse (synthesizeIfEligible ffiRets ptrTable nullTable boolPlan existingNames) defs
  where
    synthesizeIfEligible : {auto r : Ref FreshId Int} -> SortedMap Name (NativeTy, Nat) -> CalleeTable -> SortedMap Name (SortedMap LocalId NativeTy) -> SortedSet Name -> SortedSet Name -> (Name, RCDef) -> Core (List (Name, RCDef))
    synthesizeIfEligible ffiRets ptrTable nullTable boolPlan existingNames (n, d@(MkRCFun args retRep _ body)) =
        if isMutualLoopMerged n
           then pure [(n, d)]
           else do
             let argIds = map fst args
                 params = paramEligibility strict argIds body
                 byCalls = callNativeParams strict ptrTable argIds body
                 byNull = consistentNatives strict body (fromMaybe empty (lookup n nullTable))
                 eligible = mapMaybe (\(p, mty) => case mty of
                                                         Just ty => Just (p, TPrim ty)
                                                         Nothing => map (p,) (lookup p byCalls <|> lookup p byNull)) params
                 retEligible = if contains n boolPlan then Just (TPrim Bits8Type)
                                  else returnEligibility ffiRets params body >>= \ty => toMaybe (returnShown strict n ty) ty
             if null eligible && isNothing retEligible
                then pure [(n, d)]
                else do
                  (workerName, wrapperDef, workerDef) <- synthesizeWorker existingNames n eligible retEligible args retRep body
                  pure [(n, wrapperDef), (workerName, workerDef)]
    synthesizeIfEligible _ _ _ _ _ (n, d) = pure [(n, d)]


------------------------------------------------------------------------
-- Stage 3c: FFI worker synthesis. Unlike Stage 3a, there is no
-- `RCExp` body to rewrite into a thin wrapper -- a `MkRCForeign`'s own
-- always-Boxed C stub is untouched by this pass entirely. Only builds
-- the worker *table* Stage 4 rewrites call sites against; Stage 5
-- below splices each worker's own marshalling logic directly into the
-- call site instead of ever emitting a standalone worker C function --
-- see `doc/dual-abi.md`'s "Stage 3c"/"Stage 5".


||| Every `MkRCForeign` def's own worker-table entry, if `fargs`/`ret`
||| have at least one `cfTypeNative`-eligible position -- eligibility is
||| decided by the type alone, no function body to analyse (see
||| `doc/dual-abi.md`'s "Stage 3c": "Eligibility needs no analysis") --
||| *and* `ccs` actually carries a convention rc2 can use (`foreignUsable
||| ccs`). Incremental compilation's `toIR`-scoped `defs` carries
||| declarations nothing calls, with or without a usable convention; a
||| call to a no-convention one must not become an `RAppFFIInline` here,
||| so it falls back to an ordinary `RAppName` (see
||| rc2/doc/incremental-compile.md, "Bugs found while implementing").
|||
||| Returns two maps from one traversal: keyed by the *original* name
||| (`applyCallSiteRewrite`'s own input, unchanged from Stage 4) and
||| keyed by the *worker's own* synthesized name (`inlineFFIWorkers`'s
||| own input, Stage 5 -- see the doc's "Stage 5" for why the two
||| keyings differ). The first map's entries are all `FfiWorker`
||| here -- safe to rewrite even in tail position, since a `%foreign`
||| callee is always a leaf (see the doc's "Stage 4b: tail-position FFI
||| calls").
export
ffiWorkerTable : List (Name, RCDef)
              -> Core (WorkerTable,
                       SortedMap Name (List String, List CFType, CFType))
ffiWorkerTable defs = do
    _ <- newRef FreshId 0
    let existingNames = SortedSet.fromList (map fst defs)
    entries <- traverse (ffiEntry existingNames) defs
    pure (fromList (concatMap fst entries), fromList (concatMap snd entries))
  where
    ffiEntry : {auto r : Ref FreshId Int} -> SortedSet Name -> (Name, RCDef)
            -> Core (List (Name, WorkerInfo), List (Name, (List String, List CFType, CFType)))
    ffiEntry existingNames (n, MkRCForeign ccs fargs ret) =
        let argReps = map repOf fargs
            retRep = repOf (peelIORes ret)
        in if (not (any anyNative argReps) && not (anyNative retRep)) || not (foreignUsable ccs)
              then pure ([], [])
              else do
                workerName <- freshName ffiWorkerPrefix existingNames n
                pure ([(n, (MkWorkerInfo workerName argReps retRep FfiWorker))], [(workerName, (ccs, fargs, ret))])
    ffiEntry _ (_, _) = pure ([], [])

------------------------------------------------------------------------
-- Stage 4: call-site rewriting (non-tail positions, plus tail-position
-- calls to an FFI worker specifically -- see the module's own header
-- note for why an ordinary function's tail-position delegating calls are
-- a deliberate, permanent scope boundary, not a later stage).

||| The worker (if any) `n` was rewritten to call, recovered by
||| scanning for the exact shape `synthesizeWorker` always produces for
||| a wrapper's body (a bare `RAppNameRep` into its own worker, nothing
||| else) -- see `doc/dual-abi.md`'s "The worker table" (Stage 4).
||| Tagged `OrdinaryWorker` (unlike `ffiWorkerTable`'s entries): an ordinary
||| worker can chain into further deferred tail calls, so
||| `applyCallSiteRewriteBody`'s tail-position clause must still leave
||| it alone.
workerTable : List (Name, RCDef) -> WorkerTable
workerTable defs = fromList (mapMaybe workerEntry defs)
  where
    workerEntry : (Name, RCDef) -> Maybe (Name, WorkerInfo)
    workerEntry (n, MkRCFun _ _ _ (RAppNameRep _ workerName argReps retRep _ _)) =
        Just (n, (MkWorkerInfo workerName argReps retRep OrdinaryWorker))
    workerEntry _ = Nothing

||| Which of `args` need an explicit drop once embedded in its own
||| statement: positions the worker reads *natively* whose source, per
||| `reps`, is still `RBoxed` -- `RAppNameRep`'s `postDrop` field exists
||| specifically for this, added to fix a real reference leak (see
||| `doc/dual-abi.md`'s "Bugs found and fixed" #3). No liveness analysis
||| needed: `Compiler.RC2.RC`'s own `annotate` already decided the
||| original (still-`RAppName`) call consumes exactly one reference per
||| Boxed argument -- reading it natively and dropping it here instead
||| pays the exact same net cost. Only a variable (`RCLoc`) is counted: a constant
||| has nothing to drop.
postDropFor : SortedMap LocalId Rep -> List Rep -> List RCLocal -> List LocalId
postDropFor reps argReps args = mapMaybe dropOf (zip argReps args)
  where
    -- a variable still Boxed here; a constant (`NULL` for a `NULL`-typed
    -- parameter, a folded constructor) has nothing to drop
    boxedId : RCLocal -> Maybe LocalId
    boxedId a = case localRepIn reps a of
                     RBoxed => idOf a
                     _ => Nothing

    dropOf : (Rep, RCLocal) -> Maybe LocalId
    dropOf (RBoxed, _) = Nothing
    -- a Boxed value read as a Char or a small integer is an immediate
    -- (`Types.alwaysUnboxed`): its drop would do nothing
    dropOf (RNative ty, a) = if tyAlwaysUnboxed ty then Nothing else boxedId a
    dropOf (RInlineNative ty, a) = if tyAlwaysUnboxed ty then Nothing else boxedId a
    dropOf (_, a) = boxedId a

||| `e`'s own ultimate tail expression, peeling through every `RLet`'s
||| own `body` and every wrapper node's own `cont` -- the same peeling
||| `tryEmitLoopContinue`/`peelDrop` already do, just walking all the
||| way to the end instead of stopping at the first interesting shape.
||| Inspects only, never rewrites -- used on a (possibly deeply nested,
||| see `applyCallSiteRewriteBody`'s own doc comment) `RLet` value to
||| see what it ultimately evaluates to.
ultimateTail : RCExp -> RCExp
ultimateTail (RLet _ _ _ _ body) = ultimateTail body
ultimateTail (RDup _ _ _ cont) = ultimateTail cont
ultimateTail (RDrop _ _ cont) = ultimateTail cont
ultimateTail (RFree _ _ cont) = ultimateTail cont
ultimateTail (RReleaseReuse _ _ cont) = ultimateTail cont
ultimateTail (RReuseOffer _ _ _ _ cont) = ultimateTail cont
ultimateTail e = e

||| `var`'s own native `PrimType` if `e`'s own ultimate tail (peeling as
||| `ultimateTail` does) is a bare `ROp` reading `var` as an operand --
||| the one shape `Compiler.RC2.NativeUse`'s own `nativeArgTypes` correctly
||| doesn't cover for *its own* callers (a bare tail is always Boxed
||| when that pass runs), but not true by Stage 4's own point in
||| the pipeline. See `doc/dual-abi.md`'s "Bugs found and fixed" #5 for
||| the `fib`-worker `v3 + v5` case this exists to catch.
bareTailNativeReads : LocalId -> RCExp -> SortedSet PrimType
bareTailNativeReads var e =
    case ultimateTail e of
         ROp _ _ op args _ =>
             if vectElemRCLoc var args
                then maybe empty (\rty => SortedSet.fromList [opArgTyFor rty op]) (opResultRep op)
                else empty
         _ => empty
  where
    -- Plain recursive membership check, avoiding Data.Vect's own
    -- `toList`/`Foldable` -- both collide (name ambiguity with
    -- Data.SortedMap's own `fromList`/`lookup`, already used
    -- throughout this module) or fail to resolve (the `{0 arity :
    -- Nat}` erased implicit `ROp` carries its `Vect` length in blocks
    -- the usual `Foldable (Vect n)` search) when actually imported
    -- here.
    vectElemRCLoc : LocalId -> Vect n RCLocal -> Bool
    vectElemRCLoc _ [] = False
    vectElemRCLoc i (x :: xs) = x == RCLoc i || vectElemRCLoc i xs


||| Every native `PrimType` at which `var` is fed as the enclosing
||| `RLoop`'s own next value for an already native-shadowed loop-carried
||| parameter, via a bare `RLoopContinue` reachable in `e` -- the
||| loop-carried analogue of `callArgNativeReads` (there: a *named*
||| worker call's argument; here: the implicit self-call every
||| `RLoopContinue` represents). `loopParams` is the exact, already-
||| aligned list `applyLoop` attaches to the enclosing `RLoop` -- see
||| `doc/loop-conversion.md`'s "Known limitation: native-shadow
||| eligibility stops at bare top-level scalars" for why this exists
||| and how it closes the round trip. Walks only the tail-preserving
||| spine `fillLoopContinuePostDrop` uses (never an `RLet`'s own
||| `value`) -- an `RLoopContinue` can only ever sit there. No `RLoop`
||| case: a nested `RLoop`'s continues belong to that inner loop, not to the
||| one `loopParams` describes, so it contributes nothing.
loopContinueNativeReads : List (LocalId, Rep) -> LocalId -> RCExp -> SortedSet NativeTy
loopContinueNativeReads loopParams var (RLet _ _ _ _ body) = loopContinueNativeReads loopParams var body
loopContinueNativeReads loopParams var (RCmpCase _ _ _ _ t f) =
    loopContinueNativeReads loopParams var t `union` loopContinueNativeReads loopParams var f
loopContinueNativeReads loopParams var (RConCase _ _ alts mDef) =
    concat (map (\(MkRConAlt _ _ _ _ body) => loopContinueNativeReads loopParams var body) alts)
      `union` maybe empty (loopContinueNativeReads loopParams var) mDef
loopContinueNativeReads loopParams var (RConstCase _ _ alts mDef) =
    concat (map (\(MkRConstAlt _ body) => loopContinueNativeReads loopParams var body) alts)
      `union` maybe empty (loopContinueNativeReads loopParams var) mDef
loopContinueNativeReads loopParams var (RDup _ _ _ cont) = loopContinueNativeReads loopParams var cont
loopContinueNativeReads loopParams var (RDrop _ _ cont) = loopContinueNativeReads loopParams var cont
loopContinueNativeReads loopParams var (RFree _ _ cont) = loopContinueNativeReads loopParams var cont
loopContinueNativeReads loopParams var (RReleaseReuse _ _ cont) = loopContinueNativeReads loopParams var cont
loopContinueNativeReads loopParams var (RReuseOffer _ _ _ _ cont) = loopContinueNativeReads loopParams var cont
loopContinueNativeReads loopParams var (RLoopContinue _ args _) =
    fromList $ mapMaybe (\((_, paramRep), arg) =>
                              if arg == RCLoc var
                                 then case paramRep of
                                           RNative ty => Just ty
                                           RInlineNative ty => Just ty
                                           _ => Nothing
                                 else Nothing)
                         (zip loopParams args)
-- Every other shape (RV, RAppName, RAppNameRep, RUnderApp, RApp, RCon,
-- a bare ROp/RExtPrim, RPrimVal, RErased, RCrash, RStructGet,
-- RStructSet -- and RLoop, whose continues are its own, see this
-- function's own doc comment): no RLoopContinue reachable through any
-- of these beyond what the cases above already cover.
loopContinueNativeReads _ _ _ = empty

||| The single native `PrimType` a *branching* `RLet` value produces,
||| or `Nothing` when any arm's own tail can't be native or they
||| disagree. C has no expression form for a `case`, so a Boxed slot
||| costs one box per arm plus the consumer's own unbox -- see
||| `doc/dual-abi.md`'s "What stays Boxed after this". Asked only after
||| Stage 4 has rewritten this value's own calls, so an arm ending in a
||| worker call reads as native via `tailValueReps`'s own
||| `RAppNameRep` case.
branchValueNativeType : SortedMap LocalId Rep -> RCExp -> Maybe NativeTy
branchValueNativeType reps e@(RCmpCase {}) = allJustSame (tailValueRepsWith empty reps e)
branchValueNativeType reps e@(RConCase {}) = allJustSame (tailValueRepsWith empty reps e)
branchValueNativeType reps e@(RConstCase {}) = allJustSame (tailValueRepsWith empty reps e)
-- Every other shape is a single value `nativePromotionFor`'s own
-- `RAppNameRep` clause already covers (or genuinely isn't native).
branchValueNativeType _ _ = Nothing

||| Whether `body` justifies promoting an `RLet`-bound worker-call
||| result from `RBoxed` all the way to `RNative ty`, instead of just
||| rewriting the call and boxing its result back up -- the actual point
||| of Stage 4: skipping the box-then-unbox round trip entirely.
||| Unions `nativeArgTypes` (which already counts a constant-`case`
||| scrutinee read, and an `RLoop`'s own native `initial=` slot)
||| with `bareTailNativeReads`/`callArgNativeReads` (plus, inside a
||| loop, `loopContinueNativeReads` via `mLoopParams`), then asks
||| `nativeArgType`'s own eligibility question over that combined set. Any other, still-Boxed-context use of `var` elsewhere
||| keeps working via `rcVarToBoxedC`'s own on-demand reboxing (a scalar
||| has no observable identity, see `stripOwnership`'s own doc comment).
||| See `doc/dual-abi.md`'s "The promotion: `nativePromotionFor`".
nativePromotionFor : WorkerTable -> Maybe (List (LocalId, Rep)) -> LocalId -> NativeTy -> RCExp -> Maybe NativeTy
nativePromotionFor workers mLoopParams var ty body =
    let fromLoop = maybe empty (\loopParams => loopContinueNativeReads loopParams var body) mLoopParams
        primReads = nativeArgTypes var body `union` bareTailNativeReads var body
        found = (SortedSet.fromList (map TPrim (Prelude.toList primReads))
                  `union` callArgNativeReads workers var body)
                  `union` fromLoop
    in case Prelude.toList found of
            [ty'] => if ty' == ty && consistentNative Nothing var body ty then Just ty else Nothing
            _ => Nothing

||| Rewrite every direct, saturated, non-tail-position call in `e`
||| targeting a function `workers` has a worker for. `reps` threads the
||| same known-native seeding/extension Stage 2 uses; `inTail` tracks
||| whether the current point is genuinely the whole function's own
||| tail position (`True` only at the top-level entry, threaded through
||| unchanged everywhere else, always `False` descending into an
||| `RLet`'s own `value`) -- a bare `RAppName` reached with `inTail`
||| still `True` is the deliberate scope boundary (module header note);
||| every other one is safe to rewrite.
|||
||| The one genuine subtlety -- an `RLet`'s own `value` can itself be a
||| further, arbitrarily deep `RLet` chain from Phase 1's own ANF
||| normalisation of a call argument, never a flat leaf -- is handled by
||| recursing into `value` first, then inspecting the rewritten
||| `value1`'s own `ultimateTail`. See `doc/dual-abi.md`'s "The rewrite:
||| `applyCallSiteRewriteBody`" for the full `let v3 = (let v4 = n - 1
||| in fib v4) in ...` worked example.
applyCallSiteRewriteBody : WorkerTable
                        -> SortedMap LocalId Rep
                        -> Maybe (List (LocalId, Rep))
                        -> Bool -> RCExp -> RCExp
applyCallSiteRewriteBody workers reps mLoopParams inTail (RLet fc var rep value body) =
    let value1 = applyCallSiteRewriteBody workers reps mLoopParams False value
        -- Promotion candidate iff `var` was still genuinely `RBoxed`
        -- and `value1`'s own ultimate tail is now either a worker call
        -- with a native `retRep`, or a branch every arm of which
        -- produces the same native type (`branchValueNativeType`) --
        -- see `nativePromotionFor`'s own doc comment for the actual
        -- eligibility question then asked about `body`.
        promotedTy : Maybe NativeTy
        promotedTy = case rep of
                          RBoxed => case ultimateTail value1 of
                                         RAppNameRep _ _ _ (RNative ty) _ _ => nativePromotionFor workers mLoopParams var ty body
                                         RAppNameRep _ _ _ (RInlineNative ty) _ _ => nativePromotionFor workers mLoopParams var ty body
                                         branch => case branchValueNativeType reps branch of
                                                        Just ty => nativePromotionFor workers mLoopParams var ty body
                                                        Nothing => Nothing
                          _ => Nothing
    in case promotedTy of
            Just ty =>
                -- stripOwnership needs no id renaming here, same
                -- reasoning as Compiler.RC2.DualABI's own Stage 3a use:
                -- `var` is a fresh RLet binding, not retrofitting a
                -- representation onto an already-declared C variable.
                let body' = stripOwnership (SortedSet.fromList [var]) body
                in RLet fc var (RNative ty) value1 (applyCallSiteRewriteBody workers (insert var (RNative ty) reps) mLoopParams inTail body')
            Nothing =>
                RLet fc var rep value1 (applyCallSiteRewriteBody workers (insert var rep reps) mLoopParams inTail body)
applyCallSiteRewriteBody workers reps mLoopParams inTail (RCmpCase fc op args postDrop t f) =
    RCmpCase fc op args postDrop (applyCallSiteRewriteBody workers reps mLoopParams inTail t) (applyCallSiteRewriteBody workers reps mLoopParams inTail f)
applyCallSiteRewriteBody workers reps mLoopParams inTail (RConCase fc sc alts mDef) =
    RConCase fc sc (map rewriteConAlt alts) (map (applyCallSiteRewriteBody workers reps mLoopParams inTail) mDef)
  where
    -- A field a struct scrutinee carries natively is a native local in
    -- its alt, owning nothing: without it in `reps`, `postDropFor`
    -- would take it for a Boxed argument and drop it after the call
    -- (doc/struct-return.md, "Native fields").
    fieldReps : Maybe Int -> List LocalId -> SortedMap LocalId Rep
    fieldReps tag args = case (localRepIn reps sc, tag) of
        (RRet _ l, Just t) =>
            foldl (\m, (k, a) => maybe m (\ty => insert a (RNative (TPrim ty)) m) (retFieldType l t k))
                  reps (zip [0 .. length args] args)
        _ => reps

    rewriteConAlt : RConAlt -> RConAlt
    rewriteConAlt (MkRConAlt name ci tag args body) =
        MkRConAlt name ci tag args (applyCallSiteRewriteBody workers (fieldReps tag args) mLoopParams inTail body)
applyCallSiteRewriteBody workers reps mLoopParams inTail (RConstCase fc sc alts mDef) =
    RConstCase fc sc (map rewriteConstAlt alts) (map (applyCallSiteRewriteBody workers reps mLoopParams inTail) mDef)
  where
    rewriteConstAlt : RConstAlt -> RConstAlt
    rewriteConstAlt (MkRConstAlt c body) = MkRConstAlt c (applyCallSiteRewriteBody workers reps mLoopParams inTail body)
applyCallSiteRewriteBody workers reps mLoopParams inTail (RLoop {sameLen} fc loopParams initial prologueDrop body) =
    RLoop fc loopParams initial prologueDrop (applyCallSiteRewriteBody workers (foldl (\m, (i, r) => insert i r m) reps loopParams) (Just loopParams) inTail body)
applyCallSiteRewriteBody workers reps mLoopParams inTail (RDup fc v extra cont) = RDup fc v extra (applyCallSiteRewriteBody workers reps mLoopParams inTail cont)
applyCallSiteRewriteBody workers reps mLoopParams inTail (RDrop fc vs cont) = RDrop fc vs (applyCallSiteRewriteBody workers reps mLoopParams inTail cont)
applyCallSiteRewriteBody workers reps mLoopParams inTail (RFree fc v cont) = RFree fc v (applyCallSiteRewriteBody workers reps mLoopParams inTail cont)
applyCallSiteRewriteBody workers reps mLoopParams inTail (RReleaseReuse fc v cont) = RReleaseReuse fc v (applyCallSiteRewriteBody workers reps mLoopParams inTail cont)
applyCallSiteRewriteBody workers reps mLoopParams inTail (RReuseOffer fc sc dupOnShared dropOnUnique cont) = RReuseOffer fc sc dupOnShared dropOnUnique (applyCallSiteRewriteBody workers reps mLoopParams inTail cont)
-- A memoized CAF body's own tail is not the function's: its value is
-- stored before it is returned, so no call there may be deferred
-- (doc/caf-memoization.md, "Limitations").
applyCallSiteRewriteBody workers reps mLoopParams _ (RMemoize fc n rep body) =
    RMemoize fc n rep (applyCallSiteRewriteBody workers reps mLoopParams False body)
-- The main rewrite: a bare RAppName reached with inTail = False is
-- always the ultimate tail of some value-computation chain (the RLet
-- clause above already peeled through any RLet-bound value), never
-- the whole function's own true tail -- safe to rewrite through either
-- table entry alike; the worker kind only matters below.
applyCallSiteRewriteBody workers reps _ False value@(RAppName fc _ n args) =
    case lookup n workers of
         Nothing => value
         Just (MkWorkerInfo workerName argReps workerRetRep _) =>
             fromMaybe value (repCall fc workerName argReps workerRetRep (postDropFor reps argReps args) args)
-- A bare RAppName reached with inTail = True -- the whole function's
-- own true tail position. Left alone for an ordinary worker
-- (`OrdinaryWorker`: can still chain into further deferred tail calls, see
-- workerTable's own doc comment); rewritten just like the non-tail
-- case for an FFI worker (`FfiWorker`: always a leaf, see
-- ffiWorkerTable's own doc comment) -- see doc/dual-abi.md's "Stage
-- 4b" for the full design; no Emit-side change was needed for this.
applyCallSiteRewriteBody workers reps _ True value@(RAppName fc _ n args) =
    case lookup n workers of
         Just (MkWorkerInfo workerName argReps workerRetRep FfiWorker) =>
             fromMaybe value (repCall fc workerName argReps workerRetRep (postDropFor reps argReps args) args)
         _ => value
-- Every other shape: RV, RAppNameRep, RUnderApp, RApp, RCon, RExtPrim,
-- RPrimVal, RErased, RCrash, RLoopContinue, RStructGet, RStructSet --
-- none hold a further RLet-bound-value position of their own for this
-- pass to inspect.
applyCallSiteRewriteBody _ _ _ _ e = e

export
applyCallSiteRewrite : (typedCase : Bool) -> WorkerTable -> List (Name, RCDef) -> List (Name, RCDef)
applyCallSiteRewrite typedCase ffiWorkers defs =
    let workers = mergeWith const (workerTable defs) ffiWorkers
    in map (rewriteDef workers) defs
  where
    rewriteDef : WorkerTable -> (Name, RCDef) -> (Name, RCDef)
    rewriteDef workers (n, MkRCFun args retRep isWorker body) =
        let body1 = applyCallSiteRewriteBody workers (fromList args) Nothing True body
        in (n, MkRCFun args retRep isWorker (if typedCase then stripImmediatePostDrop (typedConstScrutinees body) body1 else body1))
    rewriteDef _ (n, d) = (n, d)

------------------------------------------------------------------------
-- Stage 5: fold each Stage-4-produced FFI worker call directly into
-- its own marshalling logic, eliminating the standalone worker
-- function `ffiWorkerTable` synthesizes a name for. A separate pass
-- placed strictly after Stage 4, for the same reason
-- `Compiler.RC2.Inline` is its own pass rather than folded into
-- `Compiler.RC2.RC` -- see `doc/dual-abi.md`'s "Stage 5" for the full
-- design and why this pass only ever needs to swap the node shape,
-- never revisit Stage 4's own ownership/promotion decisions.

||| Structural, whole-tree rewrite: every `RAppNameRep` naming a worker
||| `ffiInline` has an entry for becomes `RAppFFIInline`, `postDrop`/
||| `args` unchanged -- always safe since `argReps = map repOf fargs` is
||| invariant between the two shapes (`RAppFFIInline`'s own doc comment
||| in RCExp.idr). Every other node just recurses through -- no
||| Rep-inference/ownership/tail-position logic of its own, unlike
||| Stage 4 -- much like `Rewrite.idr`'s own `renameRCExp`.
inlineFFIWorkersExp : SortedMap Name (List String, List CFType, CFType) -> RCExp -> RCExp
inlineFFIWorkersExp ffiInline (RAppNameRep {sameLen} fc workerName argReps retRep postDrop args) =
    case lookup workerName ffiInline of
         Just (ccs, fargs, ret) => RAppFFIInline fc ccs fargs ret postDrop args
         Nothing => RAppNameRep fc workerName argReps retRep postDrop args
inlineFFIWorkersExp ffiInline (RLet fc var rep value body) =
    RLet fc var rep (inlineFFIWorkersExp ffiInline value) (inlineFFIWorkersExp ffiInline body)
inlineFFIWorkersExp ffiInline (RCmpCase fc op args postDrop t f) =
    RCmpCase fc op args postDrop (inlineFFIWorkersExp ffiInline t) (inlineFFIWorkersExp ffiInline f)
inlineFFIWorkersExp ffiInline (RConCase fc sc alts mDef) =
    RConCase fc sc (map rewriteAlt alts) (map (inlineFFIWorkersExp ffiInline) mDef)
  where
    rewriteAlt : RConAlt -> RConAlt
    rewriteAlt (MkRConAlt name ci tag args body) = MkRConAlt name ci tag args (inlineFFIWorkersExp ffiInline body)
inlineFFIWorkersExp ffiInline (RConstCase fc sc alts mDef) =
    RConstCase fc sc (map rewriteAlt alts) (map (inlineFFIWorkersExp ffiInline) mDef)
  where
    rewriteAlt : RConstAlt -> RConstAlt
    rewriteAlt (MkRConstAlt c body) = MkRConstAlt c (inlineFFIWorkersExp ffiInline body)
inlineFFIWorkersExp ffiInline (RLoop {sameLen} fc loopParams initial prologueDrop body) =
    RLoop fc loopParams initial prologueDrop (inlineFFIWorkersExp ffiInline body)
inlineFFIWorkersExp ffiInline (RDup fc v extra cont) = RDup fc v extra (inlineFFIWorkersExp ffiInline cont)
inlineFFIWorkersExp ffiInline (RDrop fc vs cont) = RDrop fc vs (inlineFFIWorkersExp ffiInline cont)
inlineFFIWorkersExp ffiInline (RFree fc v cont) = RFree fc v (inlineFFIWorkersExp ffiInline cont)
inlineFFIWorkersExp ffiInline (RReleaseReuse fc v cont) = RReleaseReuse fc v (inlineFFIWorkersExp ffiInline cont)
inlineFFIWorkersExp ffiInline (RReuseOffer fc sc dupOnShared dropOnUnique cont) =
    RReuseOffer fc sc dupOnShared dropOnUnique (inlineFFIWorkersExp ffiInline cont)
inlineFFIWorkersExp ffiInline (RMemoize fc n rep body) = RMemoize fc n rep (inlineFFIWorkersExp ffiInline body)
inlineFFIWorkersExp _ e = e

||| Whole-program pass: Stage 5 itself. See `inlineFFIWorkersExp`'s own
||| doc comment -- every definition (wrapper, ordinary worker, FFI
||| wrapper, or untouched) passes through the same rewrite uniformly,
||| same reasoning as `applyCallSiteRewrite` above.
export
inlineFFIWorkers : SortedMap Name (List String, List CFType, CFType) -> List (Name, RCDef) -> List (Name, RCDef)
inlineFFIWorkers ffiInline defs = map (rewriteDef ffiInline) defs
  where
    rewriteDef : SortedMap Name (List String, List CFType, CFType) -> (Name, RCDef) -> (Name, RCDef)
    rewriteDef ffiInline' (n, MkRCFun args retRep isWorker body) =
        (n, MkRCFun args retRep isWorker (inlineFFIWorkersExp ffiInline' body))
    rewriteDef _ (n, d) = (n, d)

------------------------------------------------------------------------
-- Struct return: worker and wrapper (doc/struct-return.md, step 2).

||| The worker a struct-returning function's struct comes from, the Reps
||| of its arguments, and its struct's Rep (an `RRet`, `retLayouts`).
StructWorker : Type
StructWorker = (Name, List Rep, Rep)

||| A struct-returning worker's body with every tail handing back a
||| struct: a constructor becomes an `RRetPack` (first releasing the cell
||| it would have reused), and a tail call goes to the callee's own
||| struct worker. `reps` holds each local's Rep so a native argument
||| read from a Boxed local gets its `postDrop`, as in
||| `applyCallSiteRewriteBody`.
packTails : SortedMap Name StructWorker -> SortedSet Name -> SortedMap LocalId Rep -> RCExp -> RCExp
packTails ws wNames reps (RLet fc v rep value body) = RLet fc v rep value (packTails ws wNames (insert v rep reps) body)
packTails ws wNames reps (RDup fc v extra cont) = RDup fc v extra (packTails ws wNames reps cont)
packTails ws wNames reps (RDrop fc vs cont) = RDrop fc vs (packTails ws wNames reps cont)
packTails ws wNames reps (RFree fc v cont) = RFree fc v (packTails ws wNames reps cont)
packTails ws wNames reps (RReleaseReuse fc v cont) = RReleaseReuse fc v (packTails ws wNames reps cont)
packTails ws wNames reps (RReuseOffer fc sc dupOnShared dropOnUnique cont) =
    RReuseOffer fc sc dupOnShared dropOnUnique (packTails ws wNames reps cont)
packTails ws wNames reps (RCmpCase fc op args postDrop t f) =
    RCmpCase fc op args postDrop (packTails ws wNames reps t) (packTails ws wNames reps f)
packTails ws wNames reps (RConCase fc sc alts mDef) =
    RConCase fc sc (map (\(MkRConAlt n ci tag as body) => MkRConAlt n ci tag as (packTails ws wNames reps body)) alts)
      (map (packTails ws wNames reps) mDef)
packTails ws wNames reps (RConstCase fc sc alts mDef) =
    RConstCase fc sc (map (\(MkRConstAlt c body) => MkRConstAlt c (packTails ws wNames reps body)) alts)
      (map (packTails ws wNames reps) mDef)
packTails ws wNames reps (RLoop {sameLen} fc loopParams initial prologueDrop body) =
    RLoop fc loopParams initial prologueDrop
      (packTails ws wNames (foldl (\m, (i, r) => insert i r m) reps loopParams) body)
packTails _ _ _ (RCon fc n _ (Just tag) args reuseFrom) =
    maybe id (RReleaseReuse fc) (reuseFrom >>= idOf) (RRetPack fc n tag args)
packTails _ _ _ (RV fc (RCEmptyCon n _ tag)) = RRetPack fc n tag []
packTails _ _ _ (RV fc (RCConstCon n _ (Just tag) args)) = RRetPack fc n tag args
packTails _ _ _ (RV fc RCNull) = RRetPack fc nullConName 0 []
packTails _ _ _ (RV fc RCErased) = RRetPack fc nullConName 0 []
packTails _ _ _ (RV fc RCWorld) = RRetPack fc nullConName 0 []
packTails ws _ reps e@(RAppName fc Nothing g args) = case lookup g ws of
    Just (w, argReps, r) => fromMaybe (RCrash fc "[rc2] packTails: struct worker argReps do not match the call") (repCall fc w argReps r (postDropFor reps argReps args) args)
    Nothing => e
packTails ws _ _ e@(RAppNameRep {sameLen} fc g argReps _ postDrop args) = case lookup g ws of
    Just (_, _, r) => RAppNameRep fc g argReps r postDrop args
    Nothing => e
-- RLoopContinue, RCrash; anything else never reaches a tail of a
-- function `structReturnPlan` accepted.
packTails _ _ _ e = e

||| The cell a struct `r` stands for: one alt per tag, each rebuilding
||| the constructor from the struct's fields.
cellOf : {auto v : Ref VarId Int} -> LocalId -> SortedMap Int ConShape -> Core RCExp
cellOf r shapes = do
    alts <- traverse alt (SortedMap.toList shapes)
    pure (RConCase emptyFC (RCLoc r) alts Nothing)
  where
    alt : (Int, ConShape) -> Core RConAlt
    alt (tag, ShapeFields n ci k) = do
        fs <- traverse (\_ => freshVarId) (replicate k ())
        pure (MkRConAlt n ci (Just tag) fs (RCon emptyFC n ci (Just tag) (map RCLoc fs) Nothing))
    alt (tag, ShapeNullary n ci e) = pure (MkRConAlt n ci (Just tag) [] e)

||| The wrapper's body: call the struct worker, then build the cell the
||| original function returned (`cellOf`).
materialize : {auto v : Ref VarId Int}
           -> Name -> (argReps : List Rep) -> Rep -> List LocalId -> (args : List RCLocal)
           -> {auto 0 sameLen : length argReps = length args} -> SortedMap Int ConShape -> Core RCExp
materialize w argReps rep postDrop args shapes = do
    r <- freshVarId
    RLet emptyFC r rep (RAppNameRep emptyFC w argReps rep postDrop args) <$> cellOf r shapes

------------------------------------------------------------------------
-- Struct return: call sites (doc/struct-return.md, step 3).

||| An alt body with every RC operation on the struct `v` translated
||| (doc/struct-return.md's "RC at a struct scrutinee"), `fld` being the
||| alt's own Boxed fields: the struct owns them, and there is no cell to release
||| or reuse. `Nothing` when `v` is read any other way.
structRC : LocalId -> List LocalId -> RCExp -> Maybe RCExp
structRC v fld (RDrop fc vs k) =
    let vs' = if v `elem` vs then filter (/= v) vs ++ fld else vs
    in (\k' => if null vs' then k' else RDrop fc vs' k') <$> structRC v fld k
structRC v fld (RFree fc x k) =
    if x == v then structRC v fld k else RFree fc x <$> structRC v fld k
structRC v fld (RReleaseReuse fc x k) =
    if x == v then structRC v fld k else RReleaseReuse fc x <$> structRC v fld k
structRC v fld (RReuseOffer fc sc ds us k) =
    if sc == v
       then (\k' => if null us then k' else RDrop fc us k') <$> structRC v fld k
       else RReuseOffer fc sc ds us <$> structRC v fld k
structRC v _ e@(RCon fc n ci tag args reuseFrom) =
    if RCLoc v `elem` args then Nothing
    else Just (RCon fc n ci tag args (if reuseFrom == Just (RCLoc v) then Nothing else reuseFrom))
structRC v fld e =
    if RCLoc v `elem` directReads e then Nothing else traverseChildren (structRC v fld) e

||| `body` down to the `case` on `v` it starts with, through RC wrappers
||| that don't touch `v`: the wrappers as a rebuild function, and the case.
caseOn : LocalId -> RCExp -> Maybe (RCExp -> RCExp, FC, List RConAlt, Maybe RCExp)
caseOn v (RDup fc x n k) =
    if x == v then Nothing
    else map (\(w, c) => (RDup fc x n . w, c)) (caseOn v k)
caseOn v (RDrop fc vs k) =
    if v `elem` vs then Nothing
    else map (\(w, c) => (RDrop fc vs . w, c)) (caseOn v k)
caseOn v (RLet fc y rep value k) =
    if contains (RCLoc v) (mentionedLocals value) then Nothing
    else map (\(w, c) => (RLet fc y rep value . w, c)) (caseOn v k)
caseOn v (RConCase fc (RCLoc s) alts mDef) =
    if s == v then Just (id, fc, alts, mDef) else Nothing
caseOn _ _ = Nothing

||| The same value with its final call to a struct-returning function `g`
||| sent to `g`'s struct worker instead; `Nothing` when it ends in
||| anything else.
retargetCall : SortedMap Name StructWorker -> SortedMap LocalId Rep -> RCExp -> Maybe (Name, Rep, RCExp)
retargetCall ws reps (RLet fc x rep value body) =
    map (\(g, l, b) => (g, l, RLet fc x rep value b)) (retargetCall ws (insert x rep reps) body)
retargetCall ws reps (RDup fc x n k) = map (\(g, l, b) => (g, l, RDup fc x n b)) (retargetCall ws reps k)
retargetCall ws reps (RDrop fc vs k) = map (\(g, l, b) => (g, l, RDrop fc vs b)) (retargetCall ws reps k)
retargetCall ws reps (RAppName fc Nothing g args) = do
    (w, argReps, r) <- lookup g ws
    call <- repCall fc w argReps r (postDropFor reps argReps args) args
    pure (g, r, call)
retargetCall _ _ _ = Nothing

||| `e` with every ownership operation on `f` gone: a field the struct
||| carries natively has no reference count. A Boxed use of it is boxed
||| afresh at that point by Emit, which is what the removed `dup` paid for.
dropOwnership : LocalId -> RCExp -> RCExp
dropOwnership f (RDup fc x n k) = if x == f then dropOwnership f k else RDup fc x n (dropOwnership f k)
dropOwnership f (RDrop fc vs k) =
    let vs' = filter (/= f) vs
    in (if null vs' then id else RDrop fc vs') (dropOwnership f k)
dropOwnership f (RFree fc x k) = if x == f then dropOwnership f k else RFree fc x (dropOwnership f k)
dropOwnership f (ROp fc lazy op args pd) = ROp fc lazy op args (filter (/= f) pd)
dropOwnership f (RExtPrim fc lazy p args pd) = RExtPrim fc lazy p args (filter (/= f) pd)
dropOwnership f (RAppNameRep {sameLen} fc n argReps retRep pd args) = RAppNameRep fc n argReps retRep (filter (/= f) pd) args
dropOwnership f (RAppFFIInline fc ccs fargs ret pd args) = RAppFFIInline fc ccs fargs ret (filter (/= f) pd) args
dropOwnership f (RStructGet fc sv sf pd) = RStructGet fc sv sf (filter (/= f) pd)
dropOwnership f (RForce fc lr v pd) = RForce fc lr v (filter (/= f) pd)
dropOwnership f (RStructSet fc sv sf val pd) = RStructSet fc sv sf val (filter (/= f) pd)
dropOwnership f (RFill fc cell k val pd) = RFill fc cell k val (filter (/= f) pd)
dropOwnership f (RCmpCase fc op args pd t e) =
    RCmpCase fc op args (filter (/= f) pd) (dropOwnership f t) (dropOwnership f e)
dropOwnership f (RLoopContinue fc args pd) = RLoopContinue fc args (filter (/= f) pd)
dropOwnership f (RLoop {sameLen} fc ps initial pd k) = RLoop fc ps initial (filter (/= f) pd) (dropOwnership f k)
dropOwnership f (RReuseOffer fc sc ds us k) =
    RReuseOffer fc sc (filter (/= f) ds) (filter (/= f) us) (dropOwnership f k)
dropOwnership f e = mapChildren (dropOwnership f) e

||| One alt, rewritten for a struct scrutinee: a known tag and at most
||| `maxRetFields` fields, as every constructor a struct worker returns
||| has. The struct owns each Boxed field; one `fieldType` says it carries
||| natively owns nothing (`dropOwnership`). A field blanked to `0` has
||| no local left to drop, so that alt is not rewritten.
structAlt : (Int -> Nat -> Maybe PrimType) -> LocalId -> RConAlt -> Maybe RConAlt
structAlt fieldType v (MkRConAlt n ci (Just tag) as b) =
    if length as > maxRetFields || elem deadId as then Nothing
    else let indexed : List (Nat, LocalId) := zip [0 .. length as] as
             natives : List LocalId := map snd (filter (\kf => isJust (fieldType tag (fst kf))) indexed)
             boxed : List LocalId := map snd (filter (\kf => isNothing (fieldType tag (fst kf))) indexed)
         in MkRConAlt n ci (Just tag) as . (\b' => foldr dropOwnership b' natives) <$> structRC v boxed b
structAlt _ _ _ = Nothing

||| The native type the struct `rep` carries field `k` of `tag` as.
retFieldOf : Rep -> Int -> Nat -> Maybe PrimType
retFieldOf (RRet _ l) = retFieldType l
retFieldOf _ = \_, _ => Nothing

||| The function a value ends in a direct call to, through the lets and
||| RC wrappers in front of it.
finalCallee : RCExp -> Maybe Name
finalCallee (RLet _ _ _ _ body) = finalCallee body
finalCallee (RDup _ _ _ k) = finalCallee k
finalCallee (RDrop _ _ k) = finalCallee k
finalCallee (RAppName _ Nothing g _) = Just g
finalCallee _ = Nothing

||| Every function called at a site `structSites` would rewrite: the
||| result switched on at once, and used no other way.
casedCallees : List Name -> RCExp -> List Name
casedCallees acc e@(RLet _ x RBoxed value body) =
    let here = do
          g <- finalCallee value
          (_, _, alts, mDef) <- caseOn x body
          guard (not (maybe False (\d => contains (RCLoc x) (mentionedLocals d)) mDef))
          _ <- traverse (structAlt (\_, _ => Nothing) x) alts
          pure g
    in foldl casedCallees (maybe acc (:: acc) here) (children e)
casedCallees acc e = foldl casedCallees acc (children e)

||| `plan` cut down to the functions some caller gains from: one called
||| at a site `structSites` rewrites, or one tail-called by a function
||| that stays. Anything else only gains an extra call through its
||| wrapper -- a function passed around as a closure, say, is always
||| called through `apply`, which reaches the wrapper. Dropping one can
||| leave a tail call from another planned function with no struct to
||| return, so that one goes too; repeated until nothing changes.
prunePlan : List (Name, RCDef) -> SortedMap Name (SortedMap Int ConShape) -> SortedMap Name (SortedMap Int ConShape)
prunePlan defs plan =
    let bodies : List RCExp := mapMaybe bodyOf defs
        cased : SortedSet Name := fromList (foldl casedCallees [] bodies)
        tailCallees : SortedMap Name (List Name) :=
            fromList (mapMaybe (\(n, d) => case d of
                                             MkRCFun _ _ _ body => if isJust (lookup n plan) then Just (n, callees (retTails body)) else Nothing
                                             _ => Nothing) defs)
        tailCallers : SortedMap Name (List Name) := foldl addCallers empty (SortedMap.toList tailCallees)
        kept = go cased tailCallees tailCallers (fromList (keys plan))
    in fromList (filter (\(n, _) => contains n kept) (SortedMap.toList plan))
  where
    addCallers : SortedMap Name (List Name) -> (Name, List Name) -> SortedMap Name (List Name)
    addCallers m (g, fs) = foldl (\m2, f => insert f (g :: fromMaybe [] (lookup f m2)) m2) m fs

    bodyOf : (Name, RCDef) -> Maybe RCExp
    bodyOf (_, MkRCFun _ _ _ body) = Just body
    bodyOf (_, MkRCError body) = Just body
    bodyOf _ = Nothing

    go : SortedSet Name -> SortedMap Name (List Name) -> SortedMap Name (List Name) -> SortedSet Name -> SortedSet Name
    go cased tailCallees tailCallers kept =
        let keep : Name -> Bool
            keep f = (contains f cased || any (\g => contains g kept) (fromMaybe [] (lookup f tailCallers)))
                     && all (\h => contains h kept) (fromMaybe [] (lookup f tailCallees))
            kept' : SortedSet Name := SortedSet.fromList (filter keep (Prelude.toList kept))
        in if length (Prelude.toList kept') == length (Prelude.toList kept) then kept'
           else go cased tailCallees tailCallers kept'

||| Every call to a struct-returning function whose result is switched
||| on at once now reaches the struct worker, the `case` switching on the
||| struct itself. A call whose result goes elsewhere keeps the wrapper,
||| unless the worker takes native arguments: then the cell is built
||| right there instead, so the call keeps passing them natively
||| (Stage 4 no longer finds such a wrapper, see `applyStructReturn`).
structSites : {auto v : Ref VarId Int}
           -> SortedMap Name StructWorker -> SortedMap Name (SortedMap Int ConShape)
           -> SortedMap LocalId Rep -> RCExp -> Core RCExp
structSites ws plan reps (RLet fc x RBoxed value body) = do
    value' <- structSites ws plan reps value
    body' <- structSites ws plan (insert x RBoxed reps) body
    case retargetCall ws reps value' of
         Nothing => pure (RLet fc x RBoxed value' body')
         Just (g, rep, call) =>
             let cased = do
                   (wrap, cfc, alts, mDef) <- caseOn x body'
                   guard (not (maybe False (\d => contains (RCLoc x) (mentionedLocals d)) mDef))
                   alts' <- traverse (structAlt (retFieldOf rep) x) alts
                   pure (wrap (RConCase cfc (RCLoc x) alts' mDef))
             in case cased of
                     Just body'' => pure (RLet fc x rep call body'')
                     Nothing => case lookup g ws of
                         Just (_, argReps, _) =>
                             if any isNative argReps
                                then do
                                    r <- freshVarId
                                    cell <- cellOf r (fromMaybe empty (lookup g plan))
                                    pure (RLet fc r rep call (RLet fc x RBoxed cell body'))
                                else pure (RLet fc x RBoxed value' body')
                         Nothing => pure (RLet fc x RBoxed value' body')
  where
    isNative : Rep -> Bool
    isNative RBoxed = False
    isNative _ = True

structSites ws plan reps (RLet fc x rep value body) =
    RLet fc x rep <$> structSites ws plan reps value <*> structSites ws plan (insert x rep reps) body
structSites ws plan reps (RLoop {sameLen} fc ps initial pd body) =
    RLoop fc ps initial pd <$> structSites ws plan (foldl (\m, (i, r) => insert i r m) reps ps) body
structSites ws plan reps (RCmpCase fc op args pd t f) =
    RCmpCase fc op args pd <$> structSites ws plan reps t <*> structSites ws plan reps f
structSites ws plan reps (RConCase fc sc alts mDef) = do
    alts' <- traverse (\(MkRConAlt n ci tag as b) => MkRConAlt n ci tag as <$> structSites ws plan reps b) alts
    mDef' <- traverseOpt (structSites ws plan reps) mDef
    pure (RConCase fc sc alts' mDef')
structSites ws plan reps (RConstCase fc sc alts mDef) = do
    alts' <- traverse (\(MkRConstAlt c b) => MkRConstAlt c <$> structSites ws plan reps b) alts
    mDef' <- traverseOpt (structSites ws plan reps) mDef
    pure (RConstCase fc sc alts' mDef')
structSites ws plan reps (RDup fc x n k) = RDup fc x n <$> structSites ws plan reps k
structSites ws plan reps (RDrop fc vs k) = RDrop fc vs <$> structSites ws plan reps k
structSites ws plan reps (RFree fc x k) = RFree fc x <$> structSites ws plan reps k
structSites ws plan reps (RReleaseReuse fc x k) = RReleaseReuse fc x <$> structSites ws plan reps k
structSites ws plan reps (RReuseOffer fc sc ds us k) = RReuseOffer fc sc ds us <$> structSites ws plan reps k
structSites ws plan reps (RMemoize fc n r k) = RMemoize fc n r <$> structSites ws plan reps k
structSites _ _ _ e = pure e

||| Every function `structReturnPlan` accepts returns its constructor
||| through a worker with `retRep = RRet`, and keeps its own name and
||| Boxed signature as a wrapper that builds the cell. A function that
||| already has a native-parameter worker (Stage 3a) reuses it; any
||| other gets a new one. Callers are not rewritten here: every call
||| still reaches the wrapper, except tail calls between struct workers.
export
applyStructReturn : {auto c : Ref Ctxt Defs} -> {auto v : Ref VarId Int} -> (mergedToo : Bool) -> List (Name, RCDef) -> Core (List (Name, RCDef))
applyStructReturn mergedToo defs = do
    _ <- newRef FreshId 0
    plan0 <- logTime 3 "rc2: struct return (plan)" $ pure $ structReturnPlan mergedToo defs
    plan <- logTime 3 "rc2: struct return (prune plan)" $ pure $ prunePlan defs plan0
    let existing = SortedSet.fromList (map fst defs)
    planned <- logTime 3 "rc2: struct return (worker names)" $ traverse (workerFor existing plan) defs
    layouts <- logTime 3 "rc2: struct return (layouts)" $ pure $ retLayouts defs (fromList (keys plan))
    let structRepOf : Name -> Core Rep
        structRepOf n = case lookup n layouts of
            Nothing => pure (RRet 1 [])
            Just (Just rep) => pure rep
            Just Nothing => throw $ InternalError "[rc2] struct return: \{show n} returns a constructor wider than \{show maxRetFields} fields"
    ws <- the (Core (SortedMap Name StructWorker)) $ fromList <$>
            traverse (\(n, w, reps) => (\rep => (n, (w, reps, rep))) <$> structRepOf n)
                     (mapMaybe (\((n, _), p) => map (\(w, reps, _) => (n, w, reps)) p) planned)
    let wNames : SortedSet Name := fromList (map (fst . snd) (SortedMap.toList ws))
    logTime 3 "rc2: struct return (rewrite)" $ foldr (++) [] <$> traverse (rewrite' ws wNames plan) planned
  where
    ||| `Just (worker, argReps, isNew)` for a planned function.
    workerFor : {auto r : Ref FreshId Int} -> SortedSet Name -> SortedMap Name (SortedMap Int ConShape) -> (Name, RCDef)
              -> Core ((Name, RCDef), Maybe (Name, List Rep, Bool))
    workerFor existing plan (n, d@(MkRCFun args _ isWorker body)) =
        if isNothing (lookup n plan) then pure ((n, d), Nothing)
        else case (isWorker, body) of
                  (True, _) => pure ((n, d), Just (n, map snd args, False))
                  (False, RAppNameRep _ w argReps _ _ _) =>
                      if isJust (lookup w plan) then pure ((n, d), Just (w, argReps, False))
                      else pure ((n, d), Nothing)
                  _ => do
                      w <- freshName workerPrefix existing n
                      pure ((n, d), Just (w, map snd args, True))
    workerFor _ _ nd = pure (nd, Nothing)

    seed : List (LocalId, Rep) -> SortedMap LocalId Rep
    seed = fromList

    rewrite' : SortedMap Name StructWorker -> SortedSet Name -> SortedMap Name (SortedMap Int ConShape)
             -> ((Name, RCDef), Maybe (Name, List Rep, Bool)) -> Core (List (Name, RCDef))
    rewrite' ws _ plan ((n, MkRCFun args retRep isWorker body), Nothing) = do
        body' <- structSites ws plan (seed args) body
        pure [(n, MkRCFun args retRep isWorker body')]
    rewrite' ws _ plan ((n, MkRCError body), Nothing) = do
        body' <- structSites ws plan empty body
        pure [(n, MkRCError body')]
    rewrite' _ _ _ (nd, Nothing) = pure [nd]
    rewrite' ws wNames plan ((n, MkRCFun args retRep isWorker body), Just (w, _, isNew)) = do
        let shapes = fromMaybe empty (lookup n plan)
            rep : Rep
            rep = case lookup n ws of { Just (_, _, r) => r; Nothing => RRet 1 [] }
        -- Call sites first: `packTails` would otherwise turn a `reuse=`
        -- of a struct into a `releaseReuse` of it.
        struct <- packTails ws wNames (seed args) <$> structSites ws plan (seed args) body
        case (isWorker, isNew, body) of
             (True, _, _) =>
                 pure [(n, MkRCFun args rep True struct)]
             (False, False, RAppNameRep {sameLen} _ _ bodyArgReps _ postDrop callArgs) => do
                 wrapper <- materialize w bodyArgReps rep postDrop callArgs shapes
                 pure [(n, MkRCFun args retRep False wrapper)]
             _ => do
                 wrapper <- materialize w (map snd args) rep [] (map (RCLoc . fst) args)
                              {sameLen = trans (lengthMap args) (sym (lengthMap args))} shapes
                 pure [ (n, MkRCFun args retRep False wrapper)
                      , (w, MkRCFun args rep True struct) ]
    rewrite' _ _ _ (nd, _) = pure [nd]

------------------------------------------------------------------------
-- Bool return: tail calls (doc/dual-abi.md, "Bool return").

||| In every worker returning a native `Bits8` (`boolReturnPlan`), each
||| tail call to a function whose own worker returns one too becomes a
||| direct call to that worker: the worker's C return type is a scalar,
||| so a deferred call (a closure for the trampoline) cannot stand in
||| its place. The plan excluded tail-call cycles, so the chain of
||| nested direct calls is bounded by the longest path in an acyclic
||| graph. Runs after `applyCallSiteRewrite`, so the `reps` it
||| threads (for each argument's `postDrop`) include the lets that
||| rewrite promoted. `packTails` is reused with only the call clause
||| reachable: a Bool worker has no constructor tail.
export
applyBoolReturnTails : List (Name, RCDef) -> List (Name, RCDef)
applyBoolReturnTails defs =
    let ws : SortedMap Name StructWorker :=
            fromList (mapMaybe (\(n, MkWorkerInfo w argReps r _) => case r of
                                                              RNative (TPrim Bits8Type) => Just (n, (w, argReps, r))
                                                              _ => Nothing)
                               (SortedMap.toList (workerTable defs)))
    in if null (SortedMap.toList ws) then defs else map (retarget ws) defs
  where
    retarget : SortedMap Name StructWorker -> (Name, RCDef) -> (Name, RCDef)
    retarget ws (n, MkRCFun args (RNative (TPrim Bits8Type)) True body) =
        (n, MkRCFun args (RNative (TPrim Bits8Type)) True (packTails ws empty (fromList args) body))
    retarget _ nd = nd

------------------------------------------------------------------------
-- The last stage: a worker's `NULL`-typed parameters (the world, an erased
-- value) go from its signature and from every call to it
-- (`rc2/doc/null-params.md`, "Out of the worker's signature").

||| A `Rep` that is always C `NULL`: the world or an erased value.
nullRep : Rep -> Bool
nullRep (RNative ty) = nullTy ty
nullRep (RInlineNative ty) = nullTy ty
nullRep _ = False

||| A worker `synthesizeWorker` or `applyStructReturn` made (not a `%foreign`
||| one: `ffiWorkerPrefix`, whose C function takes the world for real).
isWorkerName : Name -> Bool
isWorkerName (MN s _) = Data.String.isPrefixOf workerPrefix s
isWorkerName _ = False

nullTyOf : Rep -> Maybe NativeTy
nullTyOf (RNative ty) = toMaybe (nullTy ty) ty
nullTyOf (RInlineNative ty) = toMaybe (nullTy ty) ty
nullTyOf _ = Nothing

||| The locals `e` passes at a `NULL`-typed position of a call to a worker,
||| with that position's type.
nullPassed : SortedMap LocalId NativeTy -> RCExp -> SortedMap LocalId NativeTy
nullPassed acc e =
    let acc' = case e of
                    RAppNameRep _ n argReps _ _ args =>
                        if isWorkerName n
                           then foldl (\m, (r, a) => case (nullTyOf r, a) of
                                                          (Just ty, RCLoc v) => insert v ty m
                                                          _ => m) acc (zip argReps args)
                           else acc
                    _ => acc
    in foldl nullPassed acc' (children e)

||| `e` without the arguments at a `NULL`-typed position of a call to a
||| worker, ownership aside: what is left for `nullHeldParams` to look at.
nullArgsGone : RCExp -> RCExp
nullArgsGone e =
    case mapChildren nullArgsGone e of
         e'@(RAppNameRep fc n argReps retRep postDrop args) =>
             if isWorkerName n && any nullRep argReps
                then let kept = filter (not . nullRep . fst) (zip argReps args)
                     in RAppNameRep fc n (map fst kept) retRep postDrop (map snd kept)
                                    {sameLen = trans (lengthMap kept) (sym (lengthMap kept))}
                else e'
         e' => e'

||| The boxed parameters of a function that only ever hold `NULL`: each is
||| passed at a `NULL`-typed position of a call to a worker, and otherwise
||| only `dup`'d and dropped. By `NullParams`' rule a local passed where the
||| world goes is the world, whoever calls the function, a closure too; an
||| erased position is `NULL`-typed only when every caller passes `NULL`.
nullHeldParams : List (LocalId, Rep) -> RCExp -> List (LocalId, NativeTy)
nullHeldParams args body =
    let passed = nullPassed empty body
        cands = mapMaybe (\(p, r) => case r of
                                          RBoxed => map (p,) (lookup p passed)
                                          _ => Nothing) args
        used = mentionedLocals (nullArgsGone (stripOwnership (fromList (map fst cands)) body))
    in filter (\(p, _) => not (contains (RCLoc p) used)) cands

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
         _ => withChildren e (map (continuesKeeping keep) (children e))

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

    dropIn : SortedMap Name (List (LocalId, NativeTy)) -> WorkerTable -> (Name, RCDef) -> (Name, RCDef)
    dropIn held table (n, MkRCFun args retRep isWorker body) =
        let ps = fromMaybe [] (lookup n held)
            args1 = retype ps args
            body1 = if null ps then body else stripOwnership (fromList (map fst ps)) body
            body2 = if null table then body1 else applyCallSiteRewriteBody table (fromList args1) Nothing True body1
            args2 = if isWorker && isWorkerName n then filter (not . nullRep . snd) args1 else args1
        in (n, MkRCFun args2 retRep isWorker (dropNullSlots (dropNullArgs (nativeBoundLocals args1 body2) body2)))
    dropIn _ table (n, MkRCError body) =
        let body1 = if null table then body else applyCallSiteRewriteBody table empty Nothing True body
        in (n, MkRCError (dropNullSlots (dropNullArgs (nativeBoundLocals [] body1) body1)))
    dropIn _ _ nd = nd
