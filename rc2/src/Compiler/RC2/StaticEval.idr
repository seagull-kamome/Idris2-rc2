||| Evaluating at compile time what needs nothing from run time: a CAF, or a
||| call whose arguments are all constants, is run by a small interpreter on
||| the named case trees, and replaced by its value when that is a constant.
||| Anything that touches the world, a foreign function, a crash or an
||| operation `ConstFold` would not fold gives up, and the code stays.
||| Design: rc2/doc/static-eval.md. Opt-in (`--directive staticeval`).
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Compiler.RC2.StaticEval

import Compiler.RC2.ConstFold

import Core.CompileExpr
import Core.TT

import Data.List
import Data.SortedMap
import Data.Vect

%default covering

-------------------------------------------------------------------------------
-- Values

data Value : Type where
     VLit : Constant -> Value
     VCon : Name -> ConInfo -> Maybe Int -> List Value -> Value
     VErased : Value
     VClosure : SortedMap Name Value -> Name -> NamedCExp -> Value
     -- A global function given fewer arguments than it takes.
     VPartial : Name -> List Value -> (missing : Nat) -> Value
     VThunk : SortedMap Name Value -> NamedCExp -> Value

Env : Type
Env = SortedMap Name Value

-------------------------------------------------------------------------------
-- The interpreter
-- `Nothing` gives up; the `Nat` is the fuel left.

record Eval a where
  constructor MkEval
  runEval : Nat -> Maybe (a, Nat)

Functor Eval where
  map f (MkEval g) = MkEval $ \n => map (\(x, m) => (f x, m)) (g n)

Applicative Eval where
  pure x = MkEval $ \n => Just (x, n)
  MkEval f <*> MkEval g = MkEval $ \n => case f n of
      Just (h, m) => map (\(x, k) => (h x, k)) (g m)
      Nothing => Nothing

Monad Eval where
  MkEval g >>= f = MkEval $ \n => case g n of
      Just (x, m) => runEval (f x) m
      Nothing => Nothing

giveUp : Eval a
giveUp = MkEval (const Nothing)

fromMaybe : Maybe a -> Eval a
fromMaybe = maybe giveUp pure

tick : Eval ()
tick = MkEval $ \n => case n of
    Z => Nothing
    S m => Just ((), m)

-- Constants of different types never match in a `case`: a scrutinee of
-- another type than its alternatives means the representations disagree,
-- and taking the default would be wrong.
export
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

listOf : Value -> Maybe (List Value)
listOf (VCon _ NIL _ []) = Just []
listOf (VCon _ CONS _ [x, xs]) = (x ::) <$> listOf xs
listOf _ = Nothing

intrinsic : String -> Name
intrinsic x = NS (mkNamespace "_builtin") (UN (Basic x))

listValue : List Value -> Value
listValue = foldr (\x, xs => VCon (intrinsic "CONS") CONS (Just 1) [x, xs]) (VCon (intrinsic "NIL") NIL (Just 0) [])

-- One operation doubles a string or an `Integer` without a step of fuel, so
-- these bound what the fuel does not: a fold that would make a bigger one
-- gives up (rc2/doc/static-eval.md, "Bounds").
maxStrLength : Nat
maxStrLength = 4096

-- 2^256.
integerBound : Integer
integerBound = 115792089237316195423570985008687907853269984665640564039457584007913129639936

export
small : Constant -> Bool
small (Str s) = length s <= maxStrLength
small (BI i) = abs i < integerBound
small _ = True

-- Checked before the operation: its result alone could exhaust the memory.
export
hugeShift : {0 ar : Nat} -> PrimFn ar -> Vect ar Constant -> Bool
hugeShift (ShiftL IntegerType) [_, BI k] = k > 256
hugeShift _ _ = False

-- Foreign, but pure: upstream's `%transform`s make `pack`, `unpack` and
-- `concat` of strings these, so nothing on strings would evaluate without them.
-- Each checks the size of what it would make before making it.
pureForeign : Name -> List Value -> Maybe Value
pureForeign n [v] =
    if isPrelude "fastPack" then do
        cs <- traverse char =<< listOf v
        if length cs <= maxStrLength then Just (VLit (Str (pack cs))) else Nothing
    else if isPrelude "fastConcat" then do
        ss <- traverse str =<< listOf v
        if sum (map length ss) <= maxStrLength then Just (VLit (Str (concat ss))) else Nothing
    else if isPrelude "fastUnpack" then do
        s <- str v
        if length s <= maxStrLength then Just (listValue (map (VLit . Ch) (unpack s))) else Nothing
    else Nothing
  where
    isPrelude : String -> Bool
    isPrelude s = n == NS (mkNamespace "Prelude.Types") (UN (Basic s))
    char : Value -> Maybe Char
    char (VLit (Ch c)) = Just c
    char _ = Nothing
    str : Value -> Maybe String
    str (VLit (Str s)) = Just s
    str _ = Nothing
pureForeign _ _ = Nothing

mutual
  eval : SortedMap Name NamedDef -> Env -> NamedCExp -> Eval Value
  eval defs env (NmLocal _ x) = fromMaybe (lookup x env)
  eval defs env (NmRef _ n) = case lookup n defs of
      Just (MkNmFun [] b) => tick >> eval defs empty b
      Just (MkNmFun ps _) => pure (VPartial n [] (length ps))
      _ => giveUp
  eval defs env (NmLam _ x b) = pure (VClosure env x b)
  eval defs env (NmLet _ x v b) = do
      v' <- eval defs env v
      eval defs (insert x v' env) b
  eval defs env (NmApp _ (NmRef _ n) args) = callGlobal defs n !(traverse (eval defs env) args)
  eval defs env (NmApp _ f args) = applyAll defs !(eval defs env f) !(traverse (eval defs env) args)
  eval defs env (NmCon _ n ci t args) = VCon n ci t <$> traverse (eval defs env) args
  eval defs env (NmOp _ op args) = do
      vs <- traverse (eval defs env) args
      lits <- traverse lit vs
      if hugeShift op lits then giveUp else pure ()
      c <- fromMaybe (constFoldOp op lits)
      if small c then pure (VLit c) else giveUp
    where
      lit : Value -> Eval Constant
      lit (VLit c) = pure c
      lit _ = giveUp
  eval defs env (NmForce _ _ t) = case !(eval defs env t) of
      VThunk env' e => tick >> eval defs env' e
      v => pure v
  eval defs env (NmDelay _ _ t) = pure (VThunk env t)
  eval defs env (NmConCase _ sc alts def) = case !(eval defs env sc) of
      VCon n _ _ args => case find (\(MkNConAlt an _ _ _ _) => an == n) alts of
          Just (MkNConAlt _ _ _ xs b) =>
              if length xs == length args
                 then eval defs (foldl (\m, (x, v) => insert x v m) env (zip xs args)) b
                 else giveUp
          Nothing => maybe giveUp (eval defs env) def
      _ => giveUp
  eval defs env (NmConstCase _ sc alts def) = case !(eval defs env sc) of
      VLit c =>
          if all (\(MkNConstAlt k _) => sameType c k) alts
             then case find (\(MkNConstAlt k _) => k == c) alts of
                       Just (MkNConstAlt _ b) => eval defs env b
                       Nothing => maybe giveUp (eval defs env) def
             else giveUp
      _ => giveUp
  eval defs env (NmPrimVal _ WorldVal) = giveUp
  eval defs env (NmPrimVal _ c) = pure (VLit c)
  eval defs env (NmErased _) = pure VErased
  eval defs env _ = giveUp

  callGlobal : SortedMap Name NamedDef -> Name -> List Value -> Eval Value
  callGlobal defs n args = do
      tick
      case lookup n defs of
           Just (MkNmFun ps b) =>
               let k = length ps in
               if length args == k
                  then eval defs (fromList (zip ps args)) b
                  else if length args < k
                          then pure (VPartial n args (minus k (length args)))
                          else applyAll defs !(eval defs (fromList (zip ps (take k args))) b) (drop k args)
           Just (MkNmForeign _ _ _) => fromMaybe (pureForeign n args)
           _ => giveUp

  apply : SortedMap Name NamedDef -> Value -> Value -> Eval Value
  apply defs (VClosure env x b) arg = tick >> eval defs (insert x arg env) b
  apply defs (VPartial n as (S Z)) arg = callGlobal defs n (as ++ [arg])
  apply defs (VPartial n as (S k)) arg = pure (VPartial n (as ++ [arg]) k)
  apply _ _ _ = giveUp

  applyAll : SortedMap Name NamedDef -> Value -> List Value -> Eval Value
  applyAll defs f [] = pure f
  applyAll defs f (a :: as) = applyAll defs !(apply defs f a) as

-------------------------------------------------------------------------------
-- Back to a tree

||| `v` as a tree of at most `budget` nodes, when it holds no closure, thunk
||| or `Double` (which `ConstFold` does not fold either).
reify : Nat -> Value -> Maybe (NamedCExp, Nat)
reify Z _ = Nothing
reify (S b) (VLit (Db _)) = Nothing
reify (S b) (VLit c) = Just (NmPrimVal EmptyFC c, b)
reify (S b) VErased = Just (NmErased EmptyFC, b)
reify (S b) (VCon n ci t args) = do
    (args', b') <- reifyAll b args
    Just (NmCon EmptyFC n ci t args', b')
  where
    reifyAll : Nat -> List Value -> Maybe (List NamedCExp, Nat)
    reifyAll k [] = Just ([], k)
    reifyAll k (v :: vs) = do
        (e, k') <- reify k v
        (es, k'') <- reifyAll k' vs
        Just (e :: es, k'')
reify _ _ = Nothing

-------------------------------------------------------------------------------
-- The pass

||| Evaluation steps one attempt may take.
fuelPerTry : Nat
fuelPerTry = 20000

||| Nodes the value of a call may have: it is copied to the call site.
callValueNodes : Nat
callValueNodes = 64

||| Nodes the value of a CAF may have: it replaces the one body.
cafValueNodes : Nat
cafValueNodes = 4096

tryEval : SortedMap Name NamedDef -> Nat -> NamedCExp -> Maybe NamedCExp
tryEval defs budget e = do
    (v, _) <- runEval (eval defs empty e) fuelPerTry
    fst <$> reify budget v

-- Every local `e` reads is bound inside it.
closedUnder : List Name -> NamedCExp -> Bool
closedUnder bound (NmLocal _ x) = elem x bound
closedUnder bound (NmLam _ x b) = closedUnder (x :: bound) b
closedUnder bound (NmLet _ x v b) = closedUnder bound v && closedUnder (x :: bound) b
closedUnder bound (NmApp _ f args) = closedUnder bound f && all (closedUnder bound) args
closedUnder bound (NmCon _ _ _ _ args) = all (closedUnder bound) args
closedUnder bound (NmOp _ _ args) = all (closedUnder bound) (toList args)
closedUnder bound (NmExtPrim _ _ args) = all (closedUnder bound) args
closedUnder bound (NmForce _ _ t) = closedUnder bound t
closedUnder bound (NmDelay _ _ t) = closedUnder bound t
closedUnder bound (NmConCase _ sc alts def) =
    closedUnder bound sc
      && all (\(MkNConAlt _ _ _ xs b) => closedUnder (xs ++ bound) b) alts
      && all (closedUnder bound) def
closedUnder bound (NmConstCase _ sc alts def) =
    closedUnder bound sc && all (\(MkNConstAlt _ b) => closedUnder bound b) alts && all (closedUnder bound) def
closedUnder _ _ = True

-- What is worth an attempt: a call, or a `let` or `case` (what the inlining
-- upstream already did leaves of one). A constructor's or an operation's
-- calls are tried one by one; the rest `ConstFold` folds.
candidate : NamedCExp -> Bool
candidate (NmApp _ _ _) = True
candidate (NmLet _ _ _ _) = True
candidate (NmConCase _ _ _ _) = True
candidate (NmConstCase _ _ _ _) = True
candidate _ = False

foldInside : SortedMap Name NamedDef -> NamedCExp -> (NamedCExp, Nat)

||| Each closed call, `let` or `case` replaced by its value, outermost first,
||| with how many were.
foldCalls : SortedMap Name NamedDef -> NamedCExp -> (NamedCExp, Nat)
foldCalls defs e =
    case (if candidate e && closedUnder [] e then tryEval defs callValueNodes e else Nothing) of
         Just v => (v, 1)
         Nothing => foldInside defs e

foldInside defs (NmApp fc f args) =
    let (f', k) = foldCalls defs f
        (args', ks) = unzip (map (foldCalls defs) args)
    in (NmApp fc f' args', k + sum ks)
foldInside defs (NmLam fc x b) = mapFst (NmLam fc x) (foldCalls defs b)
foldInside defs (NmLet fc x v b) =
    let (v', j) = foldCalls defs v
        (b', k) = foldCalls defs b
    in (NmLet fc x v' b', j + k)
foldInside defs (NmCon fc n ci t args) =
    let (args', ks) = unzip (map (foldCalls defs) args) in (NmCon fc n ci t args', sum ks)
foldInside defs (NmOp fc op args) =
    let rs = map (foldCalls defs) args in (NmOp fc op (map fst rs), sum (map snd rs))
foldInside defs (NmExtPrim fc p args) =
    let (args', ks) = unzip (map (foldCalls defs) args) in (NmExtPrim fc p args', sum ks)
foldInside defs (NmForce fc lr t) = mapFst (NmForce fc lr) (foldCalls defs t)
foldInside defs (NmDelay fc lr t) = mapFst (NmDelay fc lr) (foldCalls defs t)
foldInside defs (NmConCase fc sc alts def) =
    let (sc', j) = foldCalls defs sc
        alts' = map (\(MkNConAlt n ci t xs b) => let (b', k) = foldCalls defs b in (MkNConAlt n ci t xs b', k)) alts
        def' = map (foldCalls defs) def
    in (NmConCase fc sc' (map fst alts') (map fst def'), j + sum (map snd alts') + maybe 0 snd def')
foldInside defs (NmConstCase fc sc alts def) =
    let (sc', j) = foldCalls defs sc
        alts' = map (\(MkNConstAlt c b) => let (b', k) = foldCalls defs b in (MkNConstAlt c b', k)) alts
        def' = map (foldCalls defs) def
    in (NmConstCase fc sc' (map fst alts') (map fst def'), j + sum (map snd alts') + maybe 0 snd def')
foldInside _ e = (e, 0)

-- A CAF the first run already made a value, or one written so.
isValue : NamedCExp -> Bool
isValue (NmPrimVal _ _) = True
isValue (NmErased _) = True
isValue (NmCon _ _ _ _ args) = all isValue args
isValue _ = False

||| How many CAFs and calls `applyStaticEval` replaced.
public export
record Folded where
  constructor MkFolded
  cafs : Nat
  calls : Nat

||| Every CAF that evaluates to a constant gets it as its body; in the other
||| definitions and `main`, each closed call, `let` or `case` that does is
||| replaced by it. All evaluation reads the definitions as they came in.
export
applyStaticEval : Maybe NamedCExp -> List (Name, FC, NamedDef) -> (Maybe NamedCExp, List (Name, FC, NamedDef), Folded)
applyStaticEval main defs =
    let defOf : SortedMap Name NamedDef := fromList (map (\(n, _, d) => (n, d)) defs)
        rs = map (def defOf) defs
        main' = map (foldCalls defOf) main
    in ( map fst main'
       , map (\(d, _, _) => d) rs
       , MkFolded (count (\(_, c, _) => c) rs) (sum (map (\(_, _, k) => k) rs) + maybe 0 snd main') )
  where
    def : SortedMap Name NamedDef -> (Name, FC, NamedDef) -> ((Name, FC, NamedDef), Bool, Nat)
    def defOf (n, fc, MkNmFun [] b@(NmDelay _ _ _)) = let (b', k) = foldCalls defOf b in ((n, fc, MkNmFun [] b'), False, k)
    def defOf d@(n, fc, MkNmFun [] b) =
        if isValue b then (d, False, 0)
        else case tryEval defOf cafValueNodes b of
                  Just v => ((n, fc, MkNmFun [] v), True, 0)
                  Nothing => let (b', k) = foldInside defOf b in ((n, fc, MkNmFun [] b'), False, k)
    def defOf (n, fc, MkNmFun ps b) = let (b', k) = foldCalls defOf b in ((n, fc, MkNmFun ps b'), False, k)
    def _ d = (d, False, 0)
