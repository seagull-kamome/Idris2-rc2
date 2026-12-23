||| A tail call to a known function is made directly instead of through a
||| closure for the nearest trampoline to run, unless the call stays inside
||| one strongly connected component of the tail-call graph. See
||| `rc2/doc/leaf-tail-calls.md`. Disable with `--directive noleaftail`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.LeafTail

import Compiler.RC2.Emit.Util
import Compiler.RC2.Opts.MutualLoop
import Compiler.RC2.RCExp
import Compiler.RC2.Util

import Core.Context

import Data.List
import Decidable.Equality
import Data.SortedMap
import Data.SortedSet

%default covering

||| The functions whose body `e` ends in a call: a direct tail call to a
||| boxed function or to a worker, through a loop as well.
tailCallees : RCExp -> List Name
tailCallees (RAppName _ _ n _) = [n]
tailCallees (RAppNameRep _ n _ _ _ _) = [n]
tailCallees (RLoop _ _ _ _ k) = tailCallees k
tailCallees e = maybe [] (concatMap tailCallees) (tailChildren e)

||| `e` with each tail call of an eligible function made direct, passing each
||| argument at the `Rep` the callee's parameter has (`ok` gives them). Loops
||| are entered; their `RLoopContinue` is not a call.
rewriteTails : (Name -> List RCLocal -> Maybe (List Rep)) -> RCExp -> Core RCExp
rewriteTails ok = go
  where
    go : RCExp -> Core RCExp
    go e@(RAppName fc _ n args) =
        pure (case ok n args of
                   Just reps => case decEq (length reps) (length args) of
                                     Yes same => RAppNameRep fc n reps RBoxed [] args {sameLen = same}
                                     No _ => e
                   Nothing => e)
    go (RLoop {sameLen} fc ps initial pd k) = RLoop fc ps initial pd <$> go k
    go e = fromMaybe (pure e) (traverseTailChildren @{Applicative.CORE} go e)

||| The tail-call graph over the functions of `defs`.
tailGraph : List (Name, RCDef) -> Graph
tailGraph defs =
    let known = SortedSet.fromList (mapMaybe (\(n, d) => case d of
                                                         MkRCFun {} => Just n
                                                         _ => Nothing) defs)
    in SortedMap.fromList (mapMaybe (\(n, d) => case d of
                                                     MkRCFun _ _ _ body => Just (n, SortedSet.fromList (filter (\c => contains c known) (tailCallees body)))
                                                     _ => Nothing) defs)

||| The number of the strongly connected component of each function.
componentOf : Graph -> SortedMap Name Nat
componentOf graph =
    let sccs = tarjanSCCs graph
    in SortedMap.fromList (concat (zipWith (\i, ns => map (\n => (n, i)) ns) [0 .. length sccs] sccs))

||| The boxed entry points a direct call can name, with their parameters'
||| `Rep`s: `RBoxed`, but for a parameter that only ever holds `NULL`
||| (`DropNullParams.applyDropNullParams`).
entryReps : List (Name, RCDef) -> SortedMap Name (List Rep)
entryReps defs =
    SortedMap.fromList (mapMaybe (\(n, d) => case d of
                                                 MkRCFun as RBoxed False _ =>
                                                     if length as > 0 && length as <= MaxExtractFunArgs
                                                        then Just (n, map snd as)
                                                        else Nothing
                                                 _ => Nothing) defs)

||| The `Rep`s `caller` may call `n` with `args` at directly: a boxed entry
||| of that arity, in a component other than the caller's. A native position
||| takes a constant or a native local of the caller (`natives`); a boxed
||| local there would need dropping, so the call stays a closure.
directOk : SortedMap Name Nat -> SortedMap Name (List Rep) -> SortedSet LocalId -> Name -> Name -> List RCLocal -> Maybe (List Rep)
directOk comps entries natives caller n args =
    case (lookup n entries, lookup caller comps, lookup n comps) of
         (Just reps, Just a, Just b) =>
             if length args == length reps && a /= b && all fits (zip reps args) then Just reps else Nothing
         _ => Nothing
  where
    fits : (Rep, RCLocal) -> Bool
    fits (RBoxed, _) = True
    fits (_, RCLoc v) = contains v natives
    fits (_, _) = True

||| Make the tail calls that cannot close a cycle direct, in every definition.
export
applyLeafTail : List (Name, RCDef) -> Core (List (Name, RCDef))
applyLeafTail defs = go (componentOf (tailGraph defs)) (entryReps defs)
  where
    go : SortedMap Name Nat -> SortedMap Name (List Rep) -> Core (List (Name, RCDef))
    go comps entries =
        traverse (\(n, d) => case d of
                                   MkRCFun as RBoxed isWorker body =>
                                       (\b => (n, MkRCFun as RBoxed isWorker b))
                                           <$> rewriteTails (directOk comps entries (nativeBoundLocals as body) n) body
                                   _ => pure (n, d)) defs
