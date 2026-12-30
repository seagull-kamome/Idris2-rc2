||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
|||
||| A local lazy value forced exactly once needs no cell: `let c = delay
||| thunk caps` whose only use is one `force c` becomes a call of `thunk`
||| at that force. Runs before RC annotation (no ownership yet) and before
||| loop conversion (a force inside a loop could otherwise run many times
||| for one binding). See doc/lazy-memoization.md, "`ConstFold`".
module Compiler.RC2.Opts.LazyFold

import Compiler.RC2.RCExp

import Core.TT

import Data.List

||| A list with an element in the middle is not empty.
nonEmptyAppCons : (xs : List a) -> NonEmpty (xs ++ y :: ys)
nonEmptyAppCons [] = IsNonEmpty
nonEmptyAppCons (_ :: _) = IsNonEmpty

||| `e` with its one `force` of `c` replaced by a call of `thunk` on
||| `caps`, or `Nothing` if that use isn't a `force`.
replaceForce : LocalId -> Name -> List RCLocal -> RCExp -> Maybe RCExp
replaceForce c thunk caps e@(RForce fc _ v _) =
    if v == RCLoc c then Just (RAppName fc Nothing thunk caps) else Nothing
replaceForce c thunk caps (RLet fc var rep value body) =
    if mentionsLocal (RCLoc c) value
       then (\v' => RLet fc var rep v' body) <$> replaceForce c thunk caps value
       else RLet fc var rep value <$> replaceForce c thunk caps body
replaceForce c thunk caps (RConCase {ne} fc sc alts mDef) =
    case break (\(MkRConAlt _ _ _ _ b) => mentionsLocal (RCLoc c) b) alts of
         (before, MkRConAlt n ci tag as b :: after) =>
             (\b' => RConCase {ne = nonEmptyAppCons before} fc sc (before ++ MkRConAlt n ci tag as b' :: after) mDef) <$> replaceForce c thunk caps b
         (_, []) => (\d => RConCase {ne} fc sc alts (Just d)) <$> (mDef >>= replaceForce c thunk caps)
replaceForce c thunk caps (RConstCase {ne} fc sc alts mDef) =
    case break (\(MkRConstAlt _ b) => mentionsLocal (RCLoc c) b) alts of
         (before, MkRConstAlt k b :: after) =>
             (\b' => RConstCase {ne = nonEmptyAppCons before} fc sc (before ++ MkRConstAlt k b' :: after) mDef) <$> replaceForce c thunk caps b
         (_, []) => (\d => RConstCase {ne} fc sc alts (Just d)) <$> (mDef >>= replaceForce c thunk caps)
replaceForce c thunk caps (RCmpCase fc op args pd t f) =
    if mentionsLocal (RCLoc c) t
       then (\t' => RCmpCase fc op args pd t' f) <$> replaceForce c thunk caps t
       else RCmpCase fc op args pd t <$> replaceForce c thunk caps f
replaceForce _ _ _ _ = Nothing

||| The bindings a value starts with, and what they end in.
export
bindings : RCExp -> (RCExp -> RCExp, RCExp)
bindings (RLet fc v rep value body) = let (wrap, end) = bindings body in (RLet fc v rep value . wrap, end)
bindings e = (id, e)

||| Folds every single-force local `delay` in `e`, one at the end of a chain of
||| bindings too: those run before the body either way, and every local has a
||| number of its own.
export
foldSingleForce : RCExp -> RCExp
foldSingleForce (RLet fc c rep value body) =
    let value' = foldSingleForce value
        body' = foldSingleForce body
    in case bindings value' of
            (wrap, RDelay _ _ thunk caps) =>
                if countUsesR (RCLoc c) body' == 1
                   then maybe (RLet fc c rep value' body') wrap (replaceForce c thunk caps body')
                   else RLet fc c rep value' body'
            _ => RLet fc c rep value' body'
foldSingleForce e = mapChildren foldSingleForce e

export
foldSingleForceDef : RCDef -> RCDef
foldSingleForceDef (MkRCFun args r w body) = MkRCFun args r w (foldSingleForce body)
foldSingleForceDef d = d
