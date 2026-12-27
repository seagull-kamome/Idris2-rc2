||| Transforms upstream's named case trees to `RCExp` in two phases:
||| 1. `normalize`: lambda lifting and ANF-style conversion, with native type inference.
||| 2. `annotate`: Injects reference-counting primitives based on ownership.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.RC

import Compiler.RC2.ForeignDivert
import Compiler.RC2.RCExp
import Compiler.RC2.Types
import Compiler.RC2.Util
import Core.CompileExpr
import Core.Context

import Data.DPair
import Data.String
import Data.List1
import Data.SortedMap
import Data.SortedSet
import Data.Vect

%default covering

||| Greppable marker tagging `normalize`'s `InternalError` for a
||| `prim__getField`/`prim__setField` whose struct/field name isn't a literal.
||| `normalizeProgram` (incremental case only) catches it and drops the
||| definition instead of aborting the module; see
||| rc2/doc/incremental-compile.md's "no C struct support under --inc rc2".
export
notInlinedStructFieldMarker : String
notInlinedStructFieldMarker = "[rc2:not-inlined-struct-field]"

||| Every C struct declared by a `%foreign` signature in the program,
||| with its field list (`Compiler.RC2.Emit.Util.collectStructDefs`), for
||| `normalize` to resolve a `getField`/`setField` against.
export
data StructTable : Type where

------------------------------------------------------------------------
-- Phase 1: the named case trees -> RCExp, lambda lifting and ANF
-- normalisation in one walk (doc/lambda-lifting.md)

||| Where a lifted definition came from: the top-level definition it was
||| lifted out of, a lambda or a `Delay` (with its `LazyReason`), and how
||| many parameters of its own it takes after the captured ones (none
||| for a `Delay`'s thunk; doc/lazy-memoization.md).
public export
data LiftOrigin = FromLambda | FromDelay LazyReason

public export
record LiftInfo where
  constructor MkLiftInfo
  parent : Name
  origin : LiftOrigin
  params : Nat

data Lifts : Type where
data Captures : Type where

record LiftState where
  constructor MkLiftState
  basename : Name
  nextName : Int
  lifted : List (Name, RCDef)
  infos : List (Name, LiftInfo)

||| One function body being normalized: the id of every name bound in it,
||| its scope innermost first (the order a lifted lambda takes its
||| captures in), and, in a lambda, the outer names it captures, each
||| numbered where it is first read.
record Frame where
  constructor MkFrame
  env : SortedMap Name LocalId
  scope : List Name
  captures : Maybe (Ref Captures (SortedMap Name LocalId))

bindName : Name -> LocalId -> Frame -> Frame
bindName x i fr = { env $= insert x i, scope $= (x ::) } fr

lookupVar : {auto v : Ref VarId Int} -> Frame -> Name -> Core LocalId
lookupVar fr x = case lookup x (env fr) of
    Just i => pure i
    Nothing => case captures fr of
        Nothing => throw $ InternalError "[rc2] normalize: \{show x} is not in scope"
        Just ref => do
            caps <- get Captures {ref}
            case lookup x caps of
                 Just i => pure i
                 Nothing => do
                     i <- freshVarId
                     put Captures {ref} (insert x i caps)
                     pure i

genName : {auto l : Ref Lifts LiftState} -> Core Name
genName = do
    st <- get Lifts
    put Lifts ({ nextName := nextName st + 1 } st)
    pure $ mkName (basename st) (nextName st)
  where
    mkName : Name -> Int -> Name
    mkName (NS ns b) i = NS ns (mkName b i)
    mkName (UN n) i = MN (displayUserName n) i
    mkName (DN _ n) i = mkName n i
    mkName (CaseBlock outer inner) i = MN ("case block in " ++ outer ++ " (" ++ show inner ++ ")") i
    mkName (WithBlock outer inner) i = MN ("with block in " ++ outer ++ " (" ++ show inner ++ ")") i
    mkName n i = MN (show n) i

||| Check if Constant is a two-way Bool (0 or 1).
constantBoolValue : Constant -> Maybe Bool
constantBoolValue (I 0) = Just False
constantBoolValue (I 1) = Just True
constantBoolValue (I8 0) = Just False
constantBoolValue (I8 1) = Just True
constantBoolValue (I16 0) = Just False
constantBoolValue (I16 1) = Just True
constantBoolValue (I32 0) = Just False
constantBoolValue (I32 1) = Just True
constantBoolValue (I64 0) = Just False
constantBoolValue (I64 1) = Just True
constantBoolValue (B8 0) = Just False
constantBoolValue (B8 1) = Just True
constantBoolValue (B16 0) = Just False
constantBoolValue (B16 1) = Just True
constantBoolValue (B32 0) = Just False
constantBoolValue (B32 1) = Just True
constantBoolValue (B64 0) = Just False
constantBoolValue (B64 1) = Just True
constantBoolValue (BI 0) = Just False
constantBoolValue (BI 1) = Just True
constantBoolValue _ = Nothing

||| If `alts` and `mDef` form an exhaustive two-way Bool match,
||| return the (True, False) branch pair; otherwise Nothing.
boolBranches : List NamedConstAlt -> Maybe NamedCExp -> Maybe (NamedCExp, NamedCExp)
boolBranches [MkNConstAlt c body] (Just other) =
    case constantBoolValue c of
         Just True  => Just (body, other)
         Just False => Just (other, body)
         Nothing    => Nothing
boolBranches [MkNConstAlt c1 b1, MkNConstAlt c2 b2] Nothing =
    case (constantBoolValue c1, constantBoolValue c2) of
         (Just True, Just False) => Just (b1, b2)
         (Just False, Just True) => Just (b2, b1)
         _ => Nothing
boolBranches _ _ = Nothing

||| A closure application's head and all its arguments: nested
||| applications of something other than a name are one application
||| (`doc/rapp-nary-closure-apply.md`). A `Force` is not an application
||| (`RForce`, `doc/lazy-memoization.md`).
appChain : NamedCExp -> List NamedCExp -> (NamedCExp, List NamedCExp)
appChain e@(NmApp _ (NmRef _ _) _) acc = (e, acc)
appChain (NmApp _ g as) acc = appChain g (as ++ acc)
appChain g acc = (g, acc)

nmFC : NamedCExp -> FC
nmFC (NmLocal fc _) = fc
nmFC (NmRef fc _) = fc
nmFC (NmLam fc _ _) = fc
nmFC (NmLet fc _ _ _) = fc
nmFC (NmApp fc _ _) = fc
nmFC (NmCon fc _ _ _ _) = fc
nmFC (NmOp fc _ _) = fc
nmFC (NmExtPrim fc _ _) = fc
nmFC (NmForce fc _ _) = fc
nmFC (NmDelay fc _ _) = fc
nmFC (NmConCase fc _ _ _) = fc
nmFC (NmConstCase fc _ _ _) = fc
nmFC (NmPrimVal fc _) = fc
nmFC (NmErased fc) = fc
nmFC (NmCrash fc _) = fc

||| `fieldName` of the C struct `structName`, resolved against the program's
||| `%foreign` signatures (`StructTable`).
structField : {auto st : Ref StructTable (SortedMap String (List (String, CFType)))} ->
              FC -> (structName : String) -> (fieldName : String) -> Core StructField
structField fc structName fieldName = do
    tbl <- get StructTable
    let Just fs = lookup structName tbl
        | Nothing => throw $ GenericMsg fc "[rc2] struct \{structName} is used by getField/setField but appears in no %foreign signature"
    let Just (Element ty isField) = lookupField fieldName fs
        | Nothing => throw $ GenericMsg fc "[rc2] struct \{structName} has no field \{fieldName} in its %foreign declaration"
    pure (MkStructField structName fs fieldName ty isField)

data Arities : Type where

||| How many parameters each function takes: the program's own, and in an
||| incremental compile the imported ones, from their compiled definitions
||| (doc/incremental-compile.md, "Calls of the wrong arity").
record ArityTable where
  constructor MkArityTable
  own : SortedMap Name Nat
  incremental : Bool

arityOf : {auto c : Ref Ctxt Defs} -> {auto ar : Ref Arities ArityTable} -> Name -> Core (Maybe Nat)
arityOf n = do
    t <- get Arities
    case lookup n (own t) of
         Just a => pure (Just a)
         Nothing =>
             if not (incremental t) then pure Nothing
             else do
                 defs <- get Ctxt
                 Just gdef <- lookupCtxtExact n (gamma defs)
                     | Nothing => pure Nothing
                 pure $ case compexpr gdef of
                     Just (MkFun args _) => Just (length args)
                     _ => Nothing

0 Norm : Type -> Type
Norm a = {auto c : Ref Ctxt Defs} -> {auto ar : Ref Arities ArityTable} ->
         {auto v : Ref VarId Int} -> {auto st : Ref StructTable (SortedMap String (List (String, CFType)))} ->
         {auto l : Ref Lifts LiftState} -> a

mutual
    ||| Let-bind compound expressions to fresh locals to ensure ANF normal form.
    bindOne : Norm (Frame -> NamedCExp -> (RCLocal -> Core RCExp) -> Core RCExp)
    bindOne fr (NmLocal fc x) k = k (RCLoc !(lookupVar fr x))
    bindOne fr (NmErased fc) k = k RCErased
    bindOne fr (NmPrimVal fc WorldVal) k = k RCWorld
    bindOne fr e@(NmPrimVal fc c) k =
        case litRep c of
             Just _  => k (RCConst c)
             Nothing => case c of
                  Str _ => k (RCConst c)
                  BI _  => k (RCConst c)
                  _     => bindCompound fr e k
    bindOne fr e@(NmCon fc n ci tag []) k =
        if isNullCon ci
           then k RCNull
           else case tag of
                     Just t  => k (RCEmptyCon n ci t)
                     Nothing => bindCompound fr e k
    bindOne fr e k = bindCompound fr e k

    bindCompound : Norm (Frame -> NamedCExp -> (RCLocal -> Core RCExp) -> Core RCExp)
    bindCompound fr e k
        = do i <- freshVarId
             eRC <- normalize fr e
             let rep = maybe RBoxed (RNative . TPrim) (repOf eRC)
             rest <- k (RCLoc i)
             pure $ RLet (nmFC e) i rep eRC rest

    bindMany : Norm (Frame -> List NamedCExp -> (List RCLocal -> Core RCExp) -> Core RCExp)
    bindMany fr [] k = k []
    bindMany fr (x :: xs) k =
        bindOne fr x (\rx => bindMany fr xs (\rxs => k (rx :: rxs)))

    bindManyV : Norm (Frame -> Vect n NamedCExp -> (Vect n RCLocal -> Core RCExp) -> Core RCExp)
    bindManyV fr [] k = k []
    bindManyV fr (x :: xs) k =
        bindOne fr x (\rx => bindManyV fr xs (\rxs => k (rx :: rxs)))

    normalize : Norm (Frame -> NamedCExp -> Core RCExp)
    normalize fr (NmLocal fc x) = pure $ RV fc (RCLoc !(lookupVar fr x))
    normalize fr (NmRef fc n) = call fc n []
    normalize fr (NmLam fc x b) = lambda fr fc FromLambda [x] b
    -- A body that is already a value computes nothing when forced, so it
    -- is that value, with no cell; `RForce` returns a non-cell as is
    -- (doc/lazy-memoization.md, "`Delay`").
    normalize fr (NmDelay fc lr b) =
        if isValue b
           then normalize fr b
           else do
               (n, locs) <- lift fr fc (FromDelay lr) [] b
               pure $ RDelay fc lr n locs
      where
        -- Not a bare variable: it may itself be a lazy value, which
        -- `Force` must return rather than force.
        isValue : NamedCExp -> Bool
        isValue (NmPrimVal _ _) = True
        isValue (NmErased _) = True
        isValue (NmLam _ _ _) = True
        isValue (NmCon _ _ _ _ args) = all atomic args
        isValue _ = False
    normalize fr (NmApp fc (NmRef _ n) args) =
        bindMany fr args (call fc n)
    normalize fr e@(NmApp fc _ _) = applyChain fr fc e
    normalize fr (NmForce fc lr t) = bindOne fr t (\tl => pure $ RForce fc lr tl [])
    normalize fr (NmLet fc x val body) = do
        i <- freshVarId
        valRC <- normalize fr val
        let rep = maybe RBoxed (RNative . TPrim) (repOf valRC)
        bodyRC <- normalize (bindName x i fr) body
        pure $ RLet fc i rep valRC bodyRC
    normalize fr (NmCon fc n ci tag args) =
        -- reuseFrom is always Nothing here -- Compiler.RC2.Opts.Reuse fills
        -- it in as its own dedicated pass, after Phase 1 and 2 are both
        -- done (see RCExp.idr's own doc comment on RCon).
        bindMany fr args (\locs => pure $ RCon fc n ci tag locs Nothing)
    normalize fr (NmOp fc op args) =
        -- postDrop is always [] here -- Phase 2 (`annotate`) fills it in
        -- once ownership is known (see RCExp.idr's ROp doc comment).
        bindManyV fr args (\locs => pure $ ROp fc Nothing op locs [])
    -- `getField`/`setField` become dedicated RStructGet/RStructSet
    -- nodes (doc/c-struct-support.md, "Design"); the argument shapes
    -- are that document's "A concrete example".
    normalize fr (NmExtPrim fc (NS _ (UN (Basic "prim__getField"))) [sn, _, _, sv, fn, _]) =
        bindOne fr sn (\snl => bindOne fr sv (\svl => bindOne fr fn (\fnl =>
            case (snl, fnl) of
                 (RCConst (Str structName), RCConst (Str fieldName)) =>
                     (\sf => RStructGet fc svl sf []) <$> structField fc structName fieldName
                 _ => throw $ InternalError
                        (notInlinedStructFieldMarker ++ " prim__getField: struct/field name must be string literals"))))
    normalize fr (NmExtPrim fc (NS _ (UN (Basic "prim__setField"))) [sn, _, _, sv, fn, _, vl, _]) =
        bindOne fr sn (\snl => bindOne fr sv (\svl => bindOne fr fn (\fnl => bindOne fr vl (\vll =>
            case (snl, fnl) of
                 (RCConst (Str structName), RCConst (Str fieldName)) =>
                     (\sf => RStructSet fc svl sf vll []) <$> structField fc structName fieldName
                 _ => throw $ InternalError
                        (notInlinedStructFieldMarker ++ " prim__setField: struct/field name must be string literals")))))
    normalize fr (NmExtPrim fc p args) =
        bindMany fr args (\locs => pure $ RExtPrim fc Nothing p locs [])
    -- A case with no alternative and no default has no value to give. Idris itself turns the empty `case`
    -- of its source into a crash, so this is not expected. One with only a default is that default, which
    -- `mkConCase`/`mkConstCase` make of it below. The IR holds no case without an alternative:
    -- `RConCase`/`RConstCase` carry a proof of one, and `rcexpr-lint` reports one in a dump.
    normalize fr (NmConCase fc _ [] Nothing) = pure $ RCrash fc noAlternativesMsg
    normalize fr (NmConstCase fc _ [] Nothing) = pure $ RCrash fc noAlternativesMsg
    normalize fr (NmConCase fc sc alts mDef) =
        bindOne fr sc (\scl => do
            alts' <- traverse (normalizeConAlt fr) alts
            mDef' <- traverseOpt (normalize fr) mDef
            pure $ mkConCase fc scl alts' mDef')
    normalize fr (NmConstCase fc sc alts mDef) = do
        -- `MkRConstAlt`: the constants of a case are pairwise different, which later passes rely on
        whenJust (duplicateConst (map (\(MkNConstAlt c _) => c) alts)) $ \c =>
            throw $ InternalError "[rc2] normalize: a constant case with the constant \{show c} twice, at \{show fc}"
        fused <- tryFuseCompare fr sc alts mDef
        case fused of
             Just e => pure e
             Nothing =>
                 bindOne fr sc (\scl => do
                     alts' <- traverse (\(MkNConstAlt c b) => MkRConstAlt (c ::: []) <$> normalize fr b) alts
                     mDef' <- traverseOpt (normalize fr) mDef
                     pure $ mkConstCase fc scl alts' mDef')
    normalize fr (NmPrimVal fc c) = pure $ RPrimVal fc c
    normalize fr (NmErased fc) = pure $ RErased fc
    normalize fr (NmCrash fc msg) = pure $ RCrash fc msg

    applyChain : Norm (Frame -> FC -> NamedCExp -> Core RCExp)
    applyChain fr fc e = case appChain e [] of
        (base, []) => normalize fr base
        (base, x :: xs) =>
            bindOne fr base (\basel => bindOne fr x (\xl => bindMany fr xs (\xsl => pure $ RApp fc Nothing basel (xl ::: xsl))))

    ||| A call of a global, made to take as many arguments as the function
    ||| has parameters: fewer is a partial application, more applies its
    ||| result to the rest. Upstream does this for a whole program only
    ||| (doc/incremental-compile.md, "Calls of the wrong arity").
    call : Norm (FC -> Name -> List RCLocal -> Core RCExp)
    call fc n locs = case !(arityOf n) of
        Nothing => pure $ RAppName fc Nothing n locs
        Just a =>
            if length locs < a then pure $ RUnderApp fc n (minus a (length locs)) locs
            else case splitAt a locs of
                (_, []) => pure $ RAppName fc Nothing n locs
                (now, x :: rest) => do
                    i <- freshVarId
                    pure $ RLet fc i RBoxed (RAppName fc Nothing n now) (RApp fc Nothing (RCLoc i) (x ::: rest))

    normalizeConAlt : Norm (Frame -> NamedConAlt -> Core RConAlt)
    normalizeConAlt fr (MkNConAlt n ci tag args body) = do
        argIds <- traverse (const freshVarId) args
        let fr' = foldr (\(x, i), f => bindName x i f) fr (zip args argIds)
        MkRConAlt n ci tag argIds <$> normalize fr' body

    ||| A lambda (nested ones merged) becomes a definition of its own,
    ||| taking the names it captures, in scope order, then its own
    ||| parameters; here it is a partial application of that definition.
    lambda : Norm (Frame -> FC -> LiftOrigin -> List Name -> NamedCExp -> Core RCExp)
    lambda fr fc origin bound (NmLam _ x b) = lambda fr fc origin (x :: bound) b
    lambda fr fc origin bound body = do
        (n, locs) <- lift fr fc origin bound body
        pure $ RUnderApp fc n (length bound) locs

    ||| The definition `lambda` builds, and the captures to pass it. A
    ||| `Delay` uses it directly with no parameters of its own (its body
    ||| is never merged with a lambda inside it): the thunk.
    lift : Norm (Frame -> FC -> LiftOrigin -> List Name -> NamedCExp -> Core (Name, List RCLocal))
    lift fr fc origin bound body = do
        ref <- newRef Captures (the (SortedMap Name LocalId) empty)
        boundIds <- traverse (const freshVarId) bound
        let inner = MkFrame (fromList (zip bound boundIds)) (bound ++ scope fr) (Just ref)
        bodyRC <- normalize inner body
        caps <- get Captures {ref}
        let ordered = sortBy (\(a, _), (b, _) => compare (position a) (position b)) (SortedMap.toList caps)
        locs <- traverse (\(x, _) => RCLoc <$> lookupVar fr x) ordered
        n <- genName
        st <- get Lifts
        put Lifts ({ lifted $= ((n, MkRCFun (map (\(_, i) => (i, RBoxed)) ordered ++ map (\i => (i, RBoxed)) (reverse boundIds)) RBoxed False bodyRC) ::)
                   , infos $= ((n, MkLiftInfo (basename st) origin (length bound)) ::) } st)
        pure (n, locs)
      where
        position : Name -> Nat
        position x = maybe (length (scope fr)) finToNat (findIndex (== x) (scope fr))

    ||| Shared body for each `tryFuseCompare` clause below, each of which
    ||| matches one comparison constructor directly so that `args` is a
    ||| `Vect 2` and the `IsCmp` proof is at hand.
    tryFuseCompareOp : Norm (Frame -> FC -> CmpOp -> Vect 2 NamedCExp ->
                             List NamedConstAlt -> Maybe NamedCExp -> Core (Maybe RCExp))
    tryFuseCompareOp fr fc op args alts mDef =
        if not (nativeEligible (cmpOpTy op) || boxedCmpEligible (cmpOpTy op))
           then pure Nothing
           else case boolBranches alts mDef of
                     Nothing => pure Nothing
                     Just (trueL, falseL) => do
                         trueRC <- normalize fr trueL
                         falseRC <- normalize fr falseL
                         Just <$> bindManyV fr args (\locs => pure $ RCmpCase fc op locs [] trueRC falseRC)

    ||| If `sc` is a native-eligible boolean comparison and `alts`/`mDef`
    ||| form a two-way match on Idris2's own Bool encoding, fuse the whole
    ||| thing into an `RCmpCase`: the comparison's Boxed Bool is never
    ||| materialised. `Nothing` leaves `normalize` to its ordinary case.
    tryFuseCompare : Norm (Frame -> NamedCExp -> List NamedConstAlt -> Maybe NamedCExp -> Core (Maybe RCExp))
    tryFuseCompare fr (NmOp fc (LT ty) args) alts mDef = tryFuseCompareOp fr fc (Element (LT ty) IsLT) args alts mDef
    tryFuseCompare fr (NmOp fc (GT ty) args) alts mDef = tryFuseCompareOp fr fc (Element (GT ty) IsGT) args alts mDef
    tryFuseCompare fr (NmOp fc (EQ ty) args) alts mDef = tryFuseCompareOp fr fc (Element (EQ ty) IsEQ) args alts mDef
    tryFuseCompare fr (NmOp fc (LTE ty) args) alts mDef = tryFuseCompareOp fr fc (Element (LTE ty) IsLTE) args alts mDef
    tryFuseCompare fr (NmOp fc (GTE ty) args) alts mDef = tryFuseCompareOp fr fc (Element (GTE ty) IsGTE) args alts mDef
    tryFuseCompare _ _ _ _ = pure Nothing

------------------------------------------------------------------------
-- Phase 2: reference-counting annotation (RCExp -> RCExp)
--
-- Ownership bookkeeping: what's "owned" vs. still needed later, so must be
-- borrowed. A borrow materialises as an explicit `RDup` node wrapping the
-- consuming expression.

Owned : Type
Owned = SortedSet RCLocal

||| Wrap `e` in an RDup for each variable in `needed` (order doesn't
||| matter between independent increments).
wrapDups : FC -> List LocalId -> RCExp -> RCExp
wrapDups fc needed e = foldr (\i, acc => RDup fc i 0 acc) e needed

||| Fold `f` over every RConAlt's own body and (if present) the default,
||| unioning the `SortedSet RCLocal` results -- the shared shape behind
||| both `nativeLocalsR`'s and `alwaysUnboxedBoxedLocalsR`'s own RConCase
||| cases (they only differ in which function they recurse with).
foldConAltsR : (RCExp -> SortedSet RCLocal) -> List RConAlt -> Maybe RCExp -> SortedSet RCLocal
foldConAltsR f alts mDef =
    let altsNs = map (\(MkRConAlt _ _ _ _ body) => f body) alts in
    concat $ maybe altsNs (\d => f d :: altsNs) mDef

||| As `foldConAltsR`, for `RConstAlt`.
foldConstAltsR : (RCExp -> SortedSet RCLocal) -> List RConstAlt -> Maybe RCExp -> SortedSet RCLocal
foldConstAltsR f alts mDef =
    let altsNs = map (\(MkRConstAlt _ body) => f body) alts in
    concat $ maybe altsNs (\d => f d :: altsNs) mDef

||| Every RLet-bound local Phase 1 decided is Native, collected once per
||| top-level definition so Phase 2 can consult it directly. A native
||| local's *use* carries no Rep information of its own (only the RLet
||| node that bound it does), and it never participates in reference
||| counting at all -- no refcount, so it must never be dup'd, dropped, or
||| freed, regardless of how many times or where it's read. Operates on
||| Phase 1's output, before `annotate` has inserted any RDup/RDrop/RFree,
||| so no case for those is needed here.
nativeLocalsR : RCExp -> SortedSet RCLocal
nativeLocalsR (RLet _ var rep value body) =
    let vs = union (nativeLocalsR value) (nativeLocalsR body) in
    case rep of
         RBoxed => vs
         -- RInlineNative never actually produced until `annotate` (Phase 2)
         -- runs, which is strictly after this (Phase-1-output-consuming)
         -- function -- same native-ness as RNative regardless, kept total
         -- rather than assumed unreachable.
         _ => insert (RCLoc var) vs
nativeLocalsR (RConCase _ _ alts mDef) = foldConAltsR nativeLocalsR alts mDef
nativeLocalsR (RConstCase _ _ alts mDef) = foldConstAltsR nativeLocalsR alts mDef
nativeLocalsR (RCmpCase _ _ _ _ t f) = union (nativeLocalsR t) (nativeLocalsR f)
nativeLocalsR (RMemoize _ _ _ body) = nativeLocalsR body
nativeLocalsR _ = empty

||| `args`, filtered down to the genuine `RCLoc`s among them, if `mty`
||| says they're at an always-unboxed operand position -- the shared
||| core of `alwaysUnboxedBoxedLocalsR`'s ROp and RCmpCase cases, which
||| only differ in *how* they derive `mty`: an `ROp`'s own operand type
||| needs `opArgTyFor`'s Cast-source refinement (its operand type can
||| differ from its result type); a comparison's is already exactly its
||| shared operand type (`cmpOpTy`), no refinement needed.
alwaysUnboxedArgs : Maybe PrimType -> Vect n RCLocal -> SortedSet RCLocal
alwaysUnboxedArgs Nothing _ = empty
alwaysUnboxedArgs (Just ty) args =
    if alwaysUnboxed ty then fromList (filter isRealLoc (toList args)) else empty
  where
    isRealLoc : RCLocal -> Bool
    isRealLoc (RCLoc _) = True
    isRealLoc _ = False

||| Every genuine RCLoc that is an operand of a native op at a position
||| whose PrimType is `Types.alwaysUnboxed` (Int8/16/32, Bits8/16/32,
||| Char) on every path through its scope (`Types.onEveryPath`), or that
||| a `let` binds to an immediate: such a local is a tagged pointer at
||| every execution, regardless of how else it's declared (typically a
||| Boxed function argument -- the calling convention itself is
||| unchanged). One use site is not evidence for the whole variable: a
||| local whose type depends on a value (`Value t`) has a different type
||| in each branch of the `case` on `t`. Folded into
||| `natives` in annotateDef alongside nativeLocalsR's genuinely-native
||| locals -- both end up meaning the same thing to every consumer of
||| `natives` (`splitBorrows`, `boxedOperands`, `RV`, RLet's owned'/
||| dropDeadLet): no dup/drop/free, ever, for this local. The difference
||| is *why*: nativeLocalsR's locals have no refcount because they're
||| not even boxed; this function's locals are boxed and do have one,
||| it's just that idris2rc2_dup/drop/free on them were always going to
||| be unconditional no-ops (support/rc2/idris2rc2_datatypes.h), so generating the
||| calls at all is pure waste. Operates on Phase 1's output, same as
||| nativeLocalsR and for the same reason.
alwaysUnboxedBoxedLocalsR : RCExp -> SortedSet RCLocal
alwaysUnboxedBoxedLocalsR e = union (producers e) (onEveryPath operands e)
  where
    -- An operand read is evidence only when every path through the local's scope makes one
    -- (`Types.onEveryPath`): a local whose type depends on a value is a `Bits8` in the branch that reads
    -- it so and a `String` in another. A delayed op is not a read here.
    operands : RCExp -> SortedSet RCLocal
    operands (ROp _ Nothing op args _) = alwaysUnboxedArgs (map (\ty => opArgTyFor ty op) (opResultRep op)) args
    operands (RCmpCase _ op args _ _ _) = alwaysUnboxedArgs (Just (cmpOpTy op)) args
    operands _ = empty

    ||| A Boxed `let` bound directly to an op whose result is an immediate although
    ||| the op runs on the boxed path (`Types.immediateResultOp`: a `Char` out of a
    ||| string, a cast to a small type). Producer-side evidence, as `boolProducer`.
    immProducer : Rep -> RCExp -> Bool
    immProducer RBoxed (ROp _ Nothing op _ _) = immediateResultOp op
    -- the op under the `let`s of its own operands (`Types.repOf` peels them the same way)
    immProducer RBoxed (RLet _ _ _ _ body) = immProducer RBoxed body
    immProducer _ _ = False

    ||| A `let` bound directly to an erased value, the world token, or the
    ||| unit that a store into a hole or a C struct field returns: C `NULL`,
    ||| which `idris2rc2_dup`/`drop` skip anyway.
    nullProducer : RCExp -> Bool
    nullProducer (RErased _) = True
    nullProducer (RV _ RCErased) = True
    nullProducer (RV _ RCWorld) = True
    nullProducer (RPrimVal _ WorldVal) = True
    nullProducer (RFill {}) = True
    nullProducer (RStructSet {}) = True
    nullProducer _ = False

    ||| A Boxed `let` bound directly to a comparison primitive: its value is
    ||| `idris2rc2_mkBool(..)`, an immediate (`Types.boolResultOp`). Producer-side
    ||| evidence only; a local bound any other way (a call, a case, an alias)
    ||| stays tracked even if it happens to hold a Bool.
    boolProducer : Rep -> RCExp -> Bool
    boolProducer RBoxed (ROp _ Nothing op _ _) = boolResultOp op
    boolProducer _ _ = False

    -- the locals a `let` binds to an immediate: evidence wherever it is
    producers : RCExp -> SortedSet RCLocal
    producers (RLet _ var rep value body) =
        let vs = union (producers value) (producers body) in
        if boolProducer rep value || nullProducer value || immProducer rep value then insert (RCLoc var) vs else vs
    producers x = foldl (\acc, k => union acc (producers k)) empty (children x)

||| Which of `vars` need a dup: thread (and shrink) `owned` exactly as
||| before -- the *first* occurrence of an owned variable moves it (no dup
||| needed), any later occurrence (or one that was never owned to begin
||| with) needs a dup -- except a `natives`-listed local, which never needs
||| a dup (or any refcount op at all) no matter how it's used.
||| A local that is not a variable (`idOf` is `Nothing`) is skipped the same way (a constant,
||| `NULL` or an immortal static -- never a real refcounted heap value;
||| see RCExp.idr's module note on RCLocal).
splitBorrows : (natives : SortedSet RCLocal) -> Owned -> List RCLocal -> List LocalId
splitBorrows _ _ [] = []
splitBorrows natives owned (v :: vars) = case idOf v of
    Nothing => splitBorrows natives owned vars
    Just i =>
        if contains v natives
            then splitBorrows natives owned vars
            else if contains v owned
                    then splitBorrows natives (delete v owned) vars
                    else i :: splitBorrows natives owned vars

splitBorrowsV : (natives : SortedSet RCLocal) -> Owned -> Vect n RCLocal -> List LocalId
splitBorrowsV natives owned = splitBorrows natives owned . toList

||| Which of `vars` are their own last use here (still in `owned`, not
||| `natives`) -- for `RStructGet`/`RStructSet` (see doc/c-struct-support.md's
||| "Design" section): a plain C pointer dereference/field read never
||| needs a `dup` the way an `ROp` operand can (there's no C-level
||| reason to copy a pointer, or reread an already-Boxed operand's own
||| field, just to use it), but an operand still needs dropping once
||| read if this is genuinely its last use, or it leaks. Unlike
||| `splitBorrows`, never inserts a `dup` for a still-alive operand --
||| there's nothing to do here for one. Processed left-to-right,
||| consuming `owned` as it goes (mirroring `splitBorrows`'s own
||| occurrence-order handling), so the same local occurring twice (a
||| degenerate case -- e.g. `RStructSet`'s `structVar`/`value` happening
||| to be the same local) is only marked drop-worthy on its first
||| occurrence, not both.
dropIfLastUse : (natives : SortedSet RCLocal) -> Owned -> List RCLocal -> List LocalId
dropIfLastUse _ _ [] = []
dropIfLastUse natives owned (v :: vars) = case idOf v of
    Nothing => dropIfLastUse natives owned vars
    Just i =>
        if contains v natives
            then dropIfLastUse natives owned vars
            else if contains v owned
                    then i :: dropIfLastUse natives (delete v owned) vars
                    else dropIfLastUse natives owned vars

||| Which of an `ROp`'s operands need dropping once it's done reading
||| them -- i.e. every genuinely Boxed one (native locals and RCConst
||| never had a refcount to drop; see RCExp.idr's module notes on both),
||| with one entry per *occurrence* so a repeated operand (`x + x`) gets
||| dropped once per read. Unlike `splitBorrows`, this doesn't consult
||| `owned` at all: an op's read always needs exactly one drop per Boxed
||| occurrence regardless of whether that occurrence was moved-in
||| (owned) or dup'd-for-borrow -- the dup (if any) exists precisely to
||| give this read its own reference to consume. Becomes `ROp`'s
||| `postDrop` field (see its doc comment) -- this is the one place
||| Compiler.RC2.Emit lowers this decision rather than re-deriving it.
boxedOperands : (natives : SortedSet RCLocal) -> List RCLocal -> List LocalId
boxedOperands natives = mapMaybe (\v => if contains v natives then Nothing else idOf v)

mutual
    branchBody : SortedSet RCLocal -> SortedSet RCLocal -> RCExp -> Core RCExp
    branchBody natives ownedWithArgs body = do
        -- `ownedUsedIn` rather than `intersection ... (freeLocalsR body)`:
        -- the same answer, without building a set of every local below
        -- this arm just to keep the handful this scope owns. See its own
        -- doc comment for the measurement that motivated it.
        let actualOwned = ownedUsedIn ownedWithArgs body
        let shouldDrop = mapMaybe idOf (Prelude.toList (difference ownedWithArgs actualOwned))
        rest <- annotate natives actualOwned body
        pure $ case shouldDrop of
                    [] => rest
                    _  => RDrop emptyFC shouldDrop rest

    annotate : SortedSet RCLocal -> Owned -> RCExp -> Core RCExp
    -- A constant (`RCConst`, `RCEmptyCon`, `RCNull`, `RCErased`, `RCWorld`, an immortal
    -- `RCConstCon`/`RCConstPartial`) has no reference count, so it is read as it is:
    -- `ConstFold` can fold a `case` down to a bare `RV` of one, and only a variable
    -- can be dup'd (`idOf`).
    annotate natives owned (RV fc v) =
        pure $ if contains v natives || contains v owned then RV fc v
                 else maybe (RV fc v) (\i => RDup fc i 0 (RV fc v)) (idOf v)
    annotate natives owned (RAppName fc lazy n args) =
        pure $ wrapDups fc (splitBorrows natives owned args) (RAppName fc lazy n args)
    annotate natives owned (RUnderApp fc n missing args) =
        pure $ wrapDups fc (splitBorrows natives owned args) (RUnderApp fc n missing args)
    annotate natives owned (RDelay fc lr n caps) =
        pure $ wrapDups fc (splitBorrows natives owned caps) (RDelay fc lr n caps)
    annotate natives owned (RApp fc lazy c args) =
        pure $ wrapDups fc (splitBorrows natives owned (c :: forget args)) (RApp fc lazy c args)
    annotate natives owned (RLet fc var rep value body) = do
        -- Only `var` itself and the currently-owned locals are ever
        -- asked about below, so `ownedUsedIn` answers both questions in
        -- one early-exiting walk instead of building `freeLocalsR body`
        -- -- a set of every local in the rest of the chain -- at every
        -- single `RLet`. See `ownedUsedIn`'s own doc comment.
        let usedVars = ownedUsedIn (insert (RCLoc var) owned) body
        let borrowVal = delete (RCLoc var) usedVars
        -- Never add a `natives`-listed local to `owned` -- whether it's
        -- Native (no refcount at all) or a Boxed-but-alwaysUnboxed local
        -- (has one, but dup/drop on it are unconditional no-ops anyway,
        -- see alwaysUnboxedBoxedLocalsR's comment), it has nothing for
        -- `owned` to track (see `splitBorrows`/`RV` above, which are
        -- what actually decide whether a use needs a dup; this just
        -- keeps `owned` itself limited to locals that genuinely need
        -- tracking, which `dropUnusedOwnedVars`/`branchBody` rely on).
        let owned' = if contains (RCLoc var) natives
                        then borrowVal
                        else if contains (RCLoc var) usedVars then insert (RCLoc var) borrowVal else borrowVal
        valueRC <- annotate natives (owned `difference` borrowVal) value
        bodyRC <- annotate natives owned' body
        if contains (RCLoc var) usedVars
           then pure $ RLet fc var (inlineableRep rep valueRC var bodyRC) valueRC bodyRC
           else pure $ RLet fc var rep valueRC (dropDeadLet fc natives rep var valueRC bodyRC)
      where
        ||| Narrow `RNative ty` to `RInlineNative ty` when `valueRC` is a bare
        ||| `ROp` and `var` is used exactly once in `bodyRC`; otherwise `rep`
        ||| is unchanged. See rc2/doc/native-type-inference.md, "`InlineMap`".
        inlineableRep : Rep -> RCExp -> LocalId -> RCExp -> Rep
        inlineableRep (RNative ty) (ROp {}) var bodyRC =
            if countUsesR (RCLoc var) bodyRC == 1 then RInlineNative ty else RNative ty
        inlineableRep rep _ _ _ = rep

        ||| Wrap `body` in the cleanup for a single dead variable: an unconditional
        ||| `RFree` if `value` (its birthplace) is a provably-unshared fresh
        ||| allocation, otherwise the ordinary checked `RDrop`. Never wraps at all
        ||| for a native (unboxed, unrefcounted) local, or for a Boxed local
        ||| that's in `natives` anyway (alwaysUnboxedBoxedLocalsR -- see its own
        ||| comment for why that's just as unconditionally a no-op).
        dropDeadLet : FC -> SortedSet RCLocal -> Rep -> LocalId -> RCExp -> RCExp -> RCExp
        dropDeadLet fc natives RBoxed loc value body =
            if contains (RCLoc loc) natives
               then body
               else if freeableShape value
                       then RFree fc loc body
                       else RDrop fc [loc] body
          where
            ||| Whether a just-built value (still in its pre-annotation, Phase 1
            ||| shape) is provably a brand-new, never-shared heap allocation:
            ||| constructing it always initialises refcount=1, and since we're
            ||| looking at it in exactly the position it was created, no other code
            ||| has had a chance to dup the reference yet. Safe to skip the refcount
            ||| check and free unconditionally (`RFree`) if it turns out dead.
            ||| Peels through the same synthetic-let wrapper chain `Types.repOf` does.
            freeableShape : RCExp -> Bool
            freeableShape (RLet _ _ _ _ body) = freeableShape body
            freeableShape (RCon _ _ ci _ _ _) = not (isNullCon ci)
            -- A partial application is a fresh heap closure, except that `Emit` makes one
            -- over constants only a static (`rc2/doc/static-closures.md`); a variable
            -- among the captured values keeps it a fresh allocation.
            freeableShape (RUnderApp _ _ _ args) = any isVar args
              where
                isVar : RCLocal -> Bool
                isVar (RCLoc _) = True
                isVar _ = False
            freeableShape _ = False
        -- RNative/RInlineNative never need cleanup: neither is refcounted
        -- (RInlineNative never actually reaches here at all -- see
        -- `inlineableRep`'s own doc comment -- but kept total rather than
        -- assumed unreachable).
        dropDeadLet fc natives _ _ _ body = body
    annotate natives owned (RCon fc n ci tag args _) =
        -- reuseFrom stays Nothing -- Compiler.RC2.Opts.Reuse decides that in
        -- its own pass, after annotate is completely done (it needs the
        -- final RDrop lists this function produces, see its own module
        -- note).
        pure $ wrapDups fc (splitBorrows natives owned args) (RCon fc n ci tag args Nothing)
    annotate natives owned (ROp fc lazy op args _) =
        pure $ wrapDups fc (splitBorrowsV natives owned args)
                          (ROp fc lazy op args (boxedOperands natives (toList args)))
    -- Mirrors the ROp case immediately above exactly, deliberately
    -- primitive-agnostic (never inspects/branches on `p`): the
    -- compiler can't know in advance how every present-and-future
    -- ExtPrim's own C implementation handles its arguments' ownership,
    -- so `RExtPrim`'s args get the same borrow/move contract as an
    -- ordinary ROp's operands -- the callee is responsible for
    -- `idris2rc2_dup`-ing anything it wants to keep past the call (see
    -- `support/rc2/ioprims.c`), the same way any other FFI callee
    -- would. A bare pass-through (`owned` never consulted) would leak
    -- e.g. an IORef's own cell and fresh arguments -- see
    -- doc/c-struct-support.md's own addendum.
    annotate natives owned (RExtPrim fc lazy p args _) =
        pure $ wrapDups fc (splitBorrows natives owned args)
                          (RExtPrim fc lazy p args (boxedOperands natives args))
    -- Never calls splitBorrows/wrapDups -- see dropIfLastUse's own doc
    -- comment and doc/c-struct-support.md's "Design" section: neither
    -- structVar nor value is ever duplicated, only dropped if this use
    -- is genuinely the last one.
    annotate natives owned (RStructGet fc structVar sf _) =
        pure $ RStructGet fc structVar sf (dropIfLastUse natives owned [structVar])
    annotate natives owned (RForce fc lr v _) =
        pure $ RForce fc lr v (dropIfLastUse natives owned [v])
    annotate natives owned (RStructSet fc structVar sf value _) =
        pure $ RStructSet fc structVar sf value (dropIfLastUse natives owned [structVar, value])
    annotate natives owned (RHole fc cell field) = pure $ RHole fc cell field
    -- `value` is consumed like an `RCon` field; `hole` is only borrowed.
    annotate natives owned (RFill fc hole value _) =
        pure $ wrapDups fc (splitBorrows natives owned [value]) (RFill fc hole value (dropIfLastUse natives owned [hole]))
    annotate natives owned (RCmpCase fc op args _ t f) = do
        -- Unlike ROp (always a "value" with the caller -- an enclosing
        -- RLet -- responsible for pre-shrinking `owned` before handing
        -- it over, see RLet's own borrowVal/owned' split above),
        -- RCmpCase's own two continuations (t/f) mean *this* node must
        -- do that shrinking itself: an owned arg that's never
        -- referenced again in either branch is safe to fold into the
        -- comparison's own read (a move, consumed by postDrop below,
        -- no dup) and must NOT continue into `owned` for t/f -- passing
        -- the *unrestricted* `owned` there would make each branch's own
        -- `branchBody` (which drops anything owned it doesn't use) drop
        -- the same already-consumed arg a second time. An owned arg
        -- that *does* recur in a branch is left alone (splitBorrowsV
        -- below sees it as needing a dup instead, exactly `splitBorrows`'s
        -- ordinary borrow behaviour), same as any other owned local not
        -- touched by this restriction.
        let usedLater = union (ownedUsedIn owned t) (ownedUsedIn owned f)
        let argsSet = fromList (toList args)
        let deadArgs = intersection argsSet (owned `difference` usedLater)
        let liveArgs = argsSet `difference` deadArgs
        let ownedForBranches = owned `difference` deadArgs
        t' <- branchBody natives ownedForBranches t
        f' <- branchBody natives ownedForBranches f
        pure $ wrapDups fc (splitBorrowsV natives (owned `difference` liveArgs) args)
                          (RCmpCase fc op args (boxedOperands natives (toList args)) t' f')
    annotate natives owned (RConCase {ne} fc sc alts mDef) = do
        (alts' ** mDef' ** ne') <- traverseCase @{Applicative.CORE} (annotateConAlt natives owned sc) (branchBody natives owned) alts mDef ne
        pure $ RConCase {ne = ne'} fc sc alts' mDef'
    annotate natives owned (RConstCase {ne} fc sc alts mDef) = do
        (alts' ** mDef' ** ne') <- traverseCase @{Applicative.CORE} (annotateConstAlt natives owned) (branchBody natives owned) alts mDef ne
        pure $ RConstCase {ne = ne'} fc sc alts' mDef'
    annotate natives owned e@(RPrimVal _ _) = pure e
    annotate natives owned e@(RErased _) = pure e
    annotate natives owned e@(RCrash _ _) = pure e
    annotate natives owned (RDup fc v extra body) = RDup fc v extra <$> annotate natives owned body
    annotate natives owned (RDrop fc vars body) = RDrop fc vars <$> annotate natives owned body
    annotate natives owned (RFree fc v body) = RFree fc v <$> annotate natives owned body
    -- Never actually produced until Compiler.RC2.Opts.Reuse runs, which is
    -- strictly after annotate is done with the whole definition -- kept
    -- total (as a plain pass-through) rather than assuming that can
    -- never change.
    annotate natives owned (RReleaseReuse fc v body) = RReleaseReuse fc v <$> annotate natives owned body
    -- Never actually produced until Compiler.RC2.Opts.Reuse runs, which is
    -- strictly after annotate is done with the whole definition (see
    -- RReuseOffer's own doc comment) -- kept total (as a plain
    -- pass-through), same reasoning as RReleaseReuse just above.
    annotate natives owned (RReuseOffer fc sc dupOnShared dropOnUnique body) =
        RReuseOffer fc sc dupOnShared dropOnUnique <$> annotate natives owned body
    -- Never actually produced until Compiler.RC2.Opts.Loop runs, which is
    -- strictly after annotate is done with the whole definition (it
    -- rewrites already-annotated RAppName nodes in tail position, see
    -- RLoop's own doc comment) -- kept total (as a plain pass-through),
    -- same reasoning as RReleaseReuse just above.
    annotate natives owned (RLoop {sameLen} fc loopParams initial prologueDrop body) =
        RLoop fc loopParams initial prologueDrop <$> annotate natives owned body
    annotate natives owned e@(RLoopContinue _ _ _) = pure e
    -- Never actually produced until Compiler.RC2.Opts.DualABI runs, which is
    -- strictly after annotate is done with the whole definition (and
    -- after Compiler.RC2.Opts.Loop too, see RAppNameRep's own doc comment)
    -- -- kept total (as a plain pass-through), same reasoning as
    -- RReleaseReuse above.
    annotate natives owned e@(RAppNameRep _ _ _ _ _ _) = pure e
    -- Never actually produced until Compiler.RC2.Opts.DualABI's own later
    -- FFI-inline pass runs (Stage 5, strictly after Stage 4's own
    -- RAppNameRep rewrite -- see RAppFFIInline's own doc comment in
    -- RCExp.idr) -- kept total (as a plain pass-through), same
    -- reasoning as RAppNameRep just above.
    annotate natives owned e@(RAppFFIInline _ _ _ _ _ _) = pure e
    -- Only produced by Compiler.RC2.Opts.DualABI (doc/struct-return.md), same
    -- reasoning as RAppNameRep above.
    annotate natives owned e@(RRetPack _ _ _ _) = pure e
    annotate natives owned e@(RStackCon _ _ _ _ _) = pure e
    -- Made by Compiler.RC2.Opts.JoinPoints, the last pass: kept total, as RAppNameRep above.
    annotate natives owned e@(RJoin {}) = pure e
    annotate natives owned e@(RJump {}) = pure e
    -- RMemoize only ever wraps a whole top-level 0-argument definition's
    -- entire body (Compiler.RC2.RC2's own insertMemoize, inserted right
    -- after ConstFold, strictly before this pass runs -- see
    -- doc/caf-memoization.md), so "how body's own final value should be
    -- owned" is identical to "how a plain function's own return value
    -- is owned" -- already exactly what annotateDef's own branchBody
    -- call computes for the un-wrapped case. No sink-specific ownership
    -- bookkeeping needed here: recurse with the same natives/owned
    -- context, unchanged.
    annotate natives owned (RMemoize fc n rep body) =
        RMemoize fc n rep <$> annotate natives owned body

    annotateConAlt : SortedSet RCLocal -> Owned -> RCLocal -> RConAlt -> Core RConAlt
    annotateConAlt natives owned sc (MkRConAlt name ci tag args body) = do
        -- Matching NIL/NOTHING/ZERO/UNIT consumes `sc` itself (it was only
        -- ever a NULL check, no heap object to keep owning).
        let erased = isNullCon ci
        -- `natives`-listed fields (e.g. an Int8 field extracted from a
        -- constructor and later read in an arithmetic op) don't belong
        -- in `owned` either, same reasoning as RLet's owned' above.
        let ownedWithArgs = union (fromList (RCLoc <$> args) `difference` natives)
                                   (if erased then delete sc owned else owned)
        bodyRC <- branchBody natives ownedWithArgs body
        -- No RReuseOffer here yet -- Compiler.RC2.Opts.Reuse decides that
        -- afterward, using the RDrop list this produces (see its own
        -- module note).
        pure $ MkRConAlt name ci tag args bodyRC

    annotateConstAlt : SortedSet RCLocal -> Owned -> RConstAlt -> Core RConstAlt
    annotateConstAlt natives owned (MkRConstAlt c body) = MkRConstAlt c <$> branchBody natives owned body

||| `natives` for a definition's whole body: genuinely-native RLet
||| locals (`nativeLocalsR`) plus Boxed locals provably always
||| represented as a tagged pointer (`alwaysUnboxedBoxedLocalsR`) --
||| every consumer of `natives` (`splitBorrows`, `boxedOperands`, `RV`,
||| RLet's owned'/dropDeadLet, annotateConAlt) treats both exactly the
||| same: no dup/drop/free, ever, regardless of how or how many times
||| the local is used.
definitionNatives : (typedCase : Bool) -> RCExp -> SortedSet RCLocal
definitionNatives typedCase body =
    let base = union (nativeLocalsR body) (alwaysUnboxedBoxedLocalsR body)
    in if typedCase then union base (typedConstScrutinees body) else base

annotateDef : (typedCase : Bool) -> RCDef -> Core RCDef
annotateDef typedCase (MkRCFun args retRep isWorker body) = do
    let natives = definitionNatives typedCase body
    -- `natives`-listed args (see definitionNatives) don't belong in
    -- `owned` either -- same reasoning as RLet's owned' above -- so
    -- they're excluded before `branchBody`'s own dropUnusedOwnedVars
    -- ever sees them, rather than relying on it to notice they're
    -- unused later (they may well be used, just never via anything
    -- owned/dup/drop cares about). The whole function body is, in every
    -- way that matters here, just a branch whose "owned with args" is
    -- its own argument list -- `branchBody` already does exactly the
    -- drop-unused-then-annotate-then-wrap sequence this needs.
    let argsVars = fromList (RCLoc <$> map fst args) `difference` natives
    MkRCFun args retRep isWorker <$> branchBody natives argsVars body
annotateDef _ d@(MkRCCon _ _ _) = pure d
annotateDef _ d@(MkRCForeign _ _ _) = pure d
annotateDef typedCase (MkRCError body) = MkRCError <$> annotate (definitionNatives typedCase body) empty body

||| A `%foreign` declaration's own return type, peeled through
||| `CFIORes` (`Compiler.RC2.Util.peelIORes`), must not itself be a
||| `CFFun`: there is no working C shape for a `%foreign` call to hand
||| back a closure (upstream RefC's `makeFunction(...)` names a function
||| that exists nowhere). Unchecked, it surfaces only as an undefined
||| reference at link time; here it fails with the declaration's name.
checkForeignReturn : Name -> CFType -> Core ()
checkForeignReturn n ret =
    case peelIORes ret of
         CFFun _ _ => throw $ GenericMsg EmptyFC
             "[rc2] %foreign declaration \{show n}'s own return type is a function (CFFun) -- returning a closure from a %foreign declaration isn't supported"
         _ => pure ()

||| One top-level definition, then the lambdas lifted out of it, newest
||| first, and their `LiftInfo`s.
normalizeTop : {auto c : Ref Ctxt Defs} -> {auto ar : Ref Arities ArityTable} ->
               {auto v : Ref VarId Int} -> {auto st : Ref StructTable (SortedMap String (List (String, CFType)))} ->
               Name -> NamedDef -> Core (List (Name, RCDef), List (Name, LiftInfo))
normalizeTop n d = do
    l <- newRef Lifts (MkLiftState n 0 [] [])
    top <- case d of
        MkNmFun args body => do
            argIds <- traverse (const freshVarId) args
            let fr = MkFrame (fromList (zip args argIds)) args Nothing
            MkRCFun (map (\i => (i, RBoxed)) argIds) RBoxed False <$> normalize fr body
        MkNmError body => MkRCError <$> normalize (MkFrame empty [] Nothing) body
        MkNmCon tag arity nt => pure $ MkRCCon tag arity nt
        MkNmForeign ccs fargs ret => do
            checkForeignReturn n ret
            pure $ divertForeign n (MkRCForeign ccs fargs ret)
    st <- get Lifts
    pure ((n, top) :: lifted st, infos st)

||| Phase 1 over the whole program: `main` (as `__mainExpression`) and
||| its lifts first, then each definition followed by its own. In an
||| incremental compile, a definition whose `getField`/`setField` names
||| aren't literals (a constructor argument not yet inlined) is left
||| out with its lifts, to fail at link time only if it is used.
export
normalizeProgram : {auto c : Ref Ctxt Defs} -> {auto v : Ref VarId Int} -> {auto st : Ref StructTable (SortedMap String (List (String, CFType)))} ->
                   (incremental : Bool) -> Maybe NamedCExp -> List (Name, FC, NamedDef) ->
                   Core (List (Name, RCDef), SortedMap Name LiftInfo)
normalizeProgram incremental main defs = do
    let mainDef = maybe [] (\m => [(MN "__mainExpression" 0, MkNmFun [] m)]) main
    ar <- newRef Arities (MkArityTable (fromList (mapMaybe funArity defs)) incremental)
    groups <- traverse one (mainDef ++ map (\(n, _, d) => (n, d)) defs)
    pure (foldr (\(ds, _), acc => ds ++ acc) [] groups, fromList (foldr (\(_, is), acc => is ++ acc) [] groups))
  where
    funArity : (Name, FC, NamedDef) -> Maybe (Name, Nat)
    funArity (n, _, MkNmFun args _) = Just (n, length args)
    funArity _ = Nothing

    one : {auto ar : Ref Arities ArityTable} -> (Name, NamedDef) -> Core (List (Name, RCDef), List (Name, LiftInfo))
    one (n, d) =
        if not incremental then normalizeTop n d
        else catch (normalizeTop n d)
                   (\err => case err of
                                 InternalError msg =>
                                     if isInfixOf notInlinedStructFieldMarker msg then pure ([], []) else throw err
                                 _ => throw err)

||| One line per lifted definition, for the `dumplifts` directive.
export
dumpLifts : SortedMap Name LiftInfo -> String
dumpLifts m = fastConcat (map line (SortedMap.toList m))
  where
    originText : LiftOrigin -> String
    originText FromLambda = "lambda"
    originText (FromDelay lr) = "delay " ++ show lr

    line : (Name, LiftInfo) -> String
    line (n, i) = show n ++ "  from " ++ show (parent i) ++ "  " ++ originText (origin i)
                  ++ "  params " ++ show (params i) ++ "\n"

||| Phase 2 (`annotateDef`) only -- run once per definition, after
||| `Compiler.RC2.RC2`'s own `ConstFold` fixpoint loop has fully
||| converged (or hit its iteration cap) on that definition's final
||| folded body.
export
toRCDefPostFold : (typedCase : Bool) -> RCDef -> Core RCDef
toRCDefPostFold = annotateDef
