||| Evaluating at compile time what needs nothing from run time: a CAF, or a
||| call whose arguments are all constants, is run by a small interpreter on
||| the named case trees, and replaced by its value when that is a constant.
||| Anything that touches the world, a foreign function, a crash or an
||| operation `ConstFold` would not fold gives up, and the code stays.
||| Design: rc2/doc/static-eval.md. The CAFs by default (`nocafeval`), the calls
||| with `--directive staticeval`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.StaticEval

import Compiler.RC2.Opts.InlineCExp
import Compiler.RC2.Opts.MutualLoop
import Compiler.RC2.Opts.NamedFold

import Core.CompileExpr
import Core.TT

import Data.List
import Data.SortedMap
import Data.SortedSet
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

||| What the interpreter knows of a global name. A CAF is run once, before
||| everything that may read it, and `Settled` is what it gave.
data Known = Body NamedDef | Settled (Maybe Value)

Table : Type
Table = SortedMap Name Known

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

listOf : Value -> Maybe (List Value)
listOf (VCon _ NIL _ []) = Just []
listOf (VCon _ CONS _ [x, xs]) = (x ::) <$> listOf xs
listOf _ = Nothing

intrinsic : String -> Name
intrinsic x = NS (mkNamespace "_builtin") (UN (Basic x))

listValue : List Value -> Value
listValue = foldr (\x, xs => VCon (intrinsic "CONS") CONS (Just 1) [x, xs]) (VCon (intrinsic "NIL") NIL (Just 0) [])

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
  eval : Table -> Env -> NamedCExp -> Eval Value
  eval defs env (NmLocal _ x) = fromMaybe (lookup x env)
  eval defs env (NmRef _ n) = case lookup n defs of
      Just (Settled v) => tick >> fromMaybe v
      Just (Body (MkNmFun [] b)) => tick >> eval defs empty b
      Just (Body (MkNmFun ps _)) => pure (VPartial n [] (length ps))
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
      VLit <$> fromMaybe (foldConst op !(traverse lit vs))
    where
      lit : Value -> Eval Constant
      lit (VLit c) = pure c
      lit _ = giveUp
  eval defs env (NmForce _ _ t) = case !(eval defs env t) of
      VThunk env' e => tick >> eval defs env' e
      v => pure v
  eval defs env (NmDelay _ _ t) = pure (VThunk env t)
  eval defs env (NmConCase _ sc alts def) = case !(eval defs env sc) of
      VCon n _ _ args => do
          (xs, b) <- fromMaybe (conAlt n (length args) alts def)
          eval defs (foldl (\m, (x, v) => insert x v m) env (zip xs args)) b
      _ => giveUp
  eval defs env (NmConstCase _ sc alts def) = case !(eval defs env sc) of
      VLit c => eval defs env !(fromMaybe (constAlt c alts def))
      _ => giveUp
  eval defs env (NmPrimVal _ WorldVal) = giveUp
  eval defs env (NmPrimVal _ c) = pure (VLit c)
  eval defs env (NmErased _) = pure VErased
  eval defs env _ = giveUp

  callGlobal : Table -> Name -> List Value -> Eval Value
  callGlobal defs n args = do
      tick
      case lookup n defs of
           Just (Settled v) => applyAll defs !(fromMaybe v) args
           Just (Body (MkNmFun ps b)) =>
               let k = length ps in
               if length args == k
                  then eval defs (fromList (zip ps args)) b
                  else if length args < k
                          then pure (VPartial n args (minus k (length args)))
                          else applyAll defs !(eval defs (fromList (zip ps (take k args))) b) (drop k args)
           Just (Body (MkNmForeign _ _ _)) => fromMaybe (pureForeign n args)
           _ => giveUp

  apply : Table -> Value -> Value -> Eval Value
  apply defs (VClosure env x b) arg = tick >> eval defs (insert x arg env) b
  apply defs (VPartial n as (S Z)) arg = callGlobal defs n (as ++ [arg])
  apply defs (VPartial n as (S k)) arg = pure (VPartial n (as ++ [arg]) k)
  apply _ _ _ = giveUp

  applyAll : Table -> Value -> List Value -> Eval Value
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

tryEval : Table -> Nat -> NamedCExp -> Maybe NamedCExp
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

foldInside : Table -> NamedCExp -> (NamedCExp, Nat)

||| Each closed call, `let` or `case` replaced by its value, outermost first,
||| with how many were.
foldCalls : Table -> NamedCExp -> (NamedCExp, Nat)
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

||| The definitions with each CAF run, callees first, so that one that many
||| read is run once and costs its readers one step. A CAF in a call cycle
||| stays a definition, and the fuel of its reader is what ends it.
settled : List (Name, FC, NamedDef) -> Table
settled defs =
    let bodies : Table := fromList (map (\(n, _, d) => (n, Body d)) defs)
        graph = fromList (map (\(n, _, d) => (n, SortedSet.fromList (defCalls d))) defs)
    in foldl (settle graph) bodies (reverse (tarjanSCCs graph))
  where
    settle : SortedMap Name (SortedSet Name) -> Table -> List Name -> Table
    settle graph table [n] = case lookup n table of
        Just (Body (MkNmFun [] b)) =>
            if maybe False (contains n) (lookup n graph) then table
               else insert n (Settled (fst <$> runEval (eval table empty b) fuelPerTry)) table
        _ => table
    settle _ table _ = table

||| How many CAFs and calls `applyStaticEval` replaced.
public export
record Folded where
  constructor MkFolded
  cafs : Nat
  calls : Nat

||| Every CAF that evaluates to a constant gets it as its body; with `calls`, in
||| the other definitions and `main`, each closed call, `let` or `case` that does
||| is replaced by it. All evaluation reads the definitions as they came in,
||| with the CAFs run (`settled`).
export
applyStaticEval : (calls : Bool) -> Maybe NamedCExp -> List (Name, FC, NamedDef) -> (Maybe NamedCExp, List (Name, FC, NamedDef), Folded)
applyStaticEval calls main defs =
    let defOf = settled defs
        rs = map (def defOf) defs
        main' : Maybe (NamedCExp, Nat) := if calls then map (foldCalls defOf) main else map (\m => (m, 0)) main
    in ( map fst main'
       , map (\(d, _, _) => d) rs
       , MkFolded (count (\(_, c, _) => c) rs) (sum (map (\(_, _, k) => k) rs) + maybe 0 snd main') )
  where
    def : Table -> (Name, FC, NamedDef) -> ((Name, FC, NamedDef), Bool, Nat)
    def defOf d@(n, fc, MkNmFun [] b@(NmDelay _ _ _)) =
        if calls then let (b', k) = foldCalls defOf b in ((n, fc, MkNmFun [] b'), False, k) else (d, False, 0)
    def defOf d@(n, fc, MkNmFun [] b) =
        if isValue b then (d, False, 0)
        else case value of
                  Just v => ((n, fc, MkNmFun [] v), True, 0)
                  Nothing =>
                      if calls then let (b', k) = foldInside defOf b in ((n, fc, MkNmFun [] b'), False, k) else (d, False, 0)
      where
        value : Maybe NamedCExp
        value = case lookup n defOf of
            Just (Settled v) => v >>= map fst . reify cafValueNodes
            _ => tryEval defOf cafValueNodes b
    def defOf d@(n, fc, MkNmFun ps b) =
        if calls then let (b', k) = foldCalls defOf b in ((n, fc, MkNmFun ps b'), False, k) else (d, False, 0)
    def _ d = (d, False, 0)
