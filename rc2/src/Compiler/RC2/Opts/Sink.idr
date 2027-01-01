||| Branch-local sinking: moves a `let`-bound value into every branch
||| arm that actually reads it (duplicating it there if more than one
||| does), dropping it everywhere else instead of computing it
||| unconditionally. Deliberately its own pass, not folded into
||| `Compiler.RC2.Opts.Loop` -- see `rc2/doc/branch-sinking.md` for the full
||| design rationale, algorithm, and pitfalls.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.Sink

import Compiler.RC2.Opts.LazyFold
import Compiler.RC2.RCExp
import Compiler.RC2.Util

import Core.TT

import Data.List
import Data.List1
import Data.SortedMap
import Data.SortedSet
import Data.Vect

%default covering

------------------------------------------------------------------------
-- Which locals a branch genuinely *reads* (see doc/branch-sinking.md's
-- "Classifying each arm" for why this differs from RCExp.idr's own
-- `freeLocalsR`).

||| Every `RCLocal` genuinely read anywhere in `e` -- like
||| `freeLocalsR`, but an `RDrop`/`RFree`/`RReleaseReuse` target is not
||| a "use" (see the section note above). Covers `RLoop`/`RLoopContinue`
||| since this pass runs after `Compiler.RC2.Opts.Loop`, and every node kind
||| through the generic clause below -- see doc/branch-sinking.md's
||| "Pipeline position".
export
genuinelyUsedR : RCExp -> SortedSet RCLocal
genuinelyUsedR (RV _ v) = singleton v
genuinelyUsedR (RAppName _ _ _ args) = fromList args
genuinelyUsedR (RUnderApp _ _ _ args) = fromList args
genuinelyUsedR (RDelay _ _ _ caps) = fromList caps
genuinelyUsedR (RApp _ _ c args) = fromList (c :: forget args)
genuinelyUsedR (RAppNameRep _ _ _ _ _ args) = fromList args
genuinelyUsedR (RLet _ var _ value body) =
    union (genuinelyUsedR value) (delete (RCLoc var) (genuinelyUsedR body))
genuinelyUsedR (RCon _ _ _ _ args _) = fromList args
genuinelyUsedR (ROp _ _ _ args _) = fromList (toList args)
genuinelyUsedR (RExtPrim _ _ _ args _) = fromList args
genuinelyUsedR (RStructGet _ structVar _ _) = singleton structVar
genuinelyUsedR (RForce _ _ v _) = singleton v
genuinelyUsedR (RStructSet _ structVar _ value _) = fromList [structVar, value]
genuinelyUsedR (RHole _ cell _) = singleton cell
genuinelyUsedR (RFill _ hole value _) = fromList [hole, value]
genuinelyUsedR (RCmpCase _ _ args _ t f) =
    union (fromList (toList args)) (union (genuinelyUsedR t) (genuinelyUsedR f))
genuinelyUsedR (RConCase _ sc alts mDef) =
    let altsUsed = map (\(MkRConAlt _ _ _ as body) =>
                          difference (genuinelyUsedR body) (fromList (map RCLoc as))) alts
        allUsed = maybe altsUsed (\d => genuinelyUsedR d :: altsUsed) mDef
    in insert sc (concat allUsed)
genuinelyUsedR (RConstCase _ sc alts mDef) =
    let altsUsed = map (\(MkRConstAlt _ body) => genuinelyUsedR body) alts
        allUsed = maybe altsUsed (\d => genuinelyUsedR d :: altsUsed) mDef
    in insert sc (concat allUsed)
genuinelyUsedR (RDup _ v _ body) = insert (RCLoc v) (genuinelyUsedR body)
genuinelyUsedR (RDrop _ _ body) = genuinelyUsedR body
genuinelyUsedR (RFree _ _ body) = genuinelyUsedR body
genuinelyUsedR (RReleaseReuse _ _ body) = genuinelyUsedR body
genuinelyUsedR (RReuseOffer _ sc dupOnShared dropOnUnique body) =
    union (insert (RCLoc sc) (fromList (map RCLoc dupOnShared) `union` fromList (map RCLoc dropOnUnique))) (genuinelyUsedR body)
genuinelyUsedR (RLoop _ _ initial _ body) = union (fromList initial) (genuinelyUsedR body)
genuinelyUsedR (RLoopContinue _ args postDrop) = union (fromList args) (fromList (map RCLoc postDrop))
-- Never looks inside an `RMemoize`, like `removeVarDrop` below.
genuinelyUsedR (RMemoize _ _ _ _) = empty
-- Every other node: its own positions through `nodeRefs` -- the single
-- source the `RCExp.idr` note names -- minus the kinds this walk does not
-- count (`PostDrop`/`ReuseFrom` repeat a position the node names
-- elsewhere; `DropOf`/`FreeOf`/`ReleaseOf` release rather than read),
-- plus every child. A node kind added later is covered without being
-- taught here: a kind the walk skips reads nothing, and a read the walk
-- misses would strip a `drop` the tree still needs.
genuinelyUsedR e = foldl union empty (map genuinelyUsedR (children e))
                    `union`
                    fromList (mapMaybe counts (nodeRefs e))
  where
    counts : (RefKind, RCLocal) -> Maybe RCLocal
    counts (PostDrop, l) = Nothing
    counts (ReuseFrom, l) = Nothing
    counts (DropOf, l) = Nothing
    counts (FreeOf, l) = Nothing
    counts (ReleaseOf, l) = Nothing
    counts (_, l) = Just l

||| Strips every occurrence of `var` from any `RDrop`'s own `vars` list
||| anywhere in `e` (removing the whole node if that empties it) --
||| only called once `genuinelyUsedR` confirms `var` is never read in
||| `e`. Walks the *whole* tree rather than just a leading-wrapper peel
||| -- this pass runs after both `Compiler.RC2.Opts.Reuse` and
||| `Compiler.RC2.Opts.Loop`, unlike e.g. `Compiler.RC2.Opts.ConAltNative`'s
||| shallower `peelWrappers` -- see doc/branch-sinking.md's "The
||| rewrite itself".
removeVarDrop : LocalId -> RCExp -> RCExp
removeVarDrop var (RLet fc v rep value body) = RLet fc v rep value (removeVarDrop var body)
removeVarDrop var (RDrop fc vars body) =
    let vars' = filter (/= var) vars
        body' = removeVarDrop var body
    in if null vars' then body' else RDrop fc vars' body'
-- Like `genuinelyUsedR`, never looks inside an `RMemoize`.
removeVarDrop _ e@(RMemoize {}) = e
removeVarDrop var e = mapChildren (removeVarDrop var) e

||| `Nothing` if `var` is genuinely read anywhere in `branch` (a
||| candidate for the *one* arm `value` sinks into); `Just` the
||| rewritten branch (its own stale `drop [var, ...]`, if any, stripped
||| -- unchanged otherwise) if `var` is never genuinely read there at
||| all.
stripIfUnused : LocalId -> RCExp -> Maybe RCExp
stripIfUnused var branch =
    if contains (RCLoc var) (genuinelyUsedR branch)
       then Nothing
       else Just (removeVarDrop var branch)

||| Every Boxed `RCLoc` operand `value` itself consumes by reading it (an
||| `ROp`'s or `RStructGet`'s `postDrop`, an `RAppName`'s Boxed args, an
||| `RCon` field not `dup`'d first). Each needs an explicit `drop` in every
||| arm `value` doesn't sink into. See doc/branch-sinking.md, "The rewrite
||| itself" (also why constant-shaped operands are excluded).
consumedOperands : SortedMap LocalId Rep -> RCExp -> List LocalId
consumedOperands reps = go []
  where
    boxedIds : List RCLocal -> List LocalId
    boxedIds = mapMaybe (\a => case localRepIn reps a of
                                     RBoxed => idOf a
                                     _ => Nothing)
    spend : List LocalId -> List LocalId -> List LocalId
    spend _ [] = []
    spend dupped (a :: as) =
      if a `elem` dupped then spend (delete a dupped) as else a :: spend dupped as
    go : List LocalId -> RCExp -> List LocalId
    -- A reference `value` itself `dup`'d earlier in this same chain is
    -- self-contained, not something the branch we don't sink into owes a
    -- compensating drop for; `spend` cancels one `dup` per occurrence, so
    -- an operand read twice after one `dup` still owes one drop.
    go dupped (ROp _ _ _ _ postDrop) = spend dupped postDrop
    go dupped (RStructGet _ _ _ postDrop) = spend dupped postDrop
    go dupped (RAppName _ _ _ args) = spend dupped (boxedIds args)
    go dupped (RCon _ _ _ _ args _) = spend dupped (boxedIds args)
    go dupped (RUnderApp _ _ _ args) = spend dupped (boxedIds args)
    go dupped (RDelay _ _ _ caps) = spend dupped (boxedIds caps)
    go dupped (RDup _ v extra cont) = go (replicate (S extra) v ++ dupped) cont
    go dupped (RDrop _ _ cont) = go dupped cont
    go dupped (RFree _ _ cont) = go dupped cont
    go dupped (RReleaseReuse _ _ cont) = go dupped cont
    go _ _ = []

||| Every local that already appears in some `RDrop` anywhere within
||| `e` -- `addOperandDrops` (below) needs this alongside
||| `genuinelyUsedR` to recognise an operand `branch` already owes a
||| drop for on its own (an RC-annotation-phase `drop` that predates
||| this sink, or one an *earlier* sink operation on a different `let`
||| already prepended to this same branch), not just one it still
||| reads. `genuinelyUsedR` alone can't see this: it deliberately
||| treats an `RDrop`'s own targets as not "read" (see that function's
||| own doc comment), so a second `addOperandDrops` call for a
||| *different* sunk `let` that happens to share an operand with the
||| first would sail straight past that guard and stack a second,
||| redundant `drop` for the same local on top -- a real double-drop
||| this pass produced from real idris2-lsp source (`Core.Normalise.
||| Eval.evalRef`'s own `evalOp` case block), caught by `rcexpr-lint`.
||| Same traversal shape as `genuinelyUsedR` itself, so the two agree
||| on every place a `RDrop` can turn up.
alreadyDropped : RCExp -> SortedSet LocalId
alreadyDropped (RDrop _ vars body) = union (fromList vars) (alreadyDropped body)
alreadyDropped (RMemoize {}) = empty
alreadyDropped e = foldMap alreadyDropped (children e)

||| Prefixes `branch` (already `var`-stripped by `stripIfUnused`) with
||| a `drop` for every one of `consumed` -- see `consumedOperands`'s
||| own doc comment. `Nothing` (fall back to not sinking) if one of
||| them is already read in `branch` (would risk a double-drop) *or*
||| already appears in some `RDrop` already present in `branch`
||| (`alreadyDropped`, above -- would risk stacking a second, redundant
||| drop on top of one `branch` already owes) -- both vanishingly
||| unlikely, costs nothing to guard against either. `Just branch`
||| unchanged when `consumed` is empty (the overwhelming common case).
addOperandDrops : FC -> List LocalId -> RCExp -> Maybe RCExp
addOperandDrops _ [] branch = Just branch
addOperandDrops fc consumed branch =
    if any (\op => contains (RCLoc op) (genuinelyUsedR branch) || contains op (alreadyDropped branch)) consumed
       then Nothing
       else Just (RDrop fc consumed branch)

------------------------------------------------------------------------
-- Deciding whether `value` itself is even a candidate to sink at all.

||| What `e` calls, after `acc`, if running it can do nothing but give its
||| result; `Nothing` if it may have an effect or trap. A node not listed
||| counts as one that may. See doc/branch-sinking.md, "Calls".
quiet : (acc : List Name) -> RCExp -> Maybe (List Name)
quiet acc e = case e of
    RAppName _ Nothing g _ => Just (g :: acc)
    ROp _ Nothing fn args _ => if opCannotFail fn (toList args) then Just acc else Nothing
    RV _ _ => Just acc
    RPrimVal _ _ => Just acc
    RErased _ => Just acc
    RCon _ _ _ _ _ _ => Just acc
    RUnderApp _ _ _ _ => Just acc
    RDelay _ _ _ _ => Just acc
    RHole _ _ _ => Just acc
    RFill _ _ _ _ => Just acc
    RLoopContinue _ _ _ => Just acc
    RLet _ _ _ _ _ => inside
    RCmpCase _ _ _ _ _ _ => inside
    RConCase _ _ _ _ => inside
    RConstCase _ _ _ _ => inside
    RDup _ _ _ _ => inside
    RDrop _ _ _ => inside
    RFree _ _ _ => inside
    RReleaseReuse _ _ _ => inside
    RReuseOffer _ _ _ _ _ => inside
    RLoop _ _ _ _ _ => inside
    RMemoize _ _ _ _ => inside
    _ => Nothing
  where
    inside : Maybe (List Name)
    inside = foldlM quiet acc (children e)

||| Whether `value`, under the leading `RDup`/`RDrop`/`RFree`/`RReleaseReuse`
||| wrappers `Compiler.RC2.Opts.Loop`'s `isInvariantExpr` also peels, is a
||| single node that may be left out on a path that does not read it: one
||| with no effect that cannot trap. `calm` says so of a call's callee. See
||| doc/branch-sinking.md, "Deciding whether `value` is even a candidate".
sinkEligible : (calm : Name -> Bool) -> RCExp -> Bool
sinkEligible _ (ROp _ Nothing fn args _) = opCannotFail fn (toList args)
sinkEligible _ (RCon _ _ _ _ _ Nothing) = True
sinkEligible calm (RAppName _ Nothing g _) = calm g
sinkEligible _ (RStructGet _ _ _ _) = True
sinkEligible _ (RUnderApp _ _ _ _) = True
sinkEligible _ (RDelay _ _ _ _) = True
sinkEligible calm (RDup _ _ _ cont) = sinkEligible calm cont
sinkEligible calm (RDrop _ _ cont) = sinkEligible calm cont
sinkEligible calm (RFree _ _ cont) = sinkEligible calm cont
sinkEligible calm (RReleaseReuse _ _ cont) = sinkEligible calm cont
sinkEligible _ _ = False

||| Whether `value`, under the wrappers `sinkEligible` peels, reads a field of
||| a C struct: memory that C code can write under another name.
readsStruct : RCExp -> Bool
readsStruct (RStructGet _ _ _ _) = True
readsStruct (RDup _ _ _ cont) = readsStruct cont
readsStruct (RDrop _ _ cont) = readsStruct cont
readsStruct (RFree _ _ cont) = readsStruct cont
readsStruct (RReleaseReuse _ _ cont) = readsStruct cont
readsStruct _ = False

||| Whether nothing between the start of `e` and its first branch may run C
||| code: no call, no write, and no release, which may run a finalizer. See
||| doc/branch-sinking.md, "Not sinking a struct read past C code".
noCBeforeBranch : RCExp -> Bool
noCBeforeBranch e = case e of
    RDup _ _ _ cont => noCBeforeBranch cont
    RLet _ _ _ value cont => onlyComputes value && noCBeforeBranch cont
    RCmpCase _ _ _ _ _ _ => True
    RConCase _ _ _ _ => True
    RConstCase _ _ _ _ => True
    _ => False
  where
    onlyComputes : RCExp -> Bool
    onlyComputes v = case v of
        RDup _ _ _ cont => onlyComputes cont
        RV _ _ => True
        RPrimVal _ _ => True
        RErased _ => True
        ROp _ Nothing _ _ _ => True
        RCon _ _ _ _ _ Nothing => True
        RUnderApp _ _ _ _ => True
        RDelay _ _ _ _ => True
        RStructGet _ _ _ _ => True
        _ => False

------------------------------------------------------------------------
-- The rewrite itself, per branch-node shape.

||| Whether `var` is itself one of the operands deciding which arm
||| runs -- an `RCmpCase`'s own comparison args, or an `RConCase`/
||| `RConstCase`'s own scrutinee. These are evaluated before any arm
||| runs, so sinking into one specific arm is structurally impossible
||| for them. See doc/branch-sinking.md's "`var` must not be the
||| branch's own deciding operand" (the `fib` miscompile this guards
||| against). `trySinkInto` checks this before ever calling
||| `trySinkIntoArms` below.
||| Also true if `value` itself (not just `var`, the name it would be
||| bound to) reads a deciding operand: that operand's own last owned
||| reference may be spent by evaluating the branch condition, so
||| moving `value`'s own read of it to after that point is just as
||| unsafe as `var` being the deciding operand outright.
isDecidingOperand : LocalId -> RCExp -> RCExp -> Bool
isDecidingOperand var value branch =
    let candidates = insert (RCLoc var) (genuinelyUsedR value)
        deciders = case branch of
                        RCmpCase _ _ args _ _ _ => fromList (toList args)
                        RConCase _ sc _ _ => singleton sc
                        RConstCase _ sc _ _ => singleton sc
                        _ => empty
    in not (null (intersection candidates deciders))

||| Classifies one single arm of `branch` for sinking `RLet _ var rep
||| value _`'s own binding: `Nothing` if `var` is genuinely read there
||| (this arm stays exactly as-is -- the caller re-wraps it in the
||| original `RLet`, see `sinkIntoBodies`'s/`trySinkIntoArms`'s own
||| `pick`), `Just` the rewritten arm (its own stale `drop [var, ...]`
||| stripped via `stripIfUnused`, plus a compensating `drop` for
||| `value`'s own `consumedOperands`, once `stripIfUnused` confirms
||| `var` unused there -- folding both fixes into one so every call
||| site below gets the leak fix for free) if `var` is never read at
||| all. The caller decides, from how many arms come back `Nothing` vs.
||| `Just`, whether sinking into all the `Nothing` arms is even
||| worthwhile as a whole (see `sinkIntoBodies`'s own doc comment).
||| `fc` is the *enclosing branch node's* own `FC`, needed since a
||| fresh `RDrop` needs one of its own and an arm's body isn't
||| necessarily a branch node to borrow one from.
stripForSink : LocalId -> FC -> List LocalId -> RCExp -> Maybe RCExp
stripForSink var fc consumed branch = stripIfUnused var branch >>= addOperandDrops fc consumed

||| `stripForSink` over every alt body plus the optional default body
||| of an `RConCase`/`RConstCase` -- shared since the two differ only
||| in alt shape (`MkRConAlt` vs `MkRConstAlt`), not in this logic.
|||
||| Sinks into *every* Used body at once (duplicating `value`'s own
||| computation into each one via `pick`'s fallback), not just a single
||| one -- unlike hoisting, this costs nothing at runtime: exactly one
||| arm ever runs per evaluation, so a value duplicated into N Used arms
||| still computes at most once per evaluation either way, the same as
||| it would sitting unconditionally before the whole branch. The only
||| real cost is code size, and `sinkEligible` already bounds `value` to
||| a single bare node, never an
||| arbitrarily large subtree, so that cost stays modest. `Nothing` in
||| exactly two cases: `usedCount == 0` (nothing to sink, `value` would
||| just vanish) or `usedCount == totalCount` (Used everywhere -- every
||| arm already needs it unconditionally, so duplicating buys nothing
||| and only bloats code size; leaving the original, single, pre-branch
||| computation in place is strictly better). See
||| doc/branch-sinking.md's "The rewrite itself" for the fuller
||| rationale.
sinkIntoBodies : FC -> LocalId -> Rep -> RCExp -> List LocalId -> List RCExp -> Maybe RCExp -> Maybe (List RCExp, Maybe RCExp)
sinkIntoBodies fc var rep value consumed altBodies mDefBody =
    let altStripped : List (RCExp, Maybe RCExp)
        altStripped = map (\body => (body, stripForSink var fc consumed body)) altBodies
        defStripped : Maybe (RCExp, Maybe RCExp)
        defStripped = map (\d => (d, stripForSink var fc consumed d)) mDefBody
        defResults : List (Maybe RCExp)
        defResults = case defStripped of
                          Nothing => []
                          Just (_, r) => [r]
        allResults : List (Maybe RCExp)
        allResults = map snd altStripped ++ defResults
        usedCount : Nat
        usedCount = length (filter isNothing allResults)
        totalCount : Nat
        totalCount = length allResults
        pick : (RCExp, Maybe RCExp) -> RCExp
        pick (orig, r) = fromMaybe (RLet fc var rep value orig) r
    in if usedCount == 0 || usedCount == totalCount
          then Nothing
          else Just (map pick altStripped, map pick defStripped)

trySinkIntoArms : SortedMap LocalId Rep -> LocalId -> Rep -> RCExp -> RCExp -> Maybe RCExp
trySinkIntoArms reps var rep value (RCmpCase fc op args pd t f) =
    let consumed = consumedOperands reps value
    in case (stripForSink var fc consumed t, stripForSink var fc consumed f) of
            (Nothing, Just f') => Just $ RCmpCase fc op args pd (RLet fc var rep value t) f'
            (Just t', Nothing) => Just $ RCmpCase fc op args pd t' (RLet fc var rep value f)
            _ => Nothing
trySinkIntoArms reps var rep value (RConCase fc sc alts mDef) =
    case sinkIntoBodies fc var rep value (consumedOperands reps value)
           (map (\(MkRConAlt _ _ _ _ body) => body) alts) mDef of
         Nothing => Nothing
         Just (bodies', defBody') =>
             Just $ mkConCase fc sc
               (zipWith (\alt, b => case alt of MkRConAlt n ci tag as _ => MkRConAlt n ci tag as b) alts bodies')
               defBody'
trySinkIntoArms reps var rep value (RConstCase fc sc alts mDef) =
    case sinkIntoBodies fc var rep value (consumedOperands reps value)
           (map (\(MkRConstAlt _ body) => body) alts) mDef of
         Nothing => Nothing
         Just (bodies', defBody') =>
             Just $ mkConstCase fc sc
               (zipWith (\alt, b => case alt of MkRConstAlt c _ => MkRConstAlt c b) alts bodies')
               defBody'
trySinkIntoArms _ _ _ _ _ = Nothing

||| Whether `value` reads `l`: sinking `value` past a wrapper that drops,
||| frees or offers `l` would move that read after `l`'s release. See
||| doc/branch-sinking.md's "Not sinking a read past its operand's drop".
readBy : RCExp -> RCLocal -> Bool
readBy value l = contains l (genuinelyUsedR value)

||| Sees through the same leading `RDup`/`RDrop`/`RFree`/
||| `RReleaseReuse`/`RReuseOffer` wrappers `stripIfUnused` does,
||| bailing (`Nothing`) if a wrapper's own target is `var` itself --
||| sinking must stop at `var`'s own death, not peel through it. See
||| doc/branch-sinking.md's "Not peeling through var's own death" for
||| the miscompile (`TestBuffer`) this guards against.
|||
||| Also sees through a leading `RLet` for an unrelated local `y` (left
||| in place -- only survives to this point if `y` itself couldn't be
||| sunk, see `applySinkExp`'s own doc comment), bailing if `y`'s own
||| value reads `var`, *or* if `y`'s own value and `value` (the thing
||| being sunk) share any free local -- `y`'s value may be the sole
||| remaining consumer of that shared local's last owned reference, so
||| sinking `value` past it would read a reference `y`'s own value
||| already spent. See "Sinking past an unrelated let". Then checks
||| `isDecidingOperand` (see its own doc comment) before
||| dispatching to `trySinkIntoArms`.
trySinkInto : SortedMap LocalId Rep -> LocalId -> Rep -> RCExp -> RCExp -> Maybe RCExp
trySinkInto reps var rep value (RDup fc v extra cont) =
    if v == var then Nothing else map (RDup fc v extra) (trySinkInto reps var rep value cont)
trySinkInto reps var rep value (RDrop fc vs cont) =
    if (var `elem` vs) || any (readBy value . RCLoc) vs then Nothing else map (RDrop fc vs) (trySinkInto reps var rep value cont)
trySinkInto reps var rep value (RFree fc v cont) =
    if v == var || readBy value (RCLoc v) then Nothing else map (RFree fc v) (trySinkInto reps var rep value cont)
trySinkInto reps var rep value (RReleaseReuse fc v cont) =
    if v == var || readBy value (RCLoc v) then Nothing else map (RReleaseReuse fc v) (trySinkInto reps var rep value cont)
trySinkInto reps var rep value (RReuseOffer fc sc dupOnShared dropOnUnique cont) =
    if (sc == var) || (var `elem` dupOnShared) || (var `elem` dropOnUnique)
         || any (readBy value . RCLoc) (sc :: dupOnShared ++ dropOnUnique)
       then Nothing
       else map (RReuseOffer fc sc dupOnShared dropOnUnique) (trySinkInto reps var rep value cont)
trySinkInto reps var rep value (RLet fc y repY valueY cont) =
    if contains (RCLoc var) (genuinelyUsedR valueY) || any (\l => contains l (genuinelyUsedR valueY)) (Prelude.toList (genuinelyUsedR value))
       then Nothing
       else map (RLet fc y repY valueY) (trySinkInto reps var rep value cont)
trySinkInto reps var rep value branch@(RCmpCase _ _ _ _ _ _) =
    if isDecidingOperand var value branch then Nothing else trySinkIntoArms reps var rep value branch
trySinkInto reps var rep value branch@(RConCase _ _ _ _) =
    if isDecidingOperand var value branch then Nothing else trySinkIntoArms reps var rep value branch
trySinkInto reps var rep value branch@(RConstCase _ _ _ _) =
    if isDecidingOperand var value branch then Nothing else trySinkIntoArms reps var rep value branch
trySinkInto _ _ _ _ _ = Nothing

------------------------------------------------------------------------
-- Whole-tree application.

||| Walks the whole tree innermost-first (an `RLet`'s own `body` is
||| fully sunk before trying to sink the `RLet` itself), and re-feeds a
||| successful sink back through itself so a chain of nested
||| single-use branches resolves in one pass with no fixed-point
||| driver -- always terminates, since each success strictly shrinks
||| the subtree `var`'s binding sits in. See doc/branch-sinking.md's
||| "Algorithm" and "Sinking arbitrarily deep, not just one level".
|||
||| `reps` threads which locals are known non-`RBoxed`, needed by
||| `consumedOperands` to tell a genuinely Boxed `RAppName` argument
||| from an already-native one -- same shape `Compiler.RC2.Opts.Loop`/
||| `Compiler.RC2.Opts.DualABI` already thread for the analogous reason.
||| Seeded empty (see `applySink` below), extended at every `RLet`
||| (its own declared `Rep`) and `RLoop` (its own `loopParams`).
applySinkExp : (calm : Name -> Bool) -> SortedMap LocalId Rep -> RCExp -> RCExp
applySinkExp calm reps (RLet fc var rep value body) =
    let value' = applySinkExp calm reps value
        reps' = insert var rep reps
        body' = applySinkExp calm reps' body
    in if sinkEligible calm value' && (not (readsStruct value') || noCBeforeBranch body')
          then case trySinkInto reps' var rep value' body' of
                    Just sunk => applySinkExp calm reps sunk
                    Nothing => RLet fc var rep value' body'
          else RLet fc var rep value' body'
applySinkExp calm reps (RLoop {sameLen} fc loopParams initial prologueDrop body) =
    RLoop fc loopParams initial prologueDrop (applySinkExp calm (foldl (\m, (i, r) => insert i r m) reps loopParams) body)
applySinkExp calm reps e = mapChildren (applySinkExp calm reps) e

||| Apply branch-local sinking to every definition of the program. Every
||| top-level argument is genuinely `RBoxed`, exactly `localRepIn`'s
||| own default for a missing id -- nothing to seed in `reps`.
export
applySink : List (Name, RCDef) -> List (Name, RCDef)
applySink defs =
    let defOf : SortedMap Name RCDef := fromList defs
        calm : Name -> Bool := \g => reachOnly quiet defOf [g]
        sink : RCExp -> RCExp := applySinkExp calm empty
    in map (\(n, d) => (n, case d of
                                MkRCFun args retRep isWorker body => MkRCFun args retRep isWorker (sink body)
                                MkRCError body => MkRCError (sink body)
                                _ => d)) defs

------------------------------------------------------------------------
-- Before ownership.

||| Builds a cell and does nothing else: no effect, no failure, and its operands
||| are only stored.
buildsOnly : RCExp -> Bool
buildsOnly (RCon _ _ _ _ (_ :: _) Nothing) = True
buildsOnly (RUnderApp _ _ _ (_ :: _)) = True
buildsOnly (RDelay _ _ _ _) = True
buildsOnly _ = False

||| Sink only the final cell. Its leading bindings can have effects.
sinkBuilt : RCExp -> RCExp
sinkBuilt (RLet fc var RBoxed value body) =
    let value' = sinkBuilt value
        body' = sinkBuilt body
        (wrap, cell) = bindings value'
        kept = RLet fc var RBoxed value' body'
    in if not (buildsOnly cell)
           then kept
           else maybe kept wrap (into cell body')
  where
    reads : RCExp -> Bool
    reads = mentionsLocal (RCLoc var)

    mutual
      ||| The arm with the cell made as late as it can be.
      place : RCExp -> RCExp -> RCExp
      place value arm = if reads arm then fromMaybe (RLet fc var RBoxed value arm) (into value arm) else arm

      ||| `Nothing` when the cell stays before `e`.
      into : RCExp -> RCExp -> Maybe RCExp
      into value (RLet fc' y rep v rest) = if reads v then Nothing else RLet fc' y rep v <$> into value rest
      into value (RCmpCase fc' op args postDrop t f) =
          if elem (RCLoc var) (toList args) || reads t == reads f then Nothing
             else Just (RCmpCase fc' op args postDrop (place value t) (place value f))
      into value (RConCase fc' sc alts mDef) =
          if sc == RCLoc var || not (some (map (\(MkRConAlt _ _ _ _ b) => b) alts) mDef) then Nothing
             else Just (mkConCase fc' sc (map (\(MkRConAlt n ci tag as b) => MkRConAlt n ci tag as (place value b)) alts)
                                  (map (place value) mDef))
      into value (RConstCase fc' sc alts mDef) =
          if sc == RCLoc var || not (some (map (\(MkRConstAlt _ b) => b) alts) mDef) then Nothing
             else Just (mkConstCase fc' sc (map (\(MkRConstAlt cs b) => MkRConstAlt cs (place value b)) alts)
                                    (map (place value) mDef))
      into _ _ = Nothing

      ||| Some branch reads the cell and some other one does not.
      some : List RCExp -> Maybe RCExp -> Bool
      some bodies mDef = let used = map reads (bodies ++ toList mDef) in any id used && not (all id used)
sinkBuilt e = mapChildren sinkBuilt e

export
sinkBuiltDef : RCDef -> RCDef
sinkBuiltDef (MkRCFun args retRep isWorker body) = MkRCFun args retRep isWorker (sinkBuilt body)
sinkBuiltDef d = d
