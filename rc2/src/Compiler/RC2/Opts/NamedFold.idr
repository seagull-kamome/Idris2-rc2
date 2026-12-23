||| Constant folding on the named case trees, in the inlining
||| (rc2/doc/named-fold.md): an operation on literals, a `case` on a literal
||| or on a constructor of literals, and a `let` of a literal, so the inlining
||| sizes and copies a body without the branches these leave out.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.NamedFold

import Compiler.RC2.Opts.ConstFold

import Core.CompileExpr
import Core.TT

import Data.List
import Data.SortedMap
import Data.Vect

%default covering

-------------------------------------------------------------------------------
-- The rules, shared with `Compiler.RC2.Opts.StaticEval`

-- One operation doubles a string or an `Integer`, so these bound the result of a fold
-- (rc2/doc/static-eval.md, "Bounds").
export
maxStrLength : Nat
maxStrLength = 4096

-- 2^256.
integerBound : Integer
integerBound = 115792089237316195423570985008687907853269984665640564039457584007913129639936

||| `op` on constants, as `ConstFold` folds it, unless the result is past a bound.
export
foldConst : {0 ar : Nat} -> PrimFn ar -> Vect ar Constant -> Maybe Constant
foldConst op cs = if hugeShift op cs then Nothing else constFoldOp op cs >>= \c => if small c then Just c else Nothing
  where
    -- Checked before the operation: its result alone could exhaust the memory.
    hugeShift : {0 n : Nat} -> PrimFn n -> Vect n Constant -> Bool
    hugeShift (ShiftL IntegerType) [_, BI k] = k > 256
    hugeShift _ _ = False

    small : Constant -> Bool
    small (Str s) = length s <= maxStrLength
    small (BI i) = abs i < integerBound
    small _ = True

||| The branch a `case` on `c` takes, when it can be known: never when an
||| alternative is of another type than `c` (the representations disagree, and
||| taking the default would be wrong), except an `Int` 0/1 on `Bool`
||| alternatives (rc2/doc/named-fold.md, "An `Int` 0/1 as a `Bool`").
export
constAlt : Constant -> List NamedConstAlt -> Maybe NamedCExp -> Maybe NamedCExp
constAlt WorldVal _ _ = Nothing
constAlt c alts def =
    let c' = asBool c in
    if all (\(MkNConstAlt k _) => sameType c' k) alts
       then case find (\(MkNConstAlt k _) => k == c') alts of
                 Just (MkNConstAlt _ b) => Just b
                 Nothing => def
       else Nothing
  where
    isB8 : NamedConstAlt -> Bool
    isB8 (MkNConstAlt (B8 _) _) = True
    isB8 _ = False

    asBool : Constant -> Constant
    asBool (I 0) = if not (null alts) && all isB8 alts then B8 0 else I 0
    asBool (I 1) = if not (null alts) && all isB8 alts then B8 1 else I 1
    asBool k = k

    sameType : Constant -> Constant -> Bool
    sameType (I _) (I _) = True
    sameType (I8 _) (I8 _) = True
    sameType (I16 _) (I16 _) = True
    sameType (I32 _) (I32 _) = True
    sameType (I64 _) (I64 _) = True
    sameType (BI _) (BI _) = True
    sameType (B8 _) (B8 _) = True
    sameType (B16 _) (B16 _) = True
    sameType (B32 _) (B32 _) = True
    sameType (B64 _) (B64 _) = True
    sameType (Str _) (Str _) = True
    sameType (Ch _) (Ch _) = True
    sameType (Db _) (Db _) = True
    sameType _ _ = False

||| The fields and the body of the branch a `case` on a constructor `n` of `k`
||| fields takes (no fields for the default); none when the alternative of `n`
||| has another number of fields.
export
conAlt : Name -> Nat -> List NamedConAlt -> Maybe NamedCExp -> Maybe (List Name, NamedCExp)
conAlt n k alts def = case find (\(MkNConAlt an _ _ _ _) => an == n) alts of
    Just (MkNConAlt _ _ _ xs b) => if length xs == k then Just (xs, b) else Nothing
    Nothing => map (\b => ([], b)) def

-------------------------------------------------------------------------------
-- The pass

||| `e` with every foldable node folded, bottom up.
export
namedFold : NamedCExp -> NamedCExp
namedFold = go empty
  where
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

    -- What a local is bound to, when `go` knows it.
    resolved : SortedMap Name NamedCExp -> NamedCExp -> NamedCExp
    resolved env e@(NmLocal _ x) = fromMaybe e (lookup x env)
    resolved env e = e

    foldOp : {ar : Nat} -> SortedMap Name NamedCExp -> FC -> PrimFn ar -> Vect ar NamedCExp -> NamedCExp
    foldOp env fc op args = fromMaybe (NmOp fc op args) $ do
        c <- foldConst op !(traverse (lit . resolved env) args)
        Just (NmPrimVal fc c)

    -- The fields of a constructor in a `case` are substituted, never bound with
    -- a `let`: a `let` of one field could capture a name another field reads.
    bindAll : SortedMap Name NamedCExp -> List Name -> List NamedCExp -> SortedMap Name NamedCExp
    bindAll env xs args = foldl (\m, (x, a) => insert x a m) env (zip xs args)

    unbind : List Name -> SortedMap Name NamedCExp -> SortedMap Name NamedCExp
    unbind xs env = foldl (flip delete) env xs

    -- A string or a constructor of atoms stays bound (substituting it would make a static
    -- or build the constructor at each use), but an operation or a `case` on it is folded.
    known : NamedCExp -> Bool
    known (NmPrimVal _ (Str _)) = True
    known (NmCon _ _ _ _ args) = all atom args
    known _ = False

    closed : NamedCExp -> Bool
    closed (NmPrimVal _ _) = True
    closed (NmErased _) = True
    closed _ = False

    go : SortedMap Name NamedCExp -> NamedCExp -> NamedCExp
    go env e@(NmLocal _ x) = case lookup x env of
        Just v => if atom v then v else e
        Nothing => e
    go env (NmLam fc x b) = NmLam fc x (go (delete x env) b)
    go env (NmLet fc x v b) =
        let v' = go env v in
        if atom v' then go (insert x v' env) b
        else if known v' then let b' = go (insert x v' env) b in if closed b' then b' else NmLet fc x v' b'
        else NmLet fc x v' (go (delete x env) b)
    go env (NmApp fc f args) = NmApp fc (go env f) (map (go env) args)
    go env (NmCon fc n ci tag args) = NmCon fc n ci tag (map (go env) args)
    go env (NmOp fc op args) = foldOp env fc op (map (go env) args)
    go env (NmExtPrim fc p args) = NmExtPrim fc p (map (go env) args)
    go env (NmForce fc lr b) = NmForce fc lr (go env b)
    go env (NmDelay fc lr b) = NmDelay fc lr (go env b)
    go env (NmConCase fc sc alts def) = let sc' = go env sc in case resolved env sc' of
        NmCon _ n _ _ args =>
            if all atom args
               then case conAlt n (length args) alts def of
                        Just (xs, b) => go (bindAll env xs args) b
                        Nothing => rebuild sc'
               else rebuild sc'
        _ => rebuild sc'
      where
        rebuild : NamedCExp -> NamedCExp
        rebuild sc' = NmConCase fc sc'
            (map (\(MkNConAlt n ci tag xs b) => MkNConAlt n ci tag xs (go (unbind xs env) b)) alts)
            (map (go env) def)
    go env (NmConstCase fc sc alts def) = let sc' = go env sc in case resolved env sc' of
        NmPrimVal _ c => maybe (rebuild sc') (go env) (constAlt c alts def)
        _ => rebuild sc'
      where
        rebuild : NamedCExp -> NamedCExp
        rebuild sc' = NmConstCase fc sc' (map (\(MkNConstAlt k b) => MkNConstAlt k (go env b)) alts) (map (go env) def)
    go env e = e

