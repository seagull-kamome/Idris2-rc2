||| Constant folding on the named case trees, in the inlining
||| (rc2/doc/named-fold.md): an operation on literals, a `case` on a literal
||| or on a constructor of literals, and a `let` of a literal, so the inlining
||| sizes and copies a body without the branches these leave out.
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Compiler.RC2.NamedFold

import Compiler.RC2.ConstFold
import Compiler.RC2.StaticEval

import Core.CompileExpr
import Core.TT

import Data.List
import Data.SortedMap
import Data.Vect

%default covering

||| `e` with every foldable node folded, bottom up.
export
namedFold : NamedCExp -> NamedCExp
namedFold = go empty
  where
    -- A string is left bound: each use of a string literal is a static of its own.
    atom : NamedCExp -> Bool
    atom (NmPrimVal _ WorldVal) = False
    atom (NmPrimVal _ (Str _)) = False
    atom (NmPrimVal _ _) = True
    atom (NmErased _) = True
    atom _ = False

    lit : NamedCExp -> Maybe Constant
    lit (NmPrimVal _ WorldVal) = Nothing
    lit (NmPrimVal _ c) = Just c
    lit _ = Nothing

    foldOp : {ar : Nat} -> FC -> PrimFn ar -> Vect ar NamedCExp -> NamedCExp
    foldOp fc op args = fromMaybe (NmOp fc op args) $ do
        cs <- traverse lit args
        c <- if hugeShift op cs then Nothing else constFoldOp op cs
        if small c then Just (NmPrimVal fc c) else Nothing

    -- The fields of a constructor in a `case` are substituted, never bound with
    -- a `let`: a `let` of one field could capture a name another field reads.
    bindAll : SortedMap Name NamedCExp -> List Name -> List NamedCExp -> SortedMap Name NamedCExp
    bindAll env xs args = foldl (\m, (x, a) => insert x a m) env (zip xs args)

    unbind : List Name -> SortedMap Name NamedCExp -> SortedMap Name NamedCExp
    unbind xs env = foldl (flip delete) env xs

    go : SortedMap Name NamedCExp -> NamedCExp -> NamedCExp
    go env e@(NmLocal _ x) = fromMaybe e (lookup x env)
    go env (NmLam fc x b) = NmLam fc x (go (delete x env) b)
    go env (NmLet fc x v b) =
        let v' = go env v in
        if atom v' then go (insert x v' env) b else NmLet fc x v' (go (delete x env) b)
    go env (NmApp fc f args) = NmApp fc (go env f) (map (go env) args)
    go env (NmCon fc n ci tag args) = NmCon fc n ci tag (map (go env) args)
    go env (NmOp fc op args) = foldOp fc op (map (go env) args)
    go env (NmExtPrim fc p args) = NmExtPrim fc p (map (go env) args)
    go env (NmForce fc lr b) = NmForce fc lr (go env b)
    go env (NmDelay fc lr b) = NmDelay fc lr (go env b)
    go env (NmConCase fc sc alts def) = case go env sc of
        sc'@(NmCon _ n _ _ args) =>
            if all atom args
               then case find (\(MkNConAlt an _ _ xs _) => an == n && length xs == length args) alts of
                        Just (MkNConAlt _ _ _ xs b) => go (bindAll env xs args) b
                        Nothing => maybe (rebuild sc') (go env) def
               else rebuild sc'
        sc' => rebuild sc'
      where
        rebuild : NamedCExp -> NamedCExp
        rebuild sc' = NmConCase fc sc'
            (map (\(MkNConAlt n ci tag xs b) => MkNConAlt n ci tag xs (go (unbind xs env) b)) alts)
            (map (go env) def)
    go env (NmConstCase fc sc alts def) = case go env sc of
        sc'@(NmPrimVal _ c) =>
            if c /= WorldVal && all (\(MkNConstAlt k _) => sameType c k) alts
               then case find (\(MkNConstAlt k _) => k == c) alts of
                        Just (MkNConstAlt _ b) => go env b
                        Nothing => maybe (rebuild sc') (go env) def
               else rebuild sc'
        sc' => rebuild sc'
      where
        rebuild : NamedCExp -> NamedCExp
        rebuild sc' = NmConstCase fc sc' (map (\(MkNConstAlt k b) => MkNConstAlt k (go env b)) alts) (map (go env) def)
    go env e = e

||| `namedFold` over `main` and every definition.
export
namedFoldProgram : Maybe NamedCExp -> List (Name, FC, NamedDef) -> (Maybe NamedCExp, List (Name, FC, NamedDef))
namedFoldProgram main defs = (map namedFold main, map def defs)
  where
    def : (Name, FC, NamedDef) -> (Name, FC, NamedDef)
    def (n, fc, MkNmFun args b) = (n, fc, MkNmFun args (namedFold b))
    def (n, fc, MkNmError b) = (n, fc, MkNmError (namedFold b))
    def d = d
