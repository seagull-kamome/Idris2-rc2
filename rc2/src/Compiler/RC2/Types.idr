||| Provides helpers for native type inference, deciding `Rep` for
||| intermediate let-bound locals during normalization.
||| Native unboxed representation is used for arithmetic chains, while
||| boxed representation remains for function boundaries.
||| Out of scope: a two-way match on Idris2's own Bool encoding, which
||| Compiler.RC2.RC's `normalize` fuses into a dedicated `RCmpCase` node
||| instead (see RCExp.idr's own `CmpOp` and doc comment on
||| RCmpCase) -- a distinct, narrower optimisation from the let-bound-
||| local Rep this module otherwise decides.
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Compiler.RC2.Types

import Compiler.RC2.RCExp
import Core.CompileExpr
import Core.TT

import Data.List1
import Data.List
import Data.SortedSet

%default total

export
nativeEligible : PrimType -> Bool
nativeEligible IntType = True
nativeEligible Int8Type = True
nativeEligible Int16Type = True
nativeEligible Int32Type = True
nativeEligible Int64Type = True
nativeEligible Bits8Type = True
nativeEligible Bits16Type = True
nativeEligible Bits32Type = True
nativeEligible Bits64Type = True
nativeEligible DoubleType = True
nativeEligible CharType = True
nativeEligible _ = False

||| Comparison operand types a fused `RCmpCase` may take as plain Boxed
||| values (never native): the comparison is a C `int` over the operands
||| themselves (`idris2rc2_<op>_<ty>_raw`), see doc/native-type-inference.md.
export
boxedCmpEligible : PrimType -> Bool
boxedCmpEligible IntegerType = True
boxedCmpEligible StringType = True
boxedCmpEligible _ = False

ifNative : PrimType -> Maybe PrimType
ifNative ty = if nativeEligible ty then Just ty else Nothing

||| PrimTypes whose rc2 runtime representation is *always* a tagged
||| pointer (payload packed into the pointer word itself, see
||| support/rc2/idris2rc2_datatypes.h's module note), never a real heap
||| allocation -- unlike IntType/Int64Type/Bits64Type (which allocate
||| for values outside the immediate range, doc/immediate-ints.md) or
||| DoubleType (which always allocates). idris2rc2_dup/idris2rc2_drop/idris2rc2_free on such a
||| value are unconditional runtime no-ops: the `idris2rc2_is_unboxed`
||| bit-check short-circuits before ever touching a refcount. Exported
||| so RC.idr's `alwaysUnboxedBoxedLocalsR` can identify *Boxed*
||| locals (typically function arguments -- the calling convention
||| itself is unchanged) that are nonetheless safe to exempt from
||| dup/drop entirely: not because they're natively-represented (they
||| still are `IDRIS2RC2_Value*` at the C level), but because those
||| calls on them were always going to be no-ops anyway, so generating
||| them at all is pure waste.
export
alwaysUnboxed : PrimType -> Bool
alwaysUnboxed Int8Type = True
alwaysUnboxed Int16Type = True
alwaysUnboxed Int32Type = True
alwaysUnboxed Bits8Type = True
alwaysUnboxed Bits16Type = True
alwaysUnboxed Bits32Type = True
alwaysUnboxed CharType = True
alwaysUnboxed _ = False

||| `alwaysUnboxed` over `NativeTy`. A pointer is not: one with its top bit
||| set is a heap box (`doc/native-pointer.md`).
export
tyAlwaysUnboxed : NativeTy -> Bool
tyAlwaysUnboxed (TPrim WorldType) = True
tyAlwaysUnboxed (TPrim ty) = alwaysUnboxed ty
tyAlwaysUnboxed TPtr = False
tyAlwaysUnboxed TErased = True

||| The world token's native type.
export
worldTy : NativeTy
worldTy = TPrim WorldType

||| The native types that carry no value: the world token and an erased value
||| are always `NULL`.
export
nullTy : NativeTy -> Bool
nullTy TErased = True
nullTy ty = ty == worldTy

||| The `PrimFn`s whose Boxed result is *always* `idris2rc2_mkBool(..)`,
||| a tagged `Int8` immediate, never a heap value: the five comparisons,
||| whatever their operand type. Every `idris2rc2_{lt,gt,eq,lte,gte}_<T>`
||| in `support/rc2/idris2rc2_numeric.h` (the `IDRIS2RC2_CMPOP` macro for
||| the fixed-width and `Double`/`Char` types, and the hand-written
||| `Integer`/`string` ones) ends in `return idris2rc2_mkBool(..)`, so
||| dup/drop/free on the result are unconditional runtime no-ops, the
||| same fact `alwaysUnboxed` records for operand positions. Evidence
||| for RC.idr's `alwaysUnboxedBoxedLocalsR` is the *producer* (a `let`
||| bound to one of these), never how a local is later consumed. See
||| `rc2/doc/native-type-inference.md`.
export
boolResultOp : PrimFn arity -> Bool
boolResultOp (LT _)  = True
boolResultOp (LTE _) = True
boolResultOp (EQ _)  = True
boolResultOp (GTE _) = True
boolResultOp (GT _)  = True
boolResultOp _       = False

||| A `%foreign` argument/return `CFType`'s own native-eligible
||| `PrimType`, if any -- the FFI-boundary counterpart to
||| `nativeEligible` above, used by `Compiler.RC2.DualABI`'s FFI worker
||| synthesis (no function body to analyse there, unlike
||| `paramEligibility`/`returnEligibility` -- the C ABI a `%foreign`
||| declaration commits to already decides eligibility by itself).
||| `CFChar` is included although `nativeCType CharType` is `uint32_t` (a
||| codepoint) and `cTypeOfCFType CFChar` is a 1-byte C `char`
||| (`Compiler.RC2.Emit.Util`): `emitFFIWorker` casts at that one call
||| boundary, the narrowing the Boxed wrapper path does with
||| `idris2rc2_to_char`/`idris2rc2_mkChar`, minus the box/unbox round trip.
||| Every other case here has the same C type on both sides.
export
cfTypeNative : CFType -> Maybe PrimType
cfTypeNative CFInt        = Just IntType
cfTypeNative CFInt8       = Just Int8Type
cfTypeNative CFInt16      = Just Int16Type
cfTypeNative CFInt32      = Just Int32Type
cfTypeNative CFInt64      = Just Int64Type
cfTypeNative CFUnsigned8  = Just Bits8Type
cfTypeNative CFUnsigned16 = Just Bits16Type
cfTypeNative CFUnsigned32 = Just Bits32Type
cfTypeNative CFUnsigned64 = Just Bits64Type
cfTypeNative CFDouble     = Just DoubleType
cfTypeNative CFChar       = Just CharType
cfTypeNative _            = Nothing

||| `cfTypeNative`, plus the pointer types: a `%foreign` argument or return
||| that is a raw C pointer (`Ptr`, `AnyPtr`, a struct pointer) is a native
||| `TPtr` (`doc/native-pointer.md`). `CFGCPtr` stays Boxed: its finalizer
||| depends on the refcount.
export
cfTypeNativeTy : CFType -> Maybe NativeTy
cfTypeNativeTy CFPtr = Just TPtr
cfTypeNativeTy (CFStruct _ _) = Just TPtr
cfTypeNativeTy ty = TPrim <$> cfTypeNative ty

||| The PrimType a specific operand of `op` needs, given the op's own
||| result type `ty`: every operand shares `ty` except Cast's single
||| argument, whose *source* type is the op's own `i`, and a comparison's,
||| whose type is the compared one (its result is a `Bits8`). Shared
||| by RC.idr (deciding which Boxed operands are alwaysUnboxed) and
||| Emit.idr (rendering/unboxing each operand) so there's one definition
||| of this correspondence, not two kept in sync by hand.
export
opArgTyFor : PrimType -> PrimFn arity -> PrimType
opArgTyFor _ (Cast i _) = i
opArgTyFor _ (LT i) = i
opArgTyFor _ (LTE i) = i
opArgTyFor _ (EQ i) = i
opArgTyFor _ (GTE i) = i
opArgTyFor _ (GT i) = i
opArgTyFor ty _         = ty

||| `opArgTyFor`, when the operand is read natively: an `Integer` or
||| `String` comparison reads its operands Boxed.
export
nativeOpArgTy : PrimType -> PrimFn arity -> Maybe PrimType
nativeOpArgTy ty op = ifNative (opArgTyFor ty op)

cmpResult : PrimType -> Maybe PrimType
cmpResult ty = if nativeEligible ty || boxedCmpEligible ty then Just Bits8Type else Nothing

||| The Rep a PrimFn's result would have, if native-eligible. A comparison
||| over a native-eligible type, `Integer` or `String` is a `Bits8` 0 or 1
||| (`doc/native-type-inference.md`).
export
opResultRep : PrimFn arity -> Maybe PrimType
opResultRep (LT ty) = cmpResult ty
opResultRep (LTE ty) = cmpResult ty
opResultRep (EQ ty) = cmpResult ty
opResultRep (GTE ty) = cmpResult ty
opResultRep (GT ty) = cmpResult ty
opResultRep (Add ty) = ifNative ty
opResultRep (Sub ty) = ifNative ty
opResultRep (Mul ty) = ifNative ty
opResultRep (Div ty) = ifNative ty
opResultRep (Mod ty) = ifNative ty
opResultRep (Neg ty) = ifNative ty
opResultRep (ShiftL ty) = ifNative ty
opResultRep (ShiftR ty) = ifNative ty
opResultRep (BAnd ty) = ifNative ty
opResultRep (BOr ty) = ifNative ty
opResultRep (BXOr ty) = ifNative ty
-- Both sides must be native-eligible: unlike the other numeric ops (which
-- use one `ty` for both operand and result), Cast's *source* type `i` can
-- be something with no native representation at all (Integer's arbitrary
-- precision, or String) -- reading such a value "natively" would just
-- reinterpret its boxed pointer as an integer. Casts from those stay on
-- the existing fully-boxed idris2rc2_cast_* path.
opResultRep (Cast i o) = if nativeEligible i then ifNative o else Nothing
opResultRep DoubleExp = Just DoubleType
opResultRep DoubleLog = Just DoubleType
opResultRep DoublePow = Just DoubleType
opResultRep DoubleSin = Just DoubleType
opResultRep DoubleCos = Just DoubleType
opResultRep DoubleTan = Just DoubleType
opResultRep DoubleASin = Just DoubleType
opResultRep DoubleACos = Just DoubleType
opResultRep DoubleATan = Just DoubleType
opResultRep DoubleSqrt = Just DoubleType
opResultRep DoubleFloor = Just DoubleType
opResultRep DoubleCeiling = Just DoubleType
opResultRep _ = Nothing

||| An op computed on the boxed path whose result is nonetheless always an immediate:
||| a `Char` out of a string, or a cast to an `alwaysUnboxed` type from a type that is not
||| native-eligible (`opResultRep` gives `Nothing` for these, since the computation is not
||| native; the *value* is a tagged pointer all the same). Arithmetic on such a type gets a
||| native let and needs no entry here.
export
immediateResultOp : PrimFn arity -> Bool
immediateResultOp StrHead = True
immediateResultOp StrIndex = True
immediateResultOp (Cast _ o) = alwaysUnboxed o
immediateResultOp _ = False

||| The range of an immediate Int/Int64 or Integer, [-2^62, 2^62)
||| (doc/immediate-ints.md). An `Integer` in it is always immediate, so
||| such a literal is a C constant like any fixed-width one.
export
immInt64 : Integer -> Bool
immInt64 v = v >= -4611686018427387904 && v < 4611686018427387904

||| Exported so both RC.idr's `bindOne` (deciding whether a literal
||| operand needs an RCConst at all, see RCExp.idr's module note) and
||| Emit.idr's `repOfLocal` (rendering one) can share this single
||| source of truth instead of re-deriving it.
export
litRep : Constant -> Maybe PrimType
litRep (I _) = Just IntType
litRep (I8 _) = Just Int8Type
litRep (I16 _) = Just Int16Type
litRep (I32 _) = Just Int32Type
litRep (I64 _) = Just Int64Type
litRep (B8 _) = Just Bits8Type
litRep (B16 _) = Just Bits16Type
litRep (B32 _) = Just Bits32Type
litRep (B64 _) = Just Bits64Type
litRep (Db _) = Just DoubleType
litRep (Ch _) = Just CharType
litRep _ = Nothing

||| What Rep `e` would produce if it were bound directly by a let (only
||| ROp/RPrimVal ever propose Native -- everything else, including a bare
||| variable passthrough, stays Boxed in this increment). Called by
||| Compiler.RC2.RC right when it builds each RLet, so the result can be
||| stored on the node immediately -- see RCExp.Rep.
|||
||| `e` may itself be a chain of synthetic RLets (Compiler.RC2.RC's own
||| ANF-normalisation introduces one whenever an operand isn't already a
||| plain variable, e.g. the literal `2` in `d * 2`) wrapping the actual
||| ROp/RPrimVal -- see through those to find it.
export
repOf : RCExp -> Maybe PrimType
repOf (RLet _ _ _ _ body) = repOf body
repOf (ROp _ _ op _ _) = opResultRep op
repOf (RPrimVal _ c) = litRep c
repOf _ = Nothing

||| The locals `here` reports ON EVERY PATH through their scope that returns, `here e'` being what the node
||| `e'` itself shows of its operands (not of its children). The scope of a `let`, a constructor
||| alternative's field or a loop slot is its body; a free local's (a parameter's) is `e`, which has to be the
||| whole definition.
||| This is the evidence a use gives of a local's representation. A use on one path only says what the local
||| is on that path: a local of type `Value t` is a `Bool` in the branch that knows `t = AFlag` and a `String`
||| in another, which may only pass it on. A use every path makes is made whatever the key
||| (rc2/doc/native-type-inference.md's "The default: a use on every path").
export covering
onEveryPath : (here : RCExp -> SortedSet RCLocal) -> RCExp -> SortedSet RCLocal
onEveryPath here e = let (must, found) = go e in maybe found (union found) must
  where
    -- the paths that return: a branch that never does constrains nothing
    meet : List (Maybe (SortedSet RCLocal)) -> Maybe (SortedSet RCLocal)
    meet ms = case catMaybes ms of
                   [] => Nothing
                   (m :: rest) => Just (foldl intersection m rest)

    -- `ids` go out of scope: those every path used are found, and none is reported further up
    close : List LocalId -> (Maybe (SortedSet RCLocal), SortedSet RCLocal) -> (Maybe (SortedSet RCLocal), SortedSet RCLocal)
    close ids (Nothing, found) = (Nothing, found)
    close ids (Just must, found) =
        (Just (foldl (\m, i => delete (RCLoc i) m) must ids),
         foldl (\f, i => if contains (RCLoc i) must then insert (RCLoc i) f else f) found ids)

    -- the locals used on every returning path of the expression (`Nothing`: no path returns), and
    -- the locals bound inside it that were found. The larger set, from below, is `union`'s first
    -- argument (code-style-Idris2.md, "集合を下から積み上げるときは`union`の引数順に注意")
    covering
    go : RCExp -> (Maybe (SortedSet RCLocal), SortedSet RCLocal)
    go (RCrash _ _) = (Nothing, empty)
    go x@(RLet _ var _ value body) =
        let (mv, fv) = go value
            (mb, fb) = close [var] (go body)
        in (map (`union` here x) [| union mb mv |], union fb fv)
    go x@(RLoop _ loopParams _ _ body) =
        let (m, f) = close (map fst loopParams) (go body) in (map (`union` here x) m, f)
    go x@(RConCase _ _ alts mDef) =
        let rs = map (\(MkRConAlt _ _ _ args body) => close args (go body)) alts ++ map go (toList mDef)
        in (map (`union` here x) (meet (map fst rs)), foldl union empty (map snd rs))
    go x@(RConstCase _ _ _ _) =
        let rs = map go (children x)
        in (map (`union` here x) (meet (map fst rs)), foldl union empty (map snd rs))
    go x@(RCmpCase _ _ _ _ _ _) =
        let rs = map go (children x)
        in (map (`union` here x) (meet (map fst rs)), foldl union empty (map snd rs))
    -- every node with more than one child (`RLet` and the cases) is above; one with one child runs it
    go x = case children x of
                [k] => let (m, f) = go k in (map (`union` here x) m, f)
                _ => (Just (here x), empty)

||| Every genuine `RCLoc` that an `RConstCase` whose alts are all constants of an `alwaysUnboxed` type (`B8`,
||| `Char`, `Int8`...) scrutinises on every path through the local's scope (`onEveryPath`): such a local
||| holds a tagged immediate (a `Bool`, an all-nullary enum or a `Bits8`) at every execution, whatever its
||| declared `Rep`, so dup/drop/free on it are no-ops, as for `alwaysUnboxedBoxedLocalsR`'s operands.
||| A case on one path only is not evidence: leaving the dup and drop out of the branch where the local is a
||| `String` frees it twice or never. `e` has to be the whole definition.
||| Evidence is the alts' own constant kind (`litRep`), never a bare `0`/`1`: an `Int` or `Nat` match has
||| `I`/`BI` alts and does not qualify. Only the unboxing decision uses this; the case itself, its default
||| branch included, is untouched. Switch: `--directive noboolcase`.
||| See `doc/native-type-inference.md`, "Typed-constant case scrutinees".
||| Shared by `RC.definitionNatives` and `DualABI`'s call-site rewrite, which
||| must not give such a local a `postDrop` `annotate` never paired with a dup.
export covering
typedConstScrutinees : RCExp -> SortedSet RCLocal
typedConstScrutinees = onEveryPath here
  where
    immediateAlts : List RConstAlt -> Bool
    immediateAlts [] = False
    immediateAlts alts = all (\(MkRConstAlt cs _) => all (\c => maybe False alwaysUnboxed (litRep c)) cs) alts

    here : RCExp -> SortedSet RCLocal
    here (RConstCase _ sc@(RCLoc _) alts _) = if immediateAlts alts then singleton sc else empty
    here _ = empty

||| Removes `imm`'s locals from every `RAppNameRep` `postDrop`. A local
||| `typedConstScrutinees` found is refcount-free for `annotate`, so no dup
||| pairs with the drop `DualABI`'s call-site rewrite adds for a Boxed
||| argument its worker reads natively. A no-op at run time (an immediate);
||| it keeps the IR consistent with `natives` for `rcexpr-lint`. Only
||| `postDrop`: the field `dup`/`drop`s that `ConAltNative` re-derives are
||| the follow-up in TODO.md.
export covering
stripImmediatePostDrop : SortedSet RCLocal -> RCExp -> RCExp
stripImmediatePostDrop imm e =
    if null (Prelude.toList imm) then e else go e
  where
    covering
    go : RCExp -> RCExp
    go (RAppNameRep {sameLen} fc n argReps retRep pd args) =
        RAppNameRep {sameLen} fc n argReps retRep (filter (\l => not (contains (RCLoc l) imm)) pd) args
    go x = mapChildren go x
