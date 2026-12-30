||| A list of the powers of a function, in one walk instead of one for each element.
|||
||| `allFins (S k) = FZ :: map FS (allFins k)` walks what it has built once more for every element. Its
||| elements are `c, g c, g (g c), ...`, so a function that is told the element before can make each from
||| that one. For
|||
|||     f k = case k of { 0 => []; _ => c :: map g (f (k - 1)) }
|||
||| the pass writes
|||
|||     f k    = case k of { 0 => []; _ => let y = c in y :: f' (k - 1) y }
|||     f' k y = case k of { 0 => []; _ => let x = g y in x :: f' (k - 1) x }
|||
||| The law, with `h` for any number of steps `g`: `f' ps (h c) = map (h . g) (f ps)`. By induction on the
||| calls of `f`: `map (h . g)` of `c :: map g (f ps')` is `h (g c) :: map (h . g . g) (f ps')`, because `g`
||| commutes with its own powers, and that is `f' ps (h c)`.
|||
||| There must be a single emitting recursive branch. Other branches may skip a step or end with
||| the empty list or a singleton with the same seed. The seed and step may read only parameters
||| passed unchanged by every recursive call. Match the body of a structural map (also on vectors
||| and user types), or Prelude's `mapAppend [<]` left by `mapTR`.
|||
||| The rewrite drops repeated evaluations. Invariance alone would allow effects in the seed or
||| step. Require call-free code for both. Moving a step ahead of later recursive calls must also
||| preserve termination. Only for a terminating producer can a step explicitly crash, at the same
||| first failing power as before. No step runs for a singleton.
|||
||| Disable with `--directive nopowers`.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.Powers

import Compiler.RC2.RCExp
import Compiler.RC2.Util

import Core.CompileExpr
import Core.Context
import Core.Core
import Core.TT

import Data.List
import Data.SortedMap
import Data.Vect

%default covering

||| Which arguments of a `map` are the function and the list, and the tag of a node that holds an element.
record Mapping where
  constructor MkMapping
  function, list : Nat
  arity : Nat
  nil, cons : Int

||| The one constructor of no fields and the one with an element and the rest, as `case` alternatives.
twoShapes : List NamedConAlt -> Maybe (NamedConAlt, NamedConAlt)
twoShapes [a@(MkNConAlt _ _ _ [] _), b@(MkNConAlt _ _ _ [_, _] _)] = Just (a, b)
twoShapes [b@(MkNConAlt _ _ _ [_, _] _), a@(MkNConAlt _ _ _ [] _)] = Just (a, b)
twoShapes _ = Nothing

isLocal : Name -> NamedCExp -> Bool
isLocal x (NmLocal _ y) = x == y
isLocal _ _ = False

||| Whether `n` is `map g xs = case xs of { [] => []; x :: r => g x :: map g r }`, whatever else it is
||| given and hands on.
mapping : Name -> NamedDef -> Maybe Mapping
mapping n (MkNmFun args (NmConCase _ (NmLocal _ xs) alts Nothing)) = do
    (MkNConAlt _ _ (Just nil) _ (NmCon _ _ _ (Just nil') []), MkNConAlt _ _ (Just cons) [a, r] (NmCon _ _ _ (Just cons') [made, NmApp _ (NmRef _ again) handed])) <- twoShapes alts
        | _ => Nothing
    let NmApp _ (NmLocal _ g) [NmLocal _ a'] = made
        | _ => Nothing
    list <- findIndex' xs
    function <- findIndex' g
    let expected = map (\x => if x == xs then r else x) args
    if nil == nil' && cons == cons' && nil /= cons && a == a' && again == n && g /= xs &&
         length handed == length args && all id (zipWith isLocal expected handed)
       then Just (MkMapping function list (length args) nil cons) else Nothing
  where
    findIndex' : Name -> Maybe Nat
    findIndex' x = finToNat <$> findIndex (== x) args
mapping _ _ = Nothing

||| Whether evaluating `e` always gives a value, and calls nothing.
calm : NamedCExp -> Bool
calm e = case e of
    NmLocal _ _ => True
    NmRef _ _ => False
    NmPrimVal _ _ => True
    NmErased _ => True
    NmLam _ _ _ => True
    NmCon _ _ _ _ as => all calm as
    NmLet _ _ v b => calm v && calm b
    NmOp _ fn as => safe fn && all calm (toList as)
    _ => False
  where
    safe : PrimFn n -> Bool
    safe StrAppend = True
    safe (Add _) = True
    safe (Sub _) = True
    safe (Mul _) = True
    safe (BAnd _) = True
    safe (BOr _) = True
    safe (BXOr _) = True
    safe (LT _) = True
    safe (LTE _) = True
    safe (EQ _) = True
    safe (GTE _) = True
    safe (GT _) = True
    safe _ = False

||| A step of `f`: the element in front, the function that the rest is mapped with, and the arguments
||| of the call that makes the rest.
record Step where
  constructor MkStep
  first, step : NamedCExp
  handed : List NamedCExp
  shape : Mapping

||| What `f` does in its tails. An end with an element is a step with no call.
record Tails where
  constructor MkTails
  steps : List Step
  ends : List NamedCExp
  again : List (List NamedCExp)
  guards : List (Name, Nat)

none : Tails
none = MkTails [] [] [] []

both : Tails -> Tails -> Tails
both (MkTails a b c g) (MkTails a' b' c' g') = MkTails (a ++ a') (b ++ b') (c ++ c') (g ++ g')

||| A step `c :: map g (f args)`. The empty snoc accumulator is essential. A nonempty
||| one adds extra elements. This is the same Prelude rule as in ListDivert.
stepOf : (Name -> Maybe Mapping) -> (f : Name) -> NamedCExp -> Maybe Step
stepOf maps f (NmCon _ _ _ (Just tag) [c, NmApp _ (NmRef _ m) args]) = do
    (how, actual) <- case args of
        [NmCon _ _ NIL _ [], g, xs] =>
            if dumpName m == "Prelude.Types.List.mapAppend"
               then Just (MkMapping 0 1 2 0 1, the (List NamedCExp) [g, xs])
               else map (\v => (v, args)) (maps m)
        _ => map (\v => (v, args)) (maps m)
    g <- getAt how.function actual
    NmApp _ (NmRef _ callee) handed <- getAt how.list actual
        | _ => Nothing
    if tag == how.cons && callee == f && length actual == how.arity &&
         all id (zipWith (other how) [0 .. length actual] actual)
       then Just (MkStep c g handed how) else Nothing
  where
    other : Mapping -> Nat -> NamedCExp -> Bool
    other how i a = i == how.function || i == how.list || atomic a
stepOf _ _ _ = Nothing

||| The end is empty or contains the same seed. Compare locals and literals directly.
||| Double equality cannot distinguish the two signs of zero.
validEnd : Step -> NamedCExp -> Bool
validEnd s (NmCon _ _ _ (Just t) []) = t == s.shape.nil
validEnd s (NmCon _ _ _ (Just t) [c, NmCon _ _ _ (Just z) []]) =
    t == s.shape.cons && z == s.shape.nil && same s.first c
  where
    same : NamedCExp -> NamedCExp -> Bool
    same (NmLocal _ x) y = isLocal x y
    same (NmPrimVal _ (Db _)) _ = False
    same (NmPrimVal _ x) (NmPrimVal _ y) = x == y
    same _ _ = False
validEnd _ _ = False

||| Every tail of `e`, if each is one that the law allows.
tailsOf : (Name -> Maybe Mapping) -> (f : Name) -> NamedCExp -> Maybe Tails
tailsOf maps f e = case e of
    NmLet _ _ v b => if calm v then tailsOf maps f b else Nothing
    NmConCase _ sc alts def =>
        if calm sc then choose (map (\(MkNConAlt _ _ _ _ b) => b) alts ++ toList def) else Nothing
    NmConstCase _ sc alts def => do
        ts <- choose (map (\(MkNConstAlt _ b) => b) alts ++ toList def)
        case sc of
            NmApp _ (NmRef _ n) args =>
                if all operand args then Just ({ guards $= ((n, length args) ::) } ts) else Nothing
            _ => if calm sc then Just ts else Nothing
    NmCon _ _ _ _ [] => Just ({ ends := [e] } none)
    NmApp _ (NmRef _ n) args => if n == f then Just ({ again := [args] } none) else Nothing
    NmCon _ _ _ _ [_, NmCon _ _ _ _ []] => Just ({ ends := [e] } none)
    NmCon _ _ _ _ [_, _] => map (\s => { steps := [s] } none) (stepOf maps f e)
    _ => Nothing
  where
    -- An Int literal such as the zero in `n <= 0` still carries its cast here.
    operand : NamedCExp -> Bool
    operand (NmOp _ (Cast IntegerType IntType) [NmPrimVal _ (BI _)]) = True
    operand a = calm a

    choose : List NamedCExp -> Maybe Tails
    choose bs = foldl both none <$> traverse (tailsOf maps f) bs

||| Whether `e` calls none of `f` and reads no local but `allowed` and its own.
within : (f : Name) -> (allowed : List Name) -> NamedCExp -> Bool
within f allowed e = case e of
    NmLocal _ x => elem x allowed
    NmRef _ n => n /= f
    NmLam _ x b => within f (x :: allowed) b
    NmLet _ x v b => within f allowed v && within f (x :: allowed) b
    NmConCase _ sc alts def =>
        within f allowed sc && all (\(MkNConAlt _ _ _ xs b) => within f (xs ++ allowed) b) alts && all (within f allowed) (toList def)
    _ => all (within f allowed) (subs e)

||| `f` in one walk, and the `f'` that it calls. `ends`: Idris found that `f` ends.
walked : (Name -> Maybe Mapping) -> Tails -> (ends : Bool) -> (Name, FC, NamedDef) -> Maybe (List (Name, FC, NamedDef))
walked maps ts ends (f, fc, MkNmFun params body) = do
    let [s] = ts.steps
        | _ => Nothing
    let calls = s.handed :: ts.again
        kept = filter (\p => all (keeps p) calls) params
    if all (validEnd s) ts.ends && all ((== length params) . length) calls && all (all calm) calls &&
         calm s.first && within f kept s.first && within f kept s.step && safeStep s.step
       then Just [(f, fc, MkNmFun params (rewrite' Nothing body)), (next, fc, MkNmFun (params ++ [before]) (rewrite' (Just s.step) body))]
       else Nothing
  where
    next, before, here : Name
    next = MN ("rc2_powers_" ++ dumpName f) 0
    before = MN "rc2_before" 0
    here = MN "rc2_here" 0

    -- Every call hands `p` on, at its own place.
    keeps : Name -> List NamedCExp -> Bool
    keeps p args = any (\(q, a) => p == q && isLocal p a) (zip params args)

    safeBody : NamedCExp -> Bool
    safeBody (NmConstCase _ sc alts (Just def)) =
        calm sc && all (\(MkNConstAlt _ b) => safeBody b) alts && safeBody def
    safeBody (NmOp _ Crash as) = ends && all calm (toList as)
    safeBody e = calm e

    safeStep : NamedCExp -> Bool
    safeStep (NmLam _ _ b) = safeBody b
    safeStep _ = False

    ||| The element here: `c` in `f`, and one more `g` than the one before in `f'`.
    element : Maybe NamedCExp -> NamedCExp -> NamedCExp
    element Nothing c = c
    element (Just (NmLam lfc x b)) _ = NmLet lfc x (NmLocal lfc before) b
    element (Just g) _ = NmApp fc g [NmLocal fc before]

    rewrite' : (step : Maybe NamedCExp) -> NamedCExp -> NamedCExp
    rewrite' step e = case e of
        NmLet lfc x v b => NmLet lfc x v (rewrite' step b)
        NmConCase cfc sc alts def =>
            NmConCase cfc sc (map (\(MkNConAlt n i t as b) => MkNConAlt n i t as (rewrite' step b)) alts) (map (rewrite' step) def)
        NmConstCase cfc sc alts def =>
            NmConstCase cfc sc (map (\(MkNConstAlt c b) => MkNConstAlt c (rewrite' step b)) alts) (map (rewrite' step) def)
        NmApp afc g args => if isJust step then NmApp afc (NmRef afc next) (args ++ [NmLocal afc before]) else e
        NmCon cfc n i t [c, rest@(NmCon _ _ _ _ [])] => NmCon cfc n i t [element step c, rest]
        NmCon cfc n i t [c, _] =>
              case stepOf maps f e of
                   Just s => NmLet cfc here (element step c)
                               (NmCon cfc n i t [NmLocal cfc here, NmApp cfc (NmRef cfc next) (s.handed ++ [NmLocal cfc here])])
                   Nothing => e
        _ => e
walked _ _ _ _ = Nothing

||| Each function of `defs` that maps over its own result at every step, in one walk.
export
applyPowers : {auto c : Ref Ctxt Defs} -> List (Name, FC, NamedDef) -> Core (List (Name, FC, NamedDef))
applyPowers defs = do
    let own : SortedMap Name NamedDef := SortedMap.fromList (map (\(n, _, d) => (n, d)) defs)
    concat <$> traverse (one own) defs
  where
    ||| The functions that `f` calls on a call of `f`, in the second field of a node.
    mapped : (f : Name) -> NamedCExp -> List Name
    mapped f (NmCon _ _ _ _ [_, NmApp _ (NmRef _ m) args]) = if any (callsIt f) args then [m] else []
      where
        callsIt : Name -> NamedCExp -> Bool
        callsIt f (NmApp _ (NmRef _ n) _) = n == f
        callsIt _ _ = False
    mapped f (NmLet _ _ _ b) = mapped f b
    mapped f (NmConCase _ _ alts def) = concatMap (\(MkNConAlt _ _ _ _ b) => mapped f b) alts ++ maybe [] (mapped f) def
    mapped f (NmConstCase _ _ alts def) = concatMap (\(MkNConstAlt _ b) => mapped f b) alts ++ maybe [] (mapped f) def
    mapped _ _ = []

    ||| A module compiled on its own finds the functions of others in the context.
    definition : SortedMap Name NamedDef -> Name -> Core (Maybe NamedDef)
    definition own m = case lookup m own of
        Just d => pure (Just d)
        Nothing => do
            Just def <- lookupCtxtExact m (gamma !(get Ctxt))
                | Nothing => pure Nothing
            pure (forgetDef <$> compexpr def)

    find' : SortedMap Name NamedDef -> Name -> Core (Name, Maybe Mapping)
    find' own m = pure (m, !(definition own m) >>= mapping m)

    -- Ord methods can still wrap a primitive comparison in a case returning Bool.
    safeGuard : SortedMap Name NamedDef -> (Name, Nat) -> Core Bool
    safeGuard own (n, arity) = do
        Just (MkNmFun params (NmConstCase _ sc alts (Just def))) <- definition own n
            | _ => pure False
        pure (length params == arity && calm sc && all (\(MkNConstAlt _ b) => calm b) alts && calm def)

    one : SortedMap Name NamedDef -> (Name, FC, NamedDef) -> Core (List (Name, FC, NamedDef))
    one own d@(f, _, MkNmFun _ body) = case nub (mapped f body) of
        [] => pure [d]
        ms => do
            known <- traverse (find' own) ms
            let maps = \m => join (List.lookup m known)
            let Just ts = tailsOf maps f body
                | Nothing => pure [d]
            True <- all id <$> traverse (safeGuard own) ts.guards
                | False => pure [d]
            ends <- maybe False (isTerminates . totality) <$> lookupCtxtExact f (gamma !(get Ctxt))
            pure (fromMaybe [d] (walked maps ts ends d))
      where
        isTerminates : Totality -> Bool
        isTerminates t = case isTerminating t of
            IsTerminating => True
            _ => False
    one _ d = pure [d]
