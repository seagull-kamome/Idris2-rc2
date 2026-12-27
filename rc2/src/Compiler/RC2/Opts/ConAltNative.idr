||| Caches a constructor-destructured field, read as a native operand
||| more than once, into a fresh native shadow instead of re-unboxing it
||| at every read. Never touches the field's own Boxed declaration or
||| its ownership decisions from `Compiler.RC2.RC`'s `annotate`/
||| `Compiler.RC2.Opts.Reuse`'s `resolveAlt` -- runs strictly after both (see
||| `RC2.idr`'s own `toRCDefs`) and only ever *adds* a wrapping
||| `RLet`+`RDrop` around the alt's own "core" (past any leading
||| ownership/reuse wrapper -- see `peelWrappers`). A field also read in
||| a genuinely separate Boxed context keeps that reference on the
||| original field id, sharing its identity via an ordinary dup/move
||| rather than reboxing the shadow fresh each time. See
||| `doc/con-alt-native.md` for the full design, algorithm, and
||| pitfalls.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.ConAltNative

import Compiler.RC2.RCExp
import Compiler.RC2.Types
import Compiler.RC2.Opts.NativeUse
import Compiler.RC2.Opts.Rewrite
import Compiler.RC2.Util

import Core.Context

import Data.List1
import Data.SortedMap
import Data.SortedSet
import Data.Vect

%default covering

||| Peel every leading `RDup`/`RDrop`/`RFree`/`RReleaseReuse`/
||| `RReuseOffer` node off an alt's own body, returning a rebuilding
||| function alongside the "core" underneath -- the only safe point to
||| insert a native shadow read, since inserting earlier runs ahead of
||| `Compiler.RC2.Opts.Reuse`'s own uniqueness check. See
||| `doc/con-alt-native.md`'s "Core: peeling..." section and "Bugs
||| found and fixed" #2 for the leak this fixes.
peelWrappers : RCExp -> (RCExp -> RCExp, RCExp)
peelWrappers (RDup fc v extra cont) =
    let (rebuild, core) = peelWrappers cont in (\c => RDup fc v extra (rebuild c), core)
peelWrappers (RDrop fc vs cont) =
    let (rebuild, core) = peelWrappers cont in (\c => RDrop fc vs (rebuild c), core)
peelWrappers (RFree fc v cont) =
    let (rebuild, core) = peelWrappers cont in (\c => RFree fc v (rebuild c), core)
peelWrappers (RReleaseReuse fc v cont) =
    let (rebuild, core) = peelWrappers cont in (\c => RReleaseReuse fc v (rebuild c), core)
peelWrappers (RReuseOffer fc sc dupOnShared dropOnUnique cont) =
    let (rebuild, core) = peelWrappers cont in (\c => RReuseOffer fc sc dupOnShared dropOnUnique (rebuild c), core)
peelWrappers e = (id, e)

------------------------------------------------------------------------
-- Reusing the original Boxed field for a surviving Boxed-context read,
-- instead of reboxing fresh. See `doc/con-alt-native.md`'s "Reusing
-- the original Boxed field for surviving Boxed-context reads".

||| Mirrors `NativeUse.idr`'s own `opNativeUsesThrough` walk, but rewrites
||| instead of collecting: once inside the `ROp` a native-`Rep` `RLet`'s
||| own `value` peels down to, redirect `fid`'s own occurrences in its
||| `args` to `sid`.
renameOpArgsThrough : (fid : LocalId) -> (sid : LocalId) -> RCExp -> RCExp
renameOpArgsThrough fid sid (ROp fc lazy op args postDrop) =
    ROp fc lazy op (map (\a => if a == RCLoc fid then RCLoc sid else a) args) postDrop
renameOpArgsThrough fid sid (RDup fc v extra cont) = RDup fc v extra (renameOpArgsThrough fid sid cont)
renameOpArgsThrough fid sid (RDrop fc vs cont) = RDrop fc vs (renameOpArgsThrough fid sid cont)
renameOpArgsThrough fid sid (RFree fc v cont) = RFree fc v (renameOpArgsThrough fid sid cont)
renameOpArgsThrough fid sid (RReleaseReuse fc v cont) = RReleaseReuse fc v (renameOpArgsThrough fid sid cont)
renameOpArgsThrough fid sid (RLet fc var rep value body) = RLet fc var rep value (renameOpArgsThrough fid sid body)
renameOpArgsThrough _ _ e = e

||| Mirrors `NativeUse.idr`'s own `nativeArgTypes` walk exactly, but rewrites
||| the native-context occurrences it finds instead of collecting their
||| types. Every Boxed-context occurrence of `fid` is left untouched
||| here -- `reannotateFieldOwnership` handles those next.
markNativeOccurrences : (fid : LocalId) -> (sid : LocalId) -> RCExp -> RCExp
markNativeOccurrences fid sid (RLet fc var rep value body) =
    let value' = case rep of
                      RBoxed => value
                      _ => renameOpArgsThrough fid sid value
    in RLet fc var rep (markNativeOccurrences fid sid value') (markNativeOccurrences fid sid body)
markNativeOccurrences fid sid (RCmpCase fc op args postDrop t f) =
    RCmpCase fc op (map (\a => if a == RCLoc fid then RCLoc sid else a) args) postDrop
             (markNativeOccurrences fid sid t) (markNativeOccurrences fid sid f)
markNativeOccurrences fid sid (RFill fc hole value postDrop) =
    RFill fc (if hole == RCLoc fid then RCLoc sid else hole) value postDrop
markNativeOccurrences fid sid (RDup fc v extra cont) = RDup fc v extra (markNativeOccurrences fid sid cont)
markNativeOccurrences fid sid (RDrop fc vs cont) = RDrop fc vs (markNativeOccurrences fid sid cont)
markNativeOccurrences fid sid (RFree fc v cont) = RFree fc v (markNativeOccurrences fid sid cont)
markNativeOccurrences fid sid (RReleaseReuse fc v cont) = RReleaseReuse fc v (markNativeOccurrences fid sid cont)
markNativeOccurrences fid sid (RReuseOffer fc sc dupOnShared dropOnUnique cont) =
    RReuseOffer fc sc dupOnShared dropOnUnique (markNativeOccurrences fid sid cont)
markNativeOccurrences fid sid (RConCase {ne} fc sc alts mDef) =
    RConCase {ne = nonEmptyMap ne} fc sc (map (\(MkRConAlt n ci tag as body) => MkRConAlt n ci tag as (markNativeOccurrences fid sid body)) alts)
                    (map (markNativeOccurrences fid sid) mDef)
markNativeOccurrences fid sid (RConstCase {ne} fc sc alts mDef) =
    RConstCase {ne = nonEmptyMap ne} fc sc (map (\(MkRConstAlt c body) => MkRConstAlt c (markNativeOccurrences fid sid body)) alts)
                      (map (markNativeOccurrences fid sid) mDef)
markNativeOccurrences _ _ e = e

||| How many `RDup`s an operand list needs for `fid`'s occurrences in
||| it: one per occurrence past the first if `fid` is still `owned`
||| (the first occurrence moves); every occurrence needs one if `fid`
||| is already spent. Same rule as `RC.idr`'s own `splitBorrows`,
||| specialised to a single local. Returns updated ownership alongside
||| the count.
countDupsNeeded : (fid : LocalId) -> Bool -> List RCLocal -> (Nat, Bool)
countDupsNeeded fid owned args =
    let occ = length (filter (== RCLoc fid) args)
    in case occ of
            0   => (0, owned)
            S k => if owned then (k, False) else (occ, False)

||| Nest `n` `RDup`s for `fid` around `e` -- `wrapDups`'s own
||| single-local, fixed-count specialisation.
wrapNDups : FC -> LocalId -> Nat -> RCExp -> RCExp
wrapNDups fc fid Z e = e
wrapNDups fc fid (S k) e = RDup fc fid 0 (wrapNDups fc fid k e)

-- `reannotateFieldOwnership`/`finalizeBranch` are mutually recursive
-- (three of `reannotateFieldOwnership`'s own case clauses call
-- `finalizeBranch`, which calls back into it) -- forward-declared here
-- to avoid a `mutual` block, the same technique `RCExp.idr` uses for
-- its own `RCLocal`/`IsAnyConstLocal`.
|||
||| Process one branch arm independently: rebuild ownership via
||| `reannotateFieldOwnership`, then drop `fid` if it comes back still
||| un-consumed (mirrors `RC.idr`'s own `branchBody`). Checks
||| `reannotateFieldOwnership`'s own result *after the fact*, not a
||| `freeLocalsR` lookahead -- that cannot see a native-context
||| occurrence already redirected away, and would wrongly conclude a
||| still-live shadowed field needs dropping. See
||| `doc/con-alt-native.md`'s "Reusing the original Boxed field..."
||| section, bug #2.
finalizeBranch : (fid : LocalId) -> Bool -> RCExp -> RCExp

||| Rebuild ownership for exactly `fid`, from scratch, over a body
||| whose every remaining occurrence is a genuine Boxed-context read
||| (native-context ones were already redirected by
||| `markNativeOccurrences`, stale bookkeeping already cleared by
||| `stripOwnership`). Same "first occurrence moves, later ones dup"
||| rule as `RC.idr`'s own `annotate`/`splitBorrows`/`branchBody`,
||| specialised to a single local (`owned : Bool`). Never touches any
||| other local's own ownership node.
reannotateFieldOwnership : (fid : LocalId) -> Bool -> RCExp -> (Bool, RCExp)
reannotateFieldOwnership fid owned (RV fc v) =
    if v == RCLoc fid
       then if owned then (False, RV fc v) else (False, RDup fc fid 0 (RV fc v))
       else (owned, RV fc v)
reannotateFieldOwnership fid owned (RAppName fc lazy n args) =
    let (nDups, owned') = countDupsNeeded fid owned args
    in (owned', wrapNDups fc fid nDups (RAppName fc lazy n args))
reannotateFieldOwnership fid owned (RUnderApp fc n missing args) =
    let (nDups, owned') = countDupsNeeded fid owned args
    in (owned', wrapNDups fc fid nDups (RUnderApp fc n missing args))
reannotateFieldOwnership fid owned (RDelay fc lr n caps) =
    let (nDups, owned') = countDupsNeeded fid owned caps
    in (owned', wrapNDups fc fid nDups (RDelay fc lr n caps))
reannotateFieldOwnership fid owned (RApp fc lazy c args) =
    let (nDups, owned') = countDupsNeeded fid owned (c :: forget args)
    in (owned', wrapNDups fc fid nDups (RApp fc lazy c args))
reannotateFieldOwnership fid owned (RLet fc var rep value body) =
    -- Mirrors RC.idr's own `annotate`/`borrowVal`: whether `fid` is
    -- still needed in `body` is decided *before* `value` is processed,
    -- so a protecting `dup` always runs ahead of any use that could
    -- free the object (see `doc/con-alt-native.md`'s "Reusing the
    -- original Boxed field..." section, bug #1). `usedInBody` is
    -- checked against `body` *after* `markNativeOccurrences` already
    -- redirected native occurrences away, so it only ever means
    -- "genuinely still read Boxed".
    let usedInBody = mentionsLocal (RCLoc fid) body
        ownedForValue = owned && not usedInBody
        (ownedAfterValue, value') = reannotateFieldOwnership fid ownedForValue value
        -- If `body` doesn't need `fid`, thread `value`'s own result
        -- through rather than recomputing from `owned` -- unlike
        -- RC.idr's own `borrowVal`, `value` here can resolve zero
        -- occurrences of `fid` at all.
        ownedForBody = if usedInBody then owned else ownedAfterValue
        (ownedAfter, body') = reannotateFieldOwnership fid ownedForBody body
    in (ownedAfter, RLet fc var rep value' body')
reannotateFieldOwnership fid owned (RCon fc n ci tag args reuseFrom) =
    let (nDups, owned') = countDupsNeeded fid owned args
    in (owned', wrapNDups fc fid nDups (RCon fc n ci tag args reuseFrom))
reannotateFieldOwnership fid owned (ROp fc lazy op args postDrop) =
    -- Every occurrence needs its own drop once the op is done reading
    -- it, dup'd or moved-in alike (RC.idr's own `boxedOperands`
    -- doesn't consult ownership either, for the same reason).
    let argsList = toList args
        occ = length (filter (== RCLoc fid) argsList)
        (nDups, owned') = countDupsNeeded fid owned argsList
        postDrop' = postDrop ++ List.replicate occ fid
    in (owned', wrapNDups fc fid nDups (ROp fc lazy op args postDrop'))
-- Mirrors the ROp case above exactly, primitive-agnostic -- see
-- doc/c-struct-support.md's "Why a dedicated node".
reannotateFieldOwnership fid owned (RExtPrim fc lazy p args postDrop) =
    let occ = length (filter (== RCLoc fid) args)
        (nDups, owned') = countDupsNeeded fid owned args
        postDrop' = postDrop ++ List.replicate occ fid
    in (owned', wrapNDups fc fid nDups (RExtPrim fc lazy p args postDrop'))
reannotateFieldOwnership fid owned (RStructGet fc structVar sf postDrop) =
    let isField = structVar == RCLoc fid
        dropHere = isField && owned
        owned' = if isField then False else owned
        postDrop' = if dropHere then postDrop ++ [fid] else postDrop
    in (owned', RStructGet fc structVar sf postDrop')
reannotateFieldOwnership fid owned (RForce fc lr v postDrop) =
    let isField = v == RCLoc fid
        dropHere = isField && owned
        owned' = if isField then False else owned
        postDrop' = if dropHere then postDrop ++ [fid] else postDrop
    in (owned', RForce fc lr v postDrop')
reannotateFieldOwnership fid owned (RStructSet fc structVar sf value postDrop) =
    let scField = structVar == RCLoc fid
        valField = value == RCLoc fid
        dropSc = scField && owned
        owned1 = if scField then False else owned
        dropVal = valField && owned1
        owned2 = if valField then False else owned1
        postDrop' = postDrop ++ (if dropSc then [fid] else [])
                             ++ (if dropVal then [fid] else [])
    in (owned2, RStructSet fc structVar sf value postDrop')
-- Every branch case below returns `False` unconditionally --
-- `finalizeBranch` leaves `fid` fully consumed on every arm it
-- processes, so it's provably spent regardless of which arm runs.
-- Returning the pre-branch `owned` here would double-drop -- see
-- `doc/con-alt-native.md`'s "Reusing the original Boxed field..."
-- section, bug #2.
-- `value` is consumed like an `RCon` field; `hole` is a native operand,
-- which `markNativeOccurrences` has redirected, like an `RCmpCase`'s.
reannotateFieldOwnership fid owned (RFill fc hole value postDrop) =
    let (nDups, owned1) = countDupsNeeded fid owned [value]
    in (owned1, wrapNDups fc fid nDups (RFill fc hole value postDrop))
reannotateFieldOwnership fid owned (RCmpCase fc op args postDrop t f) =
    -- markNativeOccurrences already redirected every native-context
    -- occurrence in `args` to the shadow id -- args is left untouched
    -- here (fid genuinely shouldn't still appear in it).
    (False, RCmpCase fc op args postDrop (finalizeBranch fid owned t) (finalizeBranch fid owned f))
reannotateFieldOwnership fid owned (RConCase {ne} fc sc alts mDef) =
    -- The scrutinee is only borrowed, never consumed, except by an
    -- alt matching a NIL/NOTHING/ZERO/UNIT-style constructor (RC.idr's
    -- own `annotateConAlt`): every other alt, and the default, still
    -- owns `fid` and must drop it itself. See `doc/con-alt-native.md`'s
    -- "Bugs found and fixed" #4.
    (False, RConCase {ne = nonEmptyMap ne} fc sc
        (map (\(MkRConAlt n ci tag as body) =>
                 let erased = isNullCon ci
                     ownedHere = if erased && sc == RCLoc fid then False else owned
                 in MkRConAlt n ci tag as (finalizeBranch fid ownedHere body)) alts)
        (map (finalizeBranch fid owned) mDef))
reannotateFieldOwnership fid owned (RConstCase {ne} fc sc alts mDef) =
    -- A constant case only reads `sc` (Emit's `emitConstCaseInto`):
    -- it consumes no reference, so `fid` stays owned in every alt.
    (False, RConstCase {ne = nonEmptyMap ne} fc sc
        (map (\(MkRConstAlt c body) => MkRConstAlt c (finalizeBranch fid owned body)) alts)
        (map (finalizeBranch fid owned) mDef))
reannotateFieldOwnership fid owned (RDup fc v extra cont) =
    let (o, cont') = reannotateFieldOwnership fid owned cont in (o, RDup fc v extra cont')
reannotateFieldOwnership fid owned (RDrop fc vs cont) =
    let (o, cont') = reannotateFieldOwnership fid owned cont in (o, RDrop fc vs cont')
reannotateFieldOwnership fid owned (RFree fc v cont) =
    let (o, cont') = reannotateFieldOwnership fid owned cont in (o, RFree fc v cont')
reannotateFieldOwnership fid owned (RReleaseReuse fc v cont) =
    let (o, cont') = reannotateFieldOwnership fid owned cont in (o, RReleaseReuse fc v cont')
reannotateFieldOwnership fid owned (RReuseOffer fc sc dupOnShared dropOnUnique cont) =
    let (o, cont') = reannotateFieldOwnership fid owned cont in (o, RReuseOffer fc sc dupOnShared dropOnUnique cont')
-- RPrimVal/RErased/RCrash carry no locals; RLoop/RLoopContinue/
-- RAppNameRep never appear here in practice (this pass runs strictly
-- before Compiler.RC2.Opts.Loop/MutualLoop/DualABI ever produce one, same
-- reasoning as applyConAltNativeExp's own catch-all below).
reannotateFieldOwnership _ owned e = (owned, e)

finalizeBranch fid owned body =
    let (ownedAfter, body') = reannotateFieldOwnership fid owned body
    in if ownedAfter then RDrop emptyFC [fid] body' else body'

||| Promote whichever of `argIds` (one alt's own destructured fields)
||| `nativeArgType` finds read as a native-context operand, somewhere
||| in this alt's own "core" (past every leading wrapper, see
||| `peelWrappers`) -- same eligibility question as
||| `Compiler.RC2.Opts.Loop`'s own `applyLoop`. Wraps `core` in one `RLet`
||| per promoted field, reading the original field natively into a
||| fresh shadow; a field with no surviving Boxed-context use gets an
||| unconditional `RDrop` right after, otherwise its remaining
||| Boxed-context ownership is rebuilt from scratch instead of
||| reboxing fresh each time. See `doc/con-alt-native.md`'s "Design"
||| section.
shadowAltFields : Maybe Strict -> (imm : SortedSet RCLocal) -> (nextId : Int) -> List LocalId -> RCExp -> (Int, RCExp)
shadowAltFields strict imm nextId argIds body =
    let (rebuild, core) = peelWrappers body
        -- `nativeArgTypeBatch` walks `core` once for every one of
        -- `argIds` together, rather than once per field via
        -- `nativeArgType` -- see
        -- `Compiler.RC2.Opts.CalleeTable.callArgOrOpNativeTy`'s own "Batched,
        -- multi-id native-type analysis" section.
        foundTypes = nativeArgTypeBatch strict argIds core
        eligible : List (LocalId, PrimType)
        eligible = mapMaybe (\p => map (p,) (lookup p foundTypes)) argIds
    in case eligible of
            [] => (nextId, body)
            _ =>
              let shadowed : List (LocalId, LocalId, PrimType)
                  shadowed = assignShadowIds nextId eligible
                  wrappedCore : RCExp
                  wrappedCore = foldr (shadowOneField imm) core shadowed
                  -- A leading wrapper can hold a stale `dup` of a shadowed
                  -- field too: annotate's, for a first read redirected
                  -- to the shadow. `shadowOneField` rebuilds that field's
                  -- ownership from fully owned, so it must go as well.
                  rebuild' : RCExp -> RCExp
                  rebuild' = fst (peelWrappers (stripLeading (fromList (map fst eligible)) empty body))
              in (nextId + cast (length eligible), rebuild' wrappedCore)
  where
    -- `owned`: fields whose one owned reference the wrappers already
    -- established, by a `reuseOffer` (its `dupOnShared`) or by the first
    -- `dup` that moves the field out of a scrutinee dropped whole. Any
    -- further leading `dup` of such a field is the stale kind.
    stripLeading : SortedSet LocalId -> SortedSet LocalId -> RCExp -> RCExp
    stripLeading ids owned (RDup fc v extra cont) =
        if not (contains v ids) then RDup fc v extra (stripLeading ids owned cont)
        else if contains v owned then stripLeading ids owned cont
        else RDup fc v 0 (stripLeading ids (insert v owned) cont)
    stripLeading ids owned (RDrop fc vs cont) = RDrop fc vs (stripLeading ids owned cont)
    stripLeading ids owned (RFree fc v cont) = RFree fc v (stripLeading ids owned cont)
    stripLeading ids owned (RReleaseReuse fc v cont) = RReleaseReuse fc v (stripLeading ids owned cont)
    stripLeading ids owned (RReuseOffer fc sc dupOnShared dropOnUnique cont) =
        let owned' = foldl (\s, v => if contains v ids then insert v s else s) owned dupOnShared
        in RReuseOffer fc sc dupOnShared dropOnUnique (stripLeading ids owned' cont)
    stripLeading _ _ e = e

    ||| Wrap `acc` with `p`'s own shadow `RLet`: clear `p`'s stale
    ||| ownership (`stripOwnership`), redirect native-context
    ||| occurrences to `sid` (`markNativeOccurrences`), then rebuild
    ||| ownership for whatever Boxed-context occurrences remain
    ||| (`reannotateFieldOwnership`, starting fully owned -- true here
    ||| since `core` is past every leading wrapper).
    shadowOneField : SortedSet RCLocal -> (LocalId, LocalId, PrimType) -> RCExp -> RCExp
    shadowOneField imm (p, sid, ty) acc =
        let stripped = stripOwnership (SortedSet.singleton p) acc
            marked = markNativeOccurrences p sid stripped
            -- An always-unboxed field (`Types.typedConstScrutinees`) has no
            -- reference to own: nothing to re-derive, nothing to drop.
            (needsDrop, reAnnotated) = if contains (RCLoc p) imm then (False, marked)
                                       else reannotateFieldOwnership p True marked
        in RLet emptyFC sid (RNative (TPrim ty)) (RV emptyFC (RCLoc p))
             (if needsDrop then RDrop emptyFC [p] reAnnotated else reAnnotated)

||| Walks the whole tree (an `RConCase` can appear anywhere, not just
||| tail position), threading a single fresh-id counter so every
||| promoted field gets its own distinct shadow id -- same style
||| `Compiler.RC2.Opts.Loop`'s own `applyLoop` uses for its own
||| (function-scoped) shadow ids.
applyConAltNativeExp : Maybe Strict -> (imm : SortedSet RCLocal) -> (nextId : Int) -> RCExp -> (Int, RCExp)
applyConAltNativeExp strict imm nextId (RLet fc var rep value body) =
    let (nextId1, value') = applyConAltNativeExp strict imm nextId value
        (nextId2, body') = applyConAltNativeExp strict imm nextId1 body
    in (nextId2, RLet fc var rep value' body')
applyConAltNativeExp strict imm nextId (RCmpCase fc op args postDrop t f) =
    let (nextId1, t') = applyConAltNativeExp strict imm nextId t
        (nextId2, f') = applyConAltNativeExp strict imm nextId1 f
    in (nextId2, RCmpCase fc op args postDrop t' f')
applyConAltNativeExp strict imm nextId (RConCase fc sc alts mDef) =
    let (nextId1, alts') = goAlts nextId alts
        (nextId2, mDef') = goMaybe nextId1 mDef
    in (nextId2, mkConCase fc sc alts' mDef')
  where
    -- Recurse into this alt's own body first (promoting any more
    -- deeply nested alt's own fields), then promote this alt's own
    -- fields -- the two are independent (disjoint id namespaces,
    -- `nativeArgType`'s own scan only ever looks for a *specific* id's
    -- own uses), so the order between them only affects which shadow
    -- ids end up numerically first.
    goAlt : Int -> RConAlt -> (Int, RConAlt)
    goAlt n (MkRConAlt name ci tag args body) =
        let (n1, body1) = applyConAltNativeExp strict imm n body
            -- `strictnative`: only as far as the constructor's declared field types show
            altStrict = fieldStrict strict name args
            (n2, body2) = shadowAltFields altStrict imm n1 args body1
        in (n2, MkRConAlt name ci tag args body2)
    goAlts : Int -> List RConAlt -> (Int, List RConAlt)
    goAlts n [] = (n, [])
    goAlts n (a :: rest) =
        let (n1, a') = goAlt n a
            (n2, rest') = goAlts n1 rest
        in (n2, a' :: rest')
    goMaybe : Int -> Maybe RCExp -> (Int, Maybe RCExp)
    goMaybe n Nothing = (n, Nothing)
    goMaybe n (Just e) = let (n', e') = applyConAltNativeExp strict imm n e in (n', Just e')
applyConAltNativeExp strict imm nextId (RConstCase fc sc alts mDef) =
    let (nextId1, alts') = goAlts nextId alts
        (nextId2, mDef') = goMaybe nextId1 mDef
    in (nextId2, mkConstCase fc sc alts' mDef')
  where
    goAlts : Int -> List RConstAlt -> (Int, List RConstAlt)
    goAlts n [] = (n, [])
    goAlts n (MkRConstAlt c body :: rest) =
        let (n1, body') = applyConAltNativeExp strict imm n body
            (n2, rest') = goAlts n1 rest
        in (n2, MkRConstAlt c body' :: rest')
    goMaybe : Int -> Maybe RCExp -> (Int, Maybe RCExp)
    goMaybe n Nothing = (n, Nothing)
    goMaybe n (Just e) = let (n', e') = applyConAltNativeExp strict imm n e in (n', Just e')
applyConAltNativeExp strict imm nextId (RDup fc v extra body) =
    let (n, body') = applyConAltNativeExp strict imm nextId body in (n, RDup fc v extra body')
applyConAltNativeExp strict imm nextId (RDrop fc vs body) =
    let (n, body') = applyConAltNativeExp strict imm nextId body in (n, RDrop fc vs body')
applyConAltNativeExp strict imm nextId (RFree fc v body) =
    let (n, body') = applyConAltNativeExp strict imm nextId body in (n, RFree fc v body')
applyConAltNativeExp strict imm nextId (RReleaseReuse fc v body) =
    let (n, body') = applyConAltNativeExp strict imm nextId body in (n, RReleaseReuse fc v body')
applyConAltNativeExp strict imm nextId (RReuseOffer fc sc dupOnShared dropOnUnique body) =
    let (n, body') = applyConAltNativeExp strict imm nextId body in (n, RReuseOffer fc sc dupOnShared dropOnUnique body')
applyConAltNativeExp strict imm nextId (RMemoize fc name rep body) =
    let (n, body') = applyConAltNativeExp strict imm nextId body in (n, RMemoize fc name rep body')
-- Every other shape (RV, RAppName, RUnderApp, RApp, RCon, ROp,
-- RExtPrim, RPrimVal, RErased, RCrash, RLoopContinue, RAppNameRep,
-- RStructGet, RStructSet -- and RLoop, though this pass runs strictly
-- before Compiler.RC2.Opts.Loop/MutualLoop ever produce one, see RC2.idr's
-- own toRCDefs): no further RCExp to recurse into.
applyConAltNativeExp strict imm nextId e = (nextId, e)

||| Apply constructor-destructured-field native shadowing to one
||| top-level definition. Fresh shadow ids are pulled from the shared,
||| whole-compile `VarId` counter (`Compiler.RC2.Util`) instead of a
||| local scan for the current highest id in use: by the time this
||| stage runs, `VarId`'s current value is already past every id used
||| anywhere in the program (this definition's own included -- that
||| counter is exactly what assigned them, all the way back in
||| `Compiler.RC2.RC.normalizeDef`), so simply reading it is already
||| a safe starting point. `applyConAltNativeExp` itself is unchanged apart from `imm`:
||| still one small `Int` counter threaded purely through its own
||| return values -- only where that counter's *starting* value comes
||| from, and where its *final* value goes, changed.
export
applyConAltNative : {auto v : Ref VarId Int} -> Maybe Strict -> (fieldCase : Bool) -> RCDef -> Core RCDef
applyConAltNative strict fc (MkRCFun args retRep isWorker body) = do
    nextId <- get VarId
    let (nextId', body') = applyConAltNativeExp strict (if fc then typedConstScrutinees body else empty) nextId body
    put VarId nextId'
    pure $ MkRCFun args retRep isWorker body'
applyConAltNative strict fc (MkRCError body) = do
    nextId <- get VarId
    let (nextId', body') = applyConAltNativeExp strict (if fc then typedConstScrutinees body else empty) nextId body
    put VarId nextId'
    pure $ MkRCError body'
applyConAltNative _ _ d@(MkRCCon _ _ _) = pure d
applyConAltNative _ _ d@(MkRCForeign _ _ _) = pure d
