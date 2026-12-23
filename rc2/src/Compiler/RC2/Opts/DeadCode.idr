||| Whole-program mark-and-sweep dead-code elimination, run after `DualABI`
||| and the reuse re-check and before `PushDown`, `DupMerge`, `LeafTail`,
||| `DeadVars` and `FunDedup` (`toRCDefs`). See `rc2/doc/dead-code-elim.md`'s
||| "Motivation" for why upstream's own reachability analysis (fixed
||| before any rc2 pass runs) can leave a definition genuinely dead only
||| after `Inline`/`DualABI` rewrite it (confirmed via
||| `rc2/tests/Test114Inline/DeadCodeInline.idr`), and its "Scope" section for
||| why only `MkRCFun` is ever pruned here -- an unreferenced `MkRCForeign` is
||| kept (its header and libraries are still needed by the inlined calls) and left out of
||| the C file by `Compiler.RC2.Emit` instead, unless no call of it is left at all; `MkRCCon`/`MkRCError` simply aren't a currently-observed
||| source of dead code.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.DeadCode

import Compiler.RC2.RCExp

import Core.Name

import Data.SortedMap
import Data.SortedSet

%default covering

||| Every `defs`-keyed function `Name` reachability follows from a def
||| -- a direct call (`RAppName`/`RAppNameRep`), a closure-building
||| reference (`RUnderApp`), or a `ConstFold`-folded closure
||| (`RCConstPartial`). Just the `Name` callbacks of `RCExp.idr`'s own
||| exhaustive `foldRCNamesD`, so a new `RCExp` constructor forces one
||| update there, not one here too. `RCon`/`RCConstCon`'s own `Name` (a
||| *constructor*, a different namespace from `defs`'s function-name
||| keys), `RExtPrim`'s `Name` (a fixed primitive whitelist), and
||| `RAppFFIInline` (no `Name` at all) are deliberately left out.
|||
||| Collected as a `List Name` (a plain append per node) and turned into a
||| set once at the end: a `SortedSet` monoid unions at every node, which
||| was the dominant cost of every `pruneDeadDefsCached` round.
export
usedFunctionNamesD : RCDef -> SortedSet Name
usedFunctionNamesD d =
    SortedSet.fromList $ foldRCNamesD {m = List Name} ({ onAppName      := \n, _ => [n]
                                                       , onAppNameRep   := \n => [n]
                                                       , onUnderApp     := \n => [n]
                                                       , onConstClosure := \n => [n]
                                                       } noRCNames) d

||| The `%foreign` definitions by their conventions, the only thing a spliced call
||| (`RAppFFIInline`) says of the foreign it calls (doc/dead-code-elim.md, "A `%foreign`
||| in a branch not taken").
ForeignsByCcs : Type
ForeignsByCcs = SortedMap (List String) (List Name)

foreignsByCcs : List (Name, RCDef) -> ForeignsByCcs
foreignsByCcs = foldl add empty
  where
    add : ForeignsByCcs -> (Name, RCDef) -> ForeignsByCcs
    add m (n, MkRCForeign ccs _ _) = insertWith (++) ccs [n] m
    add m _ = m

||| `usedFunctionNamesD`, and the foreigns `d` splices a call of.
refsWith : ForeignsByCcs -> RCDef -> SortedSet Name
refsWith byCcs d@(MkRCFun _ _ _ b) =
    foldl (flip insert) (usedFunctionNamesD d) (concatMap (\c => concat (lookup c byCcs)) (ccsOf b))
  where
    ccsOf : RCExp -> List (List String)
    ccsOf (RAppFFIInline _ ccs _ _ _ _) = [ccs]
    ccsOf e = concatMap ccsOf (children e)
refsWith _ d = usedFunctionNamesD d

||| Standard worklist mark phase (`doc/dead-code-elim.md`'s "The sweep:
||| `pruneDeadDefs`"): `seen` starts as `roots` and grows by following
||| `refsWith` transitively -- a single pass suffices for the
||| whole transitive closure, no fixpoint loop needed.
markReachable : ForeignsByCcs -> SortedMap Name RCDef -> List Name -> SortedSet Name -> SortedSet Name
markReachable byCcs table [] seen = seen
markReachable byCcs table (n :: ns) seen =
    case lookup n table of
         Nothing => markReachable byCcs table ns seen
         Just d =>
             let refs = Prelude.toList (refsWith byCcs d)
                 new = filter (\r => not (contains r seen)) refs
                 seen' = foldl (flip insert) seen new
             in markReachable byCcs table (new ++ ns) seen'

||| Per-name `usedFunctionNamesD`, for a caller that prunes the same
||| program repeatedly and knows which definitions actually changed
||| since last time -- see `pruneDeadDefsCached`.
public export
RefCache : Type
RefCache = SortedMap Name (SortedSet Name)

||| `usedFunctionNamesD d` for `n`, reusing `cache`'s own entry unless
||| `dirty` says `n`'s body changed since that entry was made (or there
||| is no entry yet). Returns the entry alongside the cache it should
||| be remembered in.
refsOf : ForeignsByCcs -> RefCache -> SortedSet Name -> Name -> RCDef -> (SortedSet Name, RefCache)
refsOf byCcs cache dirty n d =
    case lookup n cache of
         Just s => if contains n dirty then recompute else (s, cache)
         Nothing => recompute
  where
    recompute : (SortedSet Name, RefCache)
    recompute = let s = refsWith byCcs d in (s, insert n s cache)

||| `markReachable` threading a `RefCache` (see `refsOf`): identical
||| walk, except a definition whose body hasn't changed since it was
||| last visited doesn't get re-walked to re-derive the same reference
||| set. Only definitions the mark phase actually reaches ever enter the
||| cache, so an unreachable one costs nothing here either.
markReachableCached : ForeignsByCcs -> RefCache -> SortedSet Name -> SortedMap Name RCDef -> List Name -> SortedSet Name -> (SortedSet Name, RefCache)
markReachableCached byCcs cache dirty table [] seen = (seen, cache)
markReachableCached byCcs cache dirty table (n :: ns) seen =
    case lookup n table of
         Nothing => markReachableCached byCcs cache dirty table ns seen
         Just d =>
             let (refs, cache') = refsOf byCcs cache dirty n d
                 new = filter (\r => not (contains r seen)) (Prelude.toList refs)
                 seen' = foldl (flip insert) seen new
             in markReachableCached byCcs cache' dirty table (new ++ ns) seen'

||| The sweep: a `MkRCFun` or a `MkRCForeign` survives when `reachable` says so,
||| everything else unconditionally (see this module's own header note). Shared by both
||| `pruneDeadDefs` and `pruneDeadDefsCached`, which differ only in how `reachable` is
||| derived.
sweep : SortedSet Name -> List (Name, RCDef) -> List (Name, RCDef)
sweep reachable = filter keep
  where
    keep : (Name, RCDef) -> Bool
    keep (n, MkRCFun _ _ _ _) = contains n reachable
    keep (n, MkRCForeign _ _ _) = contains n reachable
    keep _ = True

||| Drops every `MkRCFun` entry not transitively reachable from `roots`
||| (typically `main`'s well-known entry name plus any `%export`ed
||| names -- see `Compiler.RC2.RC2`'s own call site), and every `MkRCForeign`
||| nothing calls (`sweep`). `MkRCCon`/`MkRCError` are always kept (see this
||| module's own header note). Order-preserving: `Compiler.RC2.Emit`'s own forward-
||| declaration order depends on it.
export
pruneDeadDefs : (roots : List Name) -> List (Name, RCDef) -> List (Name, RCDef)
pruneDeadDefs roots defs =
    let table = SortedMap.fromList defs
        reachable = markReachable (foreignsByCcs defs) table roots (SortedSet.fromList roots)
    in sweep reachable defs

||| `pruneDeadDefs` for a caller pruning the same program over and over
||| -- `Compiler.RC2.Opts.LateInline`'s own fixpoint loop, which re-prunes
||| every round -- reusing a `RefCache` across those calls so that only
||| definitions `dirty` names as actually rewritten since the last call
||| get their reference set re-derived. Everything else about the walk,
||| and its result, is identical to `pruneDeadDefs`. Returns the cache
||| to carry into the next call alongside the pruned list.
export
pruneDeadDefsCached : RefCache -> (dirty : SortedSet Name) -> (roots : List Name) -> List (Name, RCDef) -> (List (Name, RCDef), RefCache)
pruneDeadDefsCached cache dirty roots defs =
    let table = SortedMap.fromList defs
        (reachable, cache') = markReachableCached (foreignsByCcs defs) cache dirty table roots (SortedSet.fromList roots)
    in (sweep reachable defs, cache')
