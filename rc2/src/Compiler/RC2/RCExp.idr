||| Explicit reference-counted IR for `rc2`.
||| Reference counting is handled via three explicit nodes:
|||   * `RDup`: Increment refcount.
|||   * `RDrop`: Decrement refcount, recursively free if zero.
|||   * `RFree`: Unconditionally free, used for provably unshared fresh values.
|||
||| Optimization note: Constructor reuse is decided by `Compiler.RC2.Reuse`
||| and encoded directly on this IR.
||| `Compiler.RC2.Emit` mechanically lowers this IR to C.
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Compiler.RC2.RCExp

import Core.CompileExpr
import Core.TT

import Data.DPair
import public Data.List.Elem
import Data.List
import Data.List.Quantifiers
import Data.List1
import Data.SortedSet
import Data.Vect
import Decidable.Equality

%default covering

||| The number of a variable that owns a reference count: what `RCLoc` holds.
||| `postDrop` and `prologueDrop` list these, never a constant. A newtype, so
||| the width of the number is one place to change.
public export
record LocalId where
  constructor MkLocalId
  num : Int

public export
Eq LocalId where
  a == b = a.num == b.num

public export
Ord LocalId where
  compare a b = compare a.num b.num

public export
Show LocalId where
  show a = "v" ++ show a.num

-- `RCLocal` and `IsAnyConstLocal` are mutually recursive (RCConstCon's
-- own `argsConst` field needs `IsAnyConstLocal`; `IsAnyConstLocal`'s own
-- constructors index into `RCLocal`'s) -- forward-declared here instead
-- of grouping everything below into one `mutual` block, since
-- `IsConstLocal`/`IsConstPartialLocal` only ever reference `RCLocal`,
-- never the reverse, and don't need forward declaring at all.
data RCLocal : Type
data IsAnyConstLocal : RCLocal -> Type

||| ANF-position value: a variable or a constant (see
||| `doc/reading-the-ir.md`'s "## 3. Values" for the full syntax
||| reference). `RCNull`/`RCEmptyCon` fold NIL/NOTHING/ZERO/UNIT and
||| other zero-arg constructors into C's NULL/a tagged integer, rather
||| than a genuine heap constructor. `RCConstCon` folds a constructor
||| application whose fields are themselves all constant (see
||| `Compiler.RC2.ConstFold`) into a single value staged once as a
||| file-scope static (`Compiler.RC2.Emit.Util`'s `ConstConDef`), immortal
||| the same way a small-int-cache/`ConstDef` value is -- never a
||| freshly-allocated heap constructor.
public export
data RCLocal : Type where
     RCLoc      : LocalId -> RCLocal
     RCNull     : RCLocal
     ||| A value the program never looks at: an erased argument or field. C `NULL`.
     RCErased   : RCLocal
     ||| The `%World` token the callee threads. C `NULL`.
     RCWorld    : RCLocal
     RCConst    : Constant -> RCLocal
     RCEmptyCon : Name -> ConInfo -> Int -> RCLocal
     ||| `argsConst` is the type-level enforcement of the old
     ||| comment-only invariant "every element of `args` is itself one
     ||| of `RCLocal`'s constant forms, never `RCLoc`" -- erased
     ||| (`0`), so it costs nothing at runtime, but makes constructing
     ||| an ill-formed `RCConstCon` (one holding a live variable
     ||| reference) a compile error rather than a `Compiler.RC2.Emit.Util`
     ||| `idris_crash`. Staying erased all the way through
     ||| (`Compiler.RC2.Emit.Util`'s own `boxedConstConExpr`/
     ||| `constConFieldExprsFor` thread it onward at `0` too, never
     ||| widening it to a kept value) is exactly what lets Idris2
     ||| still use it to rule out the `RCLoc` case in
     ||| `constConFieldExpr`'s coverage check, without this proof
     ||| existing at runtime at all. Only ever constructed by
     ||| `Compiler.RC2.ConstFold`.
     RCConstCon : Name -> ConInfo -> (tag : Maybe Int)
               -> (args : List RCLocal) -> {0 argsConst : All IsAnyConstLocal args}
               -> RCLocal
     ||| A closure over a named top-level function that has captured
     ||| constants only (`partial f missing caps`, every element of `caps`
     ||| one of `RCLocal`s constant forms, possibly none):
     ||| `Compiler.RC2.ConstFold` folds it to one immortal static
     ||| (`doc/const-closure-fold.md`).
     RCConstPartial : Name -> (missing : Nat) -> (caps : List RCLocal)
                   -> {0 capsConst : All IsAnyConstLocal caps}
                   -> RCLocal

||| The id `Compiler.RC2.DeadVars` leaves in a binder that nothing reads (a
||| constructor alt's field, say). `Compiler.RC2.Util`'s `VarId` counter
||| starts at 1, so no genuine variable has it, and no `RCLoc deadId` is ever
||| built for display: it sits in an `RConAlt`'s `args : List LocalId`, and
||| `Compiler.RC2.Pretty` prints it as `_` itself.
public export
deadId : LocalId
deadId = MkLocalId 0

public export
isDeadId : LocalId -> Bool
isDeadId i = i == deadId

||| The id of a variable, `Nothing` for a constant.
public export
idOf : RCLocal -> Maybe LocalId
idOf (RCLoc i) = Just i
idOf _ = Nothing

||| `i` after `f` renames its variable, or `Nothing` if `f` makes it a constant.
public export
mapId : (RCLocal -> RCLocal) -> LocalId -> Maybe LocalId
mapId f = idOf . f . RCLoc

||| `ids` after `f` renames its variables. One that `f` turns into a constant
||| owns no reference count any more, so it is dropped from the list.
public export
mapIds : (RCLocal -> RCLocal) -> List LocalId -> List LocalId
mapIds f = mapMaybe (mapId f)

||| Witness that `l` is `RCConstCon` -- kept as its own narrow proof
||| (rather than only the five-case `IsAnyConstLocal` below)
||| specifically so `Compiler.RC2.Emit.Util`'s `boxedConstConExpr`, which
||| only ever handles this one case, can require exactly it and let
||| Idris2's coverage checker rule out every other `RCLocal`
||| constructor (`RCLoc` included) as ill-typed, rather than needing a
||| runtime `idris_crash` fallback for the ones it can't otherwise
||| exclude.
public export
data IsConstLocal : RCLocal -> Type where
     ItIsConstCon : IsConstLocal (RCConstCon n ci t args)

||| Witness that `l` is `RCConstPartial`: the same role as
||| `IsConstLocal`, for `Compiler.RC2.Emit.Util`'s
||| `boxedConstPartialExpr`.
public export
data IsConstPartialLocal : RCLocal -> Type where
     ItIsConstPartial : IsConstPartialLocal (RCConstPartial n missing caps)

||| Witness that `l` is one of `RCLocal`'s constant forms, never
||| `RCLoc` -- no constructor targets an `RCLoc _` index, so nothing
||| can manufacture this proof for a variable reference. Used
||| wherever a value just needs to be "not a live variable" without
||| narrowing further (`RCConstCon`'s own `args`,
||| `Compiler.RC2.ConstFold`'s `Env`); `constConFieldExpr`
||| (`Compiler.RC2.Emit.Util`) rebuilds the narrower `IsConstLocal` it
||| needs for its own `RCConstCon` case directly, rather than
||| unwrapping one of these.
public export
data IsAnyConstLocal : RCLocal -> Type where
     ItIsNull2        : IsAnyConstLocal RCNull
     ItIsErased2      : IsAnyConstLocal RCErased
     ItIsWorld2       : IsAnyConstLocal RCWorld
     ItIsConst2       : IsAnyConstLocal (RCConst c)
     ItIsEmptyCon2    : IsAnyConstLocal (RCEmptyCon n ci i)
     ItIsConstCon2    : IsAnyConstLocal (RCConstCon n ci t args)
     ItIsConstPartial2 : IsAnyConstLocal (RCConstPartial n missing caps)

||| What `RFill` may take as the hole's index: an `Int` constant, or a local
||| (doc/trmc.md). That the local holds an `Int` is the `Rep`'s business, which
||| Emit reads it through.
public export
data IsFillIndex : RCLocal -> Type where
     FixedIdx : IsFillIndex (RCConst (I k))
     VarIdx   : IsFillIndex (RCLoc l)

||| For a pass that rewrites `RFill`'s index: the proof again, if it still holds.
export
isFillIndex : (l : RCLocal) -> Maybe (IsFillIndex l)
isFillIndex (RCConst (I _)) = Just FixedIdx
isFillIndex (RCLoc _) = Just VarIdx
isFillIndex _ = Nothing

||| `f field` with its proof, or `field` itself when `f` maps it to something
||| `RFill` cannot take.
export
mapFillIndex : (RCLocal -> RCLocal) -> (field : RCLocal) -> (0 _ : IsFillIndex field) -> Subset RCLocal IsFillIndex
mapFillIndex f field ok = case isFillIndex (f field) of
    Just ok' => Element (f field) ok'
    Nothing => Element field ok

export
covering
Eq RCLocal where
  (RCLoc i1) == (RCLoc i2) = i1 == i2
  RCNull == RCNull = True
  RCErased == RCErased = True
  RCWorld == RCWorld = True
  (RCConst c1) == (RCConst c2) = c1 == c2
  (RCEmptyCon n1 _ t1) == (RCEmptyCon n2 _ t2) = n1 == n2 && t1 == t2
  (RCConstCon n1 _ t1 a1) == (RCConstCon n2 _ t2 a2) = n1 == n2 && t1 == t2 && a1 == a2
  (RCConstPartial n1 m1 c1) == (RCConstPartial n2 m2 c2) = n1 == n2 && m1 == m2 && c1 == c2
  _ == _ = False

export
covering
Ord RCLocal where
  compare l1 l2 = compare (tagOf l1) (tagOf l2) <+> sameCtor l1 l2
    where
      tagOf : RCLocal -> Int
      tagOf (RCLoc _)          = 0
      tagOf RCNull             = 1
      tagOf (RCConst _)        = 2
      tagOf (RCEmptyCon {})    = 3
      tagOf (RCConstCon {})    = 4
      tagOf RCErased           = 6
      tagOf RCWorld            = 7
      tagOf (RCConstPartial {}) = 8

      -- `tagOf` above already orders any differing pair of
      -- constructors; every case reachable here has l1/l2 as the same
      -- constructor, so the catch-all is dead code, only there to
      -- satisfy coverage.
      sameCtor : RCLocal -> RCLocal -> Ordering
      sameCtor (RCLoc i1)   (RCLoc i2)   = compare i1 i2
      sameCtor RCNull       RCNull       = EQ
      sameCtor (RCConst c1) (RCConst c2) = compare c1 c2
      sameCtor (RCEmptyCon n1 _ t1) (RCEmptyCon n2 _ t2) =
        compare n1 n2 <+> compare t1 t2
      sameCtor (RCConstCon n1 _ t1 a1) (RCConstCon n2 _ t2 a2) =
        compare n1 n2 <+> compare t1 t2 <+> compare a1 a2
      sameCtor (RCConstPartial n1 m1 c1) (RCConstPartial n2 m2 c2) =
        compare n1 n2 <+> compare m1 m2 <+> compare c1 c2
      sameCtor _ _ = EQ

||| A name as the `.rcexpr` dump shows it: upstream's `Show Name`,
||| except that a `DN` shows the name it stands for (as `Emit.Util`'s
||| `cName` does) and a `CaseBlock`/`WithBlock` shows its index, so no
||| two distinct definitions read the same in a dump.
export
dumpName : Name -> String
dumpName = show . distinct
  where
    distinct : Name -> Name
    distinct (NS ns n) = NS ns (distinct n)
    distinct (DN _ n) = distinct n
    distinct (PV n d) = PV (distinct n) d
    distinct (Nested ij n) = Nested ij (distinct n)
    distinct (CaseBlock outer i) = CaseBlock (outer ++ ":" ++ show i) i
    distinct (WithBlock outer i) = WithBlock (outer ++ ":" ++ show i) i
    distinct n = n

export
covering
Show RCLocal where
  show (RCLoc i) = show i
  show RCNull = "[__]"
  show RCErased = "[erased]"
  show RCWorld = "[world]"
  show (RCConst c) = "#" ++ show c
  show (RCEmptyCon n _ t) = "#" ++ dumpName n ++ "@" ++ show t
  show (RCConstCon n _ t args) = "#" ++ dumpName n ++ "@" ++ show t ++ "(" ++ show args ++ ")"
  show (RCConstPartial n m caps) = "#" ++ dumpName n ++ "/" ++ show m ++ "~closure" ++ (if null caps then "" else "(" ++ show caps ++ ")")

||| The type of a native value: one of upstream's `PrimType`s, or a raw C
||| pointer (`Ptr`, `AnyPtr`, a struct pointer), held as an
||| `IDRIS2RC2_Raw *` -- an opaque struct pointer, so the C compiler tells it
||| apart from an `IDRIS2RC2_Value *`. See `doc/native-pointer.md`.
|||
||| `TPrim WorldType` and `TErased` carry no value: the world token and an
||| erased argument are always C `NULL` (`doc/null-params.md`), so they take no
||| refcount and unboxing one yields `NULL` whatever the Boxed side holds.
public export
data NativeTy : Type where
     TPrim : PrimType -> NativeTy
     TPtr : NativeTy
     TErased : NativeTy

public export
Eq NativeTy where
    TPrim a == TPrim b = a == b
    TPtr == TPtr = True
    TErased == TErased = True
    _ == _ = False

public export
Ord NativeTy where
    compare (TPrim a) (TPrim b) = compare a b
    compare TErased TErased = EQ
    compare a b = compare (rank a) (rank b)
      where
        rank : NativeTy -> Nat
        rank (TPrim _) = 0
        rank TPtr = 1
        rank TErased = 2

public export
Show NativeTy where
    show (TPrim t) = show t
    show TPtr = "Ptr"
    show TErased = "Erased"

||| The representation decided for an RLet-bound local, carried
||| directly on the RLet node (see `doc/reading-the-ir.md`'s
||| "## 4. Representation" and `doc/native-type-inference.md`).
||| `RInlineNative` is a Phase 2 (`annotate`) refinement of a plain
||| `RNative`: a native op used exactly once, safe to splice inline
||| instead of declaring a C variable -- Phase 1 never produces this
||| directly, only Phase 2 promotes into it. Any Boxed operand the op
||| itself still reads (`ROp.postDrop`, see its own doc comment) rides
||| along with the deferred splice -- `Compiler.RC2.RC`'s own
||| `inlineableRep` doc comment has the full reasoning for why that's
||| still safe.
||| `RRet n layout`: a small constructor held by value as an
||| `IDRIS2RC2_Ret<n>` struct of `n` fields (1-8) -- see
||| `doc/struct-return.md`. Its layout lists the tags with a field the
||| struct carries natively, each with one entry per field: `Just ty`
||| carries it as `ty`, `Nothing` as a Boxed pointer (or not at all, past
||| the tag's own arity). A tag not listed has every field Boxed.
||| `nz`/`lt` restrict `n` to the widths the runtime defines a struct for, so
||| `Compiler.RC2.Emit.Util`'s `retCType` never names a missing one.
public export
data Rep : Type where
     RBoxed : Rep
     RNative : NativeTy -> Rep
     RInlineNative : NativeTy -> Rep
     RRet : (n : Nat) -> {auto 0 nz : IsSucc n} -> {auto 0 lt : LT n 9} -> List (Int, Vect n (Maybe PrimType)) -> Rep

||| The native type `RRet`'s layout carries field `k` of `tag` as, if any.
export
retFieldType : {n : Nat} -> List (Int, Vect n (Maybe PrimType)) -> Int -> Nat -> Maybe PrimType
retFieldType [] _ _ = Nothing
retFieldType ((t, fs) :: rest) tag k =
    if t == tag then natToFin k n >>= \i => index i fs else retFieldType rest tag k

||| Witness that a binary primitive is one of the five comparisons
||| `RCmpCase` can branch on.
public export
data IsCmp : PrimFn 2 -> Type where
     IsLT  : IsCmp (LT ty)
     IsGT  : IsCmp (GT ty)
     IsEQ  : IsCmp (EQ ty)
     IsLTE : IsCmp (LTE ty)
     IsGTE : IsCmp (GTE ty)

public export
0 CmpOp : Type
CmpOp = Subset (PrimFn 2) IsCmp

||| The operand type of a comparison.
export
total
cmpOpTy : CmpOp -> PrimType
cmpOpTy (Element (LT ty) _) = ty
cmpOpTy (Element (GT ty) _) = ty
cmpOpTy (Element (EQ ty) _) = ty
cmpOpTy (Element (LTE ty) _) = ty
cmpOpTy (Element (GTE ty) _) = ty

||| One field of a C struct, as read or written by `RStructGet`/`RStructSet`:
||| the struct's declared field list (from a `%foreign` signature, see
||| `doc/c-struct-support.md`) and the proof that the field is in it, so
||| Emit renders it without looking the struct up again.
public export
record StructField where
  constructor MkStructField
  structName : String
  fields : List (String, CFType)
  fieldName : String
  fieldType : CFType
  0 isField : Elem (fieldName, fieldType) fields

||| `name`'s type in `fields`, with the proof that it is there.
export
total
lookupField : (name : String) -> (fields : List (String, CFType)) -> Maybe (Subset CFType (\ty => Elem (name, ty) fields))
lookupField _ [] = Nothing
lookupField name ((n, ty) :: rest) = case decEq name n of
    Yes Refl => Just (Element ty Here)
    No _ => (\(Element t p) => Element t (There p)) <$> lookupField name rest

-- A case has an alternative. `RConCase`/`RConstCase` carry an erased proof of it (`NonEmpty`), so a case with
-- no alternative cannot be built: with no default it has no value to give (a crash), and with only a
-- default it is that default (the scrutinee is a local, read and not consumed). `rcexpr-lint`'s
-- `empty-case` reads a dump for the same thing. The helpers below keep the proof: `nonEmptyMap` and
-- `traverseCase` for a rewrite that keeps the alternatives, `mkConCase`/`mkConstCase` where the new list
-- is not known to be as long (a filter, a `zipWith`).

||| Rewriting every alternative one for one leaves a case with an alternative.
public export
nonEmptyMap : NonEmpty xs -> NonEmpty (map f xs)
nonEmptyMap IsNonEmpty = IsNonEmpty

||| There is no proof that `[]` has an element.
public export
noEmptyCase : (0 _ : NonEmpty (the (List a) [])) -> Void
noEmptyCase IsNonEmpty impossible

||| `traverse` over the alternatives and the default of a case, in that order, with the proof
||| that the alternatives are still there (`traverse` alone says nothing about the length). The proof
||| given is erased: the shape of the list decides, and the empty one cannot occur.
public export
traverseCase : Applicative f => (a -> f b) -> (c -> f d) -> (xs : List a) -> (m : Maybe c) ->
               (0 _ : NonEmpty xs) -> f (ys : List b ** m' : Maybe d ** NonEmpty ys)
traverseCase g h (x :: xs) m _ =
    (\y, ys, m' => (y :: ys ** m' ** IsNonEmpty)) <$> g x <*> traverse g xs <*> traverse h m
traverseCase g h [] m ne = void (noEmptyCase ne)

-- `RCExp`/`RConAlt`/`RConstAlt` are mutually recursive (`RConCase`/
-- `RConstCase` hold `List RConAlt`/`RConstAlt`; both alt types hold a
-- nested `RCExp` in turn) -- forward-declared for the same reason as
-- `RCLocal`/`IsAnyConstLocal` above, rather than one `mutual` block.
data RCExp : Type
data RConAlt : Type
data RConstAlt : Type

public export
data RCExp : Type where
     RV         : FC -> RCLocal -> RCExp
     RAppName   : FC -> (lazy : Maybe LazyReason) -> Name -> List RCLocal -> RCExp
     ||| Direct call to `name`'s dual-ABI worker variant, or, with every
     ||| `argReps` entry `RBoxed`, to a boxed entry that
     ||| `Compiler.RC2.LeafTail` calls directly from a tail position.
     ||| Never valid in a closure-building position. Produced by
     ||| `Compiler.RC2.DualABI` and `Compiler.RC2.LeafTail`.
     ||| `postDrop`: see `ROp`'s own doc below.
     ||| See `doc/dual-abi.md`'s Bugs found #3.
     |||
     ||| `sameLen`: one `argReps` entry per argument. It is erased (no run-time
     ||| cost); a pass that rebuilds the call must keep the lists in step
     ||| (`mapRepCallArgs`, or `repCall` for argReps from a table).
     RAppNameRep : FC -> Name -> (argReps : List Rep) -> (retRep : Rep) -> (postDrop : List LocalId)
                -> (args : List RCLocal) -> {auto 0 sameLen : length argReps = length args} -> RCExp
     ||| Inlined `%foreign` call, splicing `Emit.emitFFIWorker`'s own
     ||| marshalling logic directly at the call site instead of a
     ||| standalone C function. `ccs`/`fargs`/`ret`/`postDrop`/args are
     ||| all inherited verbatim from the `RAppNameRep` this replaces.
     ||| Never valid in a closure-building position. Only produced by
     ||| `Compiler.RC2.DualABI`'s FFI-inline pass.
     RAppFFIInline : FC -> (ccs : List String) -> (fargs : List CFType) -> (ret : CFType)
                  -> (postDrop : List LocalId) -> List RCLocal -> RCExp
     RUnderApp  : FC -> Name -> (missing : Nat) -> List RCLocal -> RCExp
     ||| Apply a boxed closure value to one or more arguments in one
     ||| step (built from `Compiler.LambdaLift`'s own nested-`LApp` spine
     ||| by `Compiler.RC2.RC`'s `collectAppChain`, see
     ||| `doc/rapp-nary-closure-apply.md`). Unlike `RAppName`, the
     ||| closure's own remaining arity is never statically known here --
     ||| `Compiler.RC2.Emit`'s `idris2rc2_applyClosureN` (or plain
     ||| `idris2rc2_applyClosure` for the `args = [_]` case) handles
     ||| under-/over-/exactly-saturating `args` against it uniformly at
     ||| runtime.
     RApp       : FC -> (lazy : Maybe LazyReason) -> RCLocal -> List1 RCLocal -> RCExp
     ||| `rep`: this local's representation. See `doc/native-type-inference.md`.
     RLet       : FC -> (var : LocalId) -> Rep -> RCExp -> RCExp -> RCExp
     ||| `reuseFrom`: if `Just loc`, may reuse `loc`'s storage (an offer
     ||| from an enclosing `RReuseOffer`). Decided by
     ||| `Compiler.RC2.Reuse`, always `Nothing` before it runs. See
     ||| `doc/reuse-analysis.md`.
     RCon       : FC -> Name -> ConInfo -> (tag : Maybe Int) -> List RCLocal -> (reuseFrom : Maybe RCLocal) -> RCExp
     ||| A constructor of at most four fields returned by value as an
     ||| `IDRIS2RC2_Ret<n>` (`doc/struct-return.md`): only ever a tail of
     ||| a function whose `retRep` is `RRet`, and only produced by
     ||| `Compiler.RC2.DualABI`. The fields are consumed like `RCon`
     ||| arguments; `[]` is a nullary constructor.
     RRetPack   : FC -> Name -> (tag : Int) -> List RCLocal -> RCExp
     ||| A tagged constructor of at most twenty fields built in the stack frame,
     ||| not on the heap, with an immortal header. Only produced by
     ||| `Compiler.RC2.StackCon`, last before `Emit`: its value is read by a
     ||| `case` and by callees that do not let it escape (`doc/stack-con.md`).
     RStackCon  : FC -> Name -> ConInfo -> (tag : Int) -> List RCLocal -> RCExp
     ||| `postDrop`: Boxed operands to drop once read, one entry per
     ||| *occurrence* in `args`. Decided by Phase 2 (`annotate`), always
     ||| `[]` after Phase 1. Canonical explanation every other
     ||| `postDrop` field in this file points back to:
     ||| `doc/native-type-inference.md`'s "What's stored on the IR vs.
     ||| re-derived".
     ROp        : {0 arity : Nat} -> FC -> (lazy : Maybe LazyReason) -> PrimFn arity -> Vect arity RCLocal -> (postDrop : List LocalId) -> RCExp
     ||| `postDrop` mirrors `ROp`'s own field, primitive-agnostic -- the
     ||| callee's own C implementation is responsible for `dup`-ing
     ||| anything it wants to keep past the call (`support/rc2/ioprims.c`).
     RExtPrim   : FC -> (lazy : Maybe LazyReason) -> Name -> List RCLocal -> (postDrop : List LocalId) -> RCExp
     ||| Read of one C struct field (`doc/c-struct-support.md`).
     ||| `postDrop` only ever means "drop `structVar`" -- a struct read
     ||| is never `dup`'d.
     RStructGet : FC -> (structVar : RCLocal) -> StructField -> (postDrop : List LocalId) -> RCExp
     ||| Write of one C struct field, evaluating to Unit. Same
     ||| reasoning as `RStructGet`.
     RStructSet : FC -> (structVar : RCLocal) -> StructField -> (value : RCLocal) -> (postDrop : List LocalId) -> RCExp
     ||| Store `value` into field `field` of the constructor cell `cell`,
     ||| evaluating to Unit: the hole a TRMC-built cell left open
     ||| (`doc/trmc.md`). The old content is a hole and is not dropped;
     ||| `value` is consumed; `cell` is only borrowed, so `postDrop` only
     ||| ever means "drop `cell`", as for `RStructSet`. Only produced by
     ||| `Compiler.RC2.Trmc`.
     ||| `field` is the hole's index: a constant, or a local holding it when
     ||| one TRMC twin fills holes at several (doc/trmc.md); `fieldOk` says
     ||| which.
     RFill : FC -> (cell : RCLocal) -> (field : RCLocal) -> {auto 0 fieldOk : IsFillIndex field}
           -> (value : RCLocal) -> (postDrop : List LocalId) -> RCExp
     ||| A comparison fused into a two-way branch with no Bool ever
     ||| materialised. Only produced by Phase 1's `tryFuseCompare` --
     ||| see `doc/native-type-inference.md`'s "Comparisons are a
     ||| separate, narrower mechanism". `postDrop` mirrors `ROp`'s own field.
     ||| The operands are native, except for an `Integer`/`String` comparison
     ||| (`Types.boxedCmpEligible`), where they are Boxed and `postDrop` drops them.
     RCmpCase   : FC -> CmpOp -> Vect 2 RCLocal -> (postDrop : List LocalId) -> (whenTrue : RCExp) -> (whenFalse : RCExp) -> RCExp
     ||| A case on constructors. `ne`: it has an alternative (`NonEmpty`), erased; the default is optional.
     ||| Rebuilding one from lists of unknown length goes through `mkConCase`.
     RConCase   : FC -> RCLocal -> (alts : List RConAlt) -> (def : Maybe RCExp) -> {auto 0 ne : NonEmpty alts} -> RCExp
     ||| A case on constants; as `RConCase`.
     RConstCase : FC -> RCLocal -> (alts : List RConstAlt) -> (def : Maybe RCExp) -> {auto 0 ne : NonEmpty alts} -> RCExp
     RPrimVal   : FC -> Constant -> RCExp
     RErased    : FC -> RCExp
     ||| Prints its message and exits (`idris2rc2_crashC`).
     RCrash     : FC -> String -> RCExp
     ||| Increment `loc`'s refcount by `S extra` (`extra=0`: one
     ||| increment), then continue -- what a borrowed use lowers to.
     ||| `S extra`, not a plain `Nat`, makes a no-op `RDup`
     ||| unrepresentable at the type level. `RC` and the passes after it
     ||| make single increments (`extra = 0`); `Compiler.RC2.DupMerge`
     ||| batches several into one `extra > 0` call (`idris2rc2_dup_n`).
     RDup       : FC -> LocalId -> (extra : Nat) -> RCExp -> RCExp
     ||| Cleanup of owned variables dead at this point. Lowers to
     ||| `idris2rc2_drop` calls, except any folded into a reuse slot instead.
     RDrop      : FC -> List LocalId -> RCExp -> RCExp
     ||| Unconditional, unchecked deallocation of `loc` -- only where
     ||| RC.idr can prove it's a brand-new, never-shared allocation.
     RFree      : FC -> LocalId -> RCExp -> RCExp
     ||| Releases an `RReuseOffer` not consumed by any `RCon` on this
     ||| path. Lowers to `idris2rc2_releaseReuse`. See `doc/reuse-analysis.md`.
     RReleaseReuse : FC -> LocalId -> RCExp -> RCExp
     ||| Explicit tail-recursive loop. `loopParams`: this loop's carried
     ||| locals; `initial`: their starting values; `body` runs
     ||| repeatedly until an `RLoopContinue` starts the next iteration
     ||| or anything else exits. `prologueDrop`: top-level args dead in
     ||| Boxed form once their native shadow is declared. Only produced
     ||| by `Compiler.RC2.Loop`'s `applyLoop` -- see `doc/loop-conversion.md`.
     |||
     ||| `sameLen`: one starting value per carried local. Erased, so every
     ||| pass that rebuilds an `RLoop` must keep the two lists in step,
     ||| and `Compiler.RC2.Emit`'s `zip` of them drops nothing.
     RLoop : FC -> (loopParams : List (LocalId, Rep)) -> (initial : List RCLocal)
          -> {auto 0 sameLen : length loopParams = length initial}
          -> (prologueDrop : List LocalId) -> RCExp -> RCExp
     ||| Continue the nearest enclosing `RLoop` with `args` as each loop
     ||| param's new value (ownership already decided by Phase 2,
     ||| unchanged here). `postDrop` decided separately by `applyLoop`
     ||| once each param's final `Rep` is known -- see
     ||| `doc/loop-conversion.md`'s "Bugs found and fixed" #5.
     RLoopContinue : FC -> List RCLocal -> (postDrop : List LocalId) -> RCExp
     ||| Runtime uniqueness check for whether `sc`'s storage can be
     ||| reused by a later same-shape `RCon`: if unique, its storage is
     ||| reserved; otherwise every `dupOnShared` entry is `dup`'d before
     ||| `sc` drops normally. `dropOnUnique`: fields needing an explicit
     ||| drop only on the unique path, where `sc` itself isn't dropped.
     ||| Only inserted by `Compiler.RC2.Reuse`'s `resolveAlt` -- see
     ||| `doc/reuse-analysis.md`.
     RReuseOffer : FC -> (sc : LocalId) -> (dupOnShared : List LocalId) -> (dropOnUnique : List LocalId) -> RCExp -> RCExp
     ||| Wraps a top-level 0-argument definition's *entire* body,
     ||| guaranteeing it's evaluated at most once, shared across every
     ||| reference to `name` -- see `doc/caf-memoization.md`. `name` is
     ||| the CAF's own defining name (not a fresh counter -- already
     ||| globally unique, already consistently mangled by `cName`
     ||| everywhere else, and doubles as the generated static variable's
     ||| own identity). `rep`: copied verbatim from the enclosing
     ||| `MkRCFun`'s own `retRep`. Only ever produced by
     ||| `Compiler.RC2.RC2`'s `insertMemoize`, right after `ConstFold`;
     ||| never nested inside a larger expression, never produced for any
     ||| definition with a nonempty argument list.
     RMemoize : FC -> Name -> Rep -> RCExp -> RCExp
     ||| A lazy cell holding an unevaluated `thunk` over `captures`
     ||| (`thunk` takes exactly the captures, so its closure is
     ||| saturated). Consumes `captures`, like `RUnderApp`.
     ||| `doc/lazy-memoization.md`.
     RDelay : FC -> LazyReason -> (thunk : Name) -> (captures : List RCLocal) -> RCExp
     ||| The value of a lazy value: evaluates and stores it on first use
     ||| (`idris2rc2_force`). Borrows `v`; `postDrop` as on `ROp`.
     RForce : FC -> LazyReason -> (v : RCLocal) -> (postDrop : List LocalId) -> RCExp
     ||| A join point: `scope`, whose tail positions may jump to `body` under
     ||| `label`, binding `params`. Only produced by `Compiler.RC2.JoinPoints`,
     ||| the last pass (`doc/join-points.md`). The walks written on `nodeRefs` and `childScopes` (`freeLocalsR`,
     ||| `mentionsLocal`, `countUsesR`, `mentionedLocals`) look inside one: `params` bind in `body`, `scope` binds nothing.
     RJoin : FC -> (label : Nat) -> (params : List (LocalId, Rep)) -> (scope : RCExp) -> (body : RCExp) -> RCExp
     ||| Jump to the enclosing `RJoin` named `label`, its params taking `args`.
     RJump : FC -> (label : Nat) -> (args : List RCLocal) -> RCExp

public export
data RConAlt : Type where
     MkRConAlt : Name -> ConInfo -> (tag : Maybe Int) -> (args : List LocalId) -> RCExp -> RConAlt

public export
data RConstAlt : Type where
     ||| The constants the alternative is for, at least one: `1 | 2 -> body` is made by `Compiler.RC2.CmpMerge` from alternatives
     ||| with equal bodies (`doc/native-type-inference.md`, "Merging the alternatives of a case").
     |||
     ||| The constants of all the alternatives of one case are pairwise different (by `==`, so a `Double` `0.0` and `-0.0` are one):
     ||| the order of the alternatives then means nothing, and `CmpMerge` may bring the constants of two alternatives together. Idris
     ||| makes no case with a constant twice; `RC.normalize`, where a case enters the IR, checks it (`duplicateConst`) and no pass adds a
     ||| constant. It is not a proof in the type: `Constant` has no decidable equality (a `Double` is compared as in C), so every
     ||| rebuild of the alternatives would have to be given one.
     MkRConstAlt : (consts : List1 Constant) -> RCExp -> RConstAlt

||| What a case with no alternative and no default is: it has no value to give.
export
noAlternativesMsg : String
noAlternativesMsg = "[rc2] a case with no alternatives"

||| `RConCase` from lists of unknown length. With no alternative a case is not one: with a default
||| it is the default, and with none it has no value to give, so it is a crash (as `RC.normalize` makes it).
||| A case that has an alternative is built as it is (the proof is found here).
export
mkConCase : FC -> RCLocal -> List RConAlt -> Maybe RCExp -> RCExp
mkConCase fc sc (a :: as) d = RConCase fc sc (a :: as) d
mkConCase _ _ [] (Just d) = d
mkConCase fc _ [] Nothing = RCrash fc noAlternativesMsg

||| `RConstCase`, as `mkConCase`.
export
mkConstCase : FC -> RCLocal -> List RConstAlt -> Maybe RCExp -> RCExp
mkConstCase fc sc (a :: as) d = RConstCase fc sc (a :: as) d
mkConstCase _ _ [] (Just d) = d
mkConstCase fc _ [] Nothing = RCrash fc noAlternativesMsg

||| `MkRCFun`'s own top-level parameters/`retRep`: the dual (Boxed/
||| native) calling convention foundation (`doc/dual-abi.md`).
||| `isWorker` marks a `Compiler.RC2.DualABI`-synthesized worker,
||| reachable only through a direct `RAppNameRep` call, never stored in
||| a `Closure`/dispatched via `idris2rc2_dispatchClosure` -- decides
||| `Compiler.RC2.Emit`'s `createCFunctions`'s own C declaration shape.
||| `False` for every ordinary function and dual-ABI wrapper.
public export
data RCDef : Type where
     MkRCFun : (args : List (LocalId, Rep)) -> (retRep : Rep) -> (isWorker : Bool) -> RCExp -> RCDef
     MkRCCon : (tag : Maybe Int) -> (arity : Nat) -> (nt : Maybe Nat) -> RCDef
     MkRCForeign : (ccs : List String) -> (fargs : List CFType) -> CFType -> RCDef
     MkRCError : RCExp -> RCDef

||| An `RAppNameRep` when `argReps` has one entry per argument, else `Nothing`:
||| for the passes whose `argReps` come from a table, not from the call.
export
repCall : FC -> Name -> (argReps : List Rep) -> (retRep : Rep) -> (postDrop : List LocalId)
       -> (args : List RCLocal) -> Maybe RCExp
repCall fc n argReps retRep postDrop args = case decEq (length argReps) (length args) of
    Yes sameLen => Just (RAppNameRep fc n argReps retRep postDrop args)
    No _ => Nothing

||| An `RAppNameRep` with `f` applied to every argument; the `argReps` still
||| match them.
export
mapRepCallArgs : FC -> Name -> (argReps : List Rep) -> (retRep : Rep) -> (postDrop : List LocalId)
              -> (args : List RCLocal) -> {auto 0 sameLen : length argReps = length args}
              -> (f : RCLocal -> RCLocal) -> RCExp
mapRepCallArgs fc n argReps retRep postDrop args f =
    RAppNameRep fc n argReps retRep postDrop (map f args) {sameLen = trans sameLen (sym (lengthMap args))}

||| An `RLoop` like the given one with `pf` applied to each carried local and
||| `inf` to each starting value: both lists keep their length, which is what
||| `RLoop`'s erased `sameLen` asks for.
export
mapLoop : FC -> (loopParams : List (LocalId, Rep)) -> (initial : List RCLocal)
       -> {auto 0 sameLen : length loopParams = length initial}
       -> (pf : (LocalId, Rep) -> (LocalId, Rep)) -> (inf : RCLocal -> RCLocal)
       -> (prologueDrop : List LocalId) -> RCExp -> RCExp
mapLoop fc loopParams initial pf inf prologueDrop body =
    RLoop fc (map pf loopParams) (map inf initial)
          {sameLen = trans (lengthMap loopParams) (trans sameLen (sym (lengthMap initial)))}
          prologueDrop body

||| An `RFill` or an `RStructSet`, after any leading dups and drops: a
||| store, whose result is unit (C `NULL`). `Compiler.RC2.DeadVars` binds
||| one nothing reads to `deadId`, and `Emit` writes only its statement.
export
isStore : RCExp -> Bool
isStore (RDup _ _ _ e) = isStore e
isStore (RDrop _ _ e) = isStore e
isStore (RFill {}) = True
isStore (RStructSet {}) = True
isStore _ = False

------------------------------------------------------------------------
export
children : RCExp -> List RCExp
children (RLet _ _ _ value body) = [value, body]
children (RCmpCase _ _ _ _ t f) = [t, f]
children (RConCase _ _ alts mDef) = map (\(MkRConAlt _ _ _ _ b) => b) alts ++ maybe [] pure mDef
children (RConstCase _ _ alts mDef) = map (\(MkRConstAlt _ b) => b) alts ++ maybe [] pure mDef
children (RDup _ _ _ k) = [k]
children (RDrop _ _ k) = [k]
children (RFree _ _ k) = [k]
children (RReleaseReuse _ _ k) = [k]
children (RReuseOffer _ _ _ _ k) = [k]
children (RLoop _ _ _ _ k) = [k]
children (RMemoize _ _ _ k) = [k]
children (RJoin _ _ _ scope body) = [scope, body]
children _ = []

||| Total `RCExp` nodes in `e`, the root counted once: the callee-size measure
||| for `Compiler.RC2.SpecClosure`'s `multiApplyMaxSize`, for `Compiler.RC2.RC2`'s
||| `defSize` (the `--directive timing` change report), and its per-round size
||| line. Defined on the canonical `children` walk above, so a node kind added
||| to `RCExp` is counted here as soon as the documented convention makes it
||| say what is below it in `children`. `Compiler.RC2.SpecClosure` and
||| `Compiler.RC2.RC2` used to keep separate copies, the former counting every
||| node kind but the four let/case forms as a leaf (its private `foldSubExprs`
||| ends in a catch-all) -- the two agreed only because of when each runs in
||| the pipeline, not by definition.
export
nodeCount : RCExp -> Nat
nodeCount e = S (sum (map nodeCount (children e)))


||| Why a node names a local. The walks that ask "is this local mentioned?" differ in which of these they
||| count, and the difference is mostly the phase they run in: before RC annotation (`ConstFold`,
||| `SpecClosure`, `LazyFold`, ...) a node has only `Operand`s, while after it the ownership kinds exist
||| too. Saying which kinds a walk counts, in one place (`nodeRefs`), keeps a new node kind from being missed
||| by some of them, and a walk that counts the wrong kinds for its phase from being written by accident.
public export
data RefKind
  = ||| a value the node reads: an argument, a field, a scrutinee, the callee of an `apply`, a capture, a
    ||| loop or jump argument
    Operand
  | ||| an entry of a `postDrop` or `prologueDrop`: read, then released by the node itself
    PostDrop
  | ||| the local of an `RDup`
    DupOf
  | ||| the locals of an `RDrop`
    DropOf
  | ||| the local of an `RFree`
    FreeOf
  | ||| the local of an `RReleaseReuse`
    ReleaseOf
  | ||| the scrutinee of an `RReuseOffer`
    OfferScrutinee
  | ||| an `RReuseOffer`'s `dupOnShared`
    OfferDup
  | ||| an `RReuseOffer`'s `dropOnUnique`
    OfferDrop
  | ||| the cell an `RCon` reuses (`reuse=`)
    ReuseFrom

||| The locals `e` itself names (not its children's), each with why. The list the walks of locals are written on:
||| no clause is a catch-all, so a node kind added to `RCExp` is a compile error here until it says where its
||| locals are. The order within a node is the order `directReads` has always returned them in. A few walks
||| are still written by hand and have to be told about a new node separately: `ownedUsedGo` (it does not look
||| inside `RJoin`/`RJump`, which only exist after the pass that uses it), `foldRCNamesR`, `Sink.genuinelyUsedR`,
||| `Loop.dupInvariantBoxed`/`markInvariantNative`, `ConAltNative.reannotateFieldOwnership`.
|||
||| Adding a kind of node to `RCExp`: say where its locals are here, whether it carries a `postDrop` in
||| `mapPostDrops`, and what it has below it in `children`, `childScopes`, `withChildren`, `mapChildren` and
||| `traverseChildren`. Every walk of locals (`freeLocalsR`, `mentionsLocal`, `countUsesR`, `mentionedLocals`,
||| `directReads`, `stripOwnershipWith`) is written on these, so nothing else needs to learn the node. The
||| unit test `rc2/tests/unit` (`Refs.idr`) takes one node of each kind: add the new one to its `corpus`.
export
nodeRefs : RCExp -> List (RefKind, RCLocal)
nodeRefs (RV _ l) = [(Operand, l)]
nodeRefs (RAppName _ _ _ args) = map (Operand,) args
nodeRefs (RAppNameRep _ _ _ _ pd args) = map ((PostDrop,) . RCLoc) pd ++ map (Operand,) args
nodeRefs (RAppFFIInline _ _ _ _ pd args) = map ((PostDrop,) . RCLoc) pd ++ map (Operand,) args
nodeRefs (RUnderApp _ _ _ args) = map (Operand,) args
nodeRefs (RApp _ _ c args) = (Operand, c) :: map (Operand,) (forget args)
nodeRefs (RLet {}) = []
nodeRefs (RCon _ _ _ _ args reuseFrom) = map (Operand,) args ++ maybe [] (\r => [(ReuseFrom, r)]) reuseFrom
nodeRefs (RRetPack _ _ _ fields) = map (Operand,) fields
nodeRefs (RStackCon _ _ _ _ args) = map (Operand,) args
nodeRefs (ROp _ _ _ args pd) = map (Operand,) (toList args) ++ map ((PostDrop,) . RCLoc) pd
nodeRefs (RExtPrim _ _ _ args pd) = map (Operand,) args ++ map ((PostDrop,) . RCLoc) pd
nodeRefs (RStructGet _ sv _ pd) = (Operand, sv) :: map ((PostDrop,) . RCLoc) pd
nodeRefs (RStructSet _ sv _ val pd) = (Operand, sv) :: (Operand, val) :: map ((PostDrop,) . RCLoc) pd
nodeRefs (RFill _ cell field val pd) = (Operand, cell) :: (Operand, field) :: (Operand, val) :: map ((PostDrop,) . RCLoc) pd
nodeRefs (RCmpCase _ _ args pd _ _) = map (Operand,) (toList args) ++ map ((PostDrop,) . RCLoc) pd
nodeRefs (RConCase _ sc _ _) = [(Operand, sc)]
nodeRefs (RConstCase _ sc _ _) = [(Operand, sc)]
nodeRefs (RPrimVal {}) = []
nodeRefs (RErased _) = []
nodeRefs (RCrash {}) = []
nodeRefs (RDup _ x _ _) = [(DupOf, RCLoc x)]
nodeRefs (RDrop _ vs _) = map ((DropOf,) . RCLoc) vs
nodeRefs (RFree _ x _) = [(FreeOf, RCLoc x)]
nodeRefs (RReleaseReuse _ x _) = [(ReleaseOf, RCLoc x)]
nodeRefs (RLoop _ _ initial pd _) = map (Operand,) initial ++ map ((PostDrop,) . RCLoc) pd
nodeRefs (RLoopContinue _ args pd) = map (Operand,) args ++ map ((PostDrop,) . RCLoc) pd
nodeRefs (RReuseOffer _ sc ds us _) =
    (OfferScrutinee, RCLoc sc) :: map ((OfferDup,) . RCLoc) ds ++ map ((OfferDrop,) . RCLoc) us
nodeRefs (RMemoize {}) = []
nodeRefs (RDelay _ _ _ caps) = map (Operand,) caps
nodeRefs (RForce _ _ v pd) = (Operand, v) :: map ((PostDrop,) . RCLoc) pd
nodeRefs (RJoin {}) = []
nodeRefs (RJump _ _ args) = map (Operand,) args

||| `e` with `f` applied to the `postDrop` (or `prologueDrop`) list of the node itself, not of its children: the
||| twin of `nodeRefs`' `PostDrop` entries (the unit test checks that the two agree, node by node). A node
||| without such a list is returned as it is, each kind named so that a new one has to say which it is.
export
mapPostDrops : (List LocalId -> List LocalId) -> RCExp -> RCExp
mapPostDrops f (RAppNameRep {sameLen} fc n argReps retRep pd args) = RAppNameRep fc n argReps retRep (f pd) args
mapPostDrops f (RAppFFIInline fc ccs fargs ret pd args) = RAppFFIInline fc ccs fargs ret (f pd) args
mapPostDrops f (ROp fc lazy op args pd) = ROp fc lazy op args (f pd)
mapPostDrops f (RExtPrim fc lazy p args pd) = RExtPrim fc lazy p args (f pd)
mapPostDrops f (RStructGet fc sv sf pd) = RStructGet fc sv sf (f pd)
mapPostDrops f (RStructSet fc sv sf val pd) = RStructSet fc sv sf val (f pd)
mapPostDrops f (RFill fc cell k val pd) = RFill fc cell k val (f pd)
mapPostDrops f (RCmpCase fc op args pd t e) = RCmpCase fc op args (f pd) t e
mapPostDrops f (RForce fc lr v pd) = RForce fc lr v (f pd)
mapPostDrops f (RLoopContinue fc args pd) = RLoopContinue fc args (f pd)
mapPostDrops f (RLoop {sameLen} fc ps initial pd k) = RLoop fc ps initial (f pd) k
mapPostDrops _ e@(RV {}) = e
mapPostDrops _ e@(RAppName {}) = e
mapPostDrops _ e@(RUnderApp {}) = e
mapPostDrops _ e@(RApp {}) = e
mapPostDrops _ e@(RLet {}) = e
mapPostDrops _ e@(RCon {}) = e
mapPostDrops _ e@(RRetPack {}) = e
mapPostDrops _ e@(RStackCon {}) = e
mapPostDrops _ e@(RConCase {}) = e
mapPostDrops _ e@(RConstCase {}) = e
mapPostDrops _ e@(RPrimVal {}) = e
mapPostDrops _ e@(RErased {}) = e
mapPostDrops _ e@(RCrash {}) = e
mapPostDrops _ e@(RDup {}) = e
mapPostDrops _ e@(RDrop {}) = e
mapPostDrops _ e@(RFree {}) = e
mapPostDrops _ e@(RReleaseReuse {}) = e
mapPostDrops _ e@(RReuseOffer {}) = e
mapPostDrops _ e@(RMemoize {}) = e
mapPostDrops _ e@(RDelay {}) = e
mapPostDrops _ e@(RJoin {}) = e
mapPostDrops _ e@(RJump {}) = e

||| The children of `e`, each with the locals it binds for that child alone: a `let`'s variable for its body, an
||| alternative's fields for that alternative, a loop's parameters for its body, a join point's parameters for its
||| body. (No `RConCase` default, `RLet` value or `RJoin` scope binds anything.) The order is `children`'s.
export
childScopes : RCExp -> List (List LocalId, RCExp)
childScopes (RLet _ var _ value body) = [([], value), ([var], body)]
childScopes (RConCase _ _ alts mDef) = map (\(MkRConAlt _ _ _ as b) => (as, b)) alts ++ map (\d => ([], d)) (toList mDef)
childScopes (RLoop _ ps _ _ k) = [(map fst ps, k)]
childScopes (RJoin _ _ params scope body) = [([], scope), (map fst params, body)]
childScopes e = map (\c => ([], c)) (children e)

||| The kinds the "is this local used" walks count (`freeLocalsR`, `mentionsLocal`, `countUsesR`): every
||| position that reads the local or acts on it (`dup`, `drop`, `free`, `releaseReuse`, `reuseOffer`), but
||| not a `postDrop`/`prologueDrop` entry, which for a call or a primitive only repeats an operand the same node
||| reads, nor a `reuse=`. Before RC annotation only `Operand` exists, so there the walks count exactly the reads.
|||
||| One exception to "only repeats an operand": an `RLoop`'s `prologueDrop` names the parameter the loop has
||| shadowed natively, which no operand of the loop names. After Loop, a walk of these kinds says such a
||| parameter is not used by the loop; `namedAnywhere` is the one that sees it. No caller asks that of an
||| `RLoop` today.
export
isUse : RefKind -> Bool
isUse PostDrop = False
isUse ReuseFrom = False
isUse _ = True

-- (`nodeRefs`, `childScopes` and `isUse` come first: the walks below are written on them.)

-- Structural analyses used by RC.idr (ownership annotation) and
-- Compiler.RC2.Reuse (constructor-reuse-in-place bookkeeping).

||| The locals `e` uses that it does not bind itself (`isUse` kinds; a binder hides its local from the
||| scope it is the binder of, `childScopes`). The set grows along one walk that carries the binders in
||| scope down, rather than being built per subtree and merged on the way back up, which for a long chain of
||| `let`s copied the set of the whole rest at every link.
export
freeLocalsR : RCExp -> SortedSet RCLocal
freeLocalsR = go empty empty
  where
    go : SortedSet RCLocal -> SortedSet RCLocal -> RCExp -> SortedSet RCLocal
    go bound acc e =
        let acc' = foldl (\a, (k, x) => if isUse k && not (contains x bound) then insert x a else a) acc (nodeRefs e)
        in foldl (\a, (bs, c) => go (foldl (\s, b => insert (RCLoc b) s) bound bs) a c) acc' (childScopes e)

||| `insert` every element of `xs`, one at a time, into `acc` -- never
||| `union (fromList xs) acc`, see `mentionedLocalsAcc`'s own note on
||| which way round `Data.SortedSet.union` actually copies.
insertAll : List RCLocal -> SortedSet RCLocal -> SortedSet RCLocal
insertAll xs acc = foldl (flip insert) acc xs

||| Threads one accumulator through the whole walk rather than building
||| a set per node and merging them on the way back up. That matters
||| more than it looks: `Data.SortedSet.union x y` is `foldr insert x y`
||| -- it inserts all of *`y`* into `x`, the opposite of what its own
||| doc comment says -- so the natural `union <small direct refs>
||| <big recursive result>` spelling copies the entire accumulated set
||| at every level, which over a long ANF `RLet` chain is quadratic.
||| Inserting into a single accumulator has no merge step at all.
mentionedLocalsAcc : SortedSet RCLocal -> RCExp -> SortedSet RCLocal
mentionedLocalsAcc acc e =
    let acc' = insertAll (map snd (nodeRefs e)) acc
    in case children e of
            -- one child (a `let` body, a `dup`, a loop body): a tail call, so a long chain takes no stack
            [k] => mentionedLocalsAcc acc' k
            ks => foldl mentionedLocalsAcc acc' ks

||| Every `RCLocal` named anywhere in `e`, in a position of any `RefKind` (`nodeRefs`): operands and
||| the ownership positions alike, a `postDrop` entry included. `freeLocalsR`, `mentionsLocal` and `countUsesR`
||| count only the `isUse` kinds and respect binders; this one is for the caller that asks "is it named at
||| all" (`Compiler.RC2.DeadVars`, at the very end of the pipeline; also `DualABI`, `StackCon` and `JoinPoints`).
|||
||| Deliberately *not* subtracting binders is what lets a caller ask
||| the question once for a whole definition instead of once per
||| binding scope: every local id within one definition is unique
||| (`Compiler.RC2.Util`'s own `VarId`), so "named anywhere in this
||| definition" and "named within its own binder's scope" answer the
||| same for any id that definition binds.
export
mentionedLocals : RCExp -> SortedSet RCLocal
mentionedLocals = mentionedLocalsAcc empty

||| One step of `ownedUsedIn`'s own accumulation: record `v`, but only
||| if it's one of the targets and isn't recorded already (so the count
||| alongside stays exact, which is what makes the early exit safe).
targetHit : SortedSet RCLocal -> (SortedSet RCLocal, Nat) -> RCLocal -> (SortedSet RCLocal, Nat)
targetHit targets st@(acc, n) v =
    if contains v targets && not (contains v acc) then (insert v acc, S n) else st

targetHits : SortedSet RCLocal -> (SortedSet RCLocal, Nat) -> List RCLocal -> (SortedSet RCLocal, Nat)
targetHits targets st vs = foldl (targetHit targets) st vs

ownedUsedGo : (targets : SortedSet RCLocal) -> (wanted : Nat)
           -> (SortedSet RCLocal, Nat) -> RCExp -> (SortedSet RCLocal, Nat)
ownedUsedGo targets wanted st@(_, found) e =
    if found >= wanted then st else step e
  where
    hit : (SortedSet RCLocal, Nat) -> RCLocal -> (SortedSet RCLocal, Nat)
    hit = targetHit targets

    hits : (SortedSet RCLocal, Nat) -> List RCLocal -> (SortedSet RCLocal, Nat)
    hits = targetHits targets

    step : RCExp -> (SortedSet RCLocal, Nat)
    step (RV _ v) = hit st v
    step (RAppName _ _ _ args) = hits st args
    step (RAppNameRep _ _ _ _ postDrop args) = hits (hits st (map RCLoc postDrop)) args
    step (RAppFFIInline _ _ _ _ postDrop args) = hits (hits st (map RCLoc postDrop)) args
    step (RUnderApp _ _ _ args) = hits st args
    step (RDelay _ _ _ caps) = hits st caps
    step (RForce _ _ v _) = hit st v
    step (RApp _ _ c args) = hits (hit st c) (forget args)
    -- `reuseFrom`/`postDrop` positions are deliberately not counted, to
    -- stay what `isUse` counts (the `PostDrop` and `ReuseFrom` kinds repeat
    -- a position some other node already names).
    step (RCon _ _ _ _ args _) = hits st args
    step (RRetPack _ _ _ fields) = hits st fields
    step (RStackCon _ _ _ _ args) = hits st args
    step (ROp _ _ _ args _) = hits st (toList args)
    step (RExtPrim _ _ _ args _) = hits st args
    step (RStructGet _ structVar _ _) = hit st structVar
    step (RStructSet _ structVar _ value _) = hit (hit st structVar) value
    step (RFill _ cell field value _) = hit (hit (hit st cell) field) value
    step (RLet _ _ _ value body) =
        ownedUsedGo targets wanted (ownedUsedGo targets wanted st value) body
    step (RCmpCase _ _ args _ t f) =
        ownedUsedGo targets wanted (ownedUsedGo targets wanted (hits st (toList args)) t) f
    step (RConCase _ sc alts mDef) =
        let st' = foldl (\a, (MkRConAlt _ _ _ _ body) => ownedUsedGo targets wanted a body)
                        (hit st sc) alts
        in maybe st' (ownedUsedGo targets wanted st') mDef
    step (RConstCase _ sc alts mDef) =
        let st' = foldl (\a, (MkRConstAlt _ body) => ownedUsedGo targets wanted a body)
                        (hit st sc) alts
        in maybe st' (ownedUsedGo targets wanted st') mDef
    step (RDup _ v _ body) = ownedUsedGo targets wanted (hit st (RCLoc v)) body
    step (RDrop _ vars body) = ownedUsedGo targets wanted (hits st (map RCLoc vars)) body
    step (RFree _ v body) = ownedUsedGo targets wanted (hit st (RCLoc v)) body
    step (RReleaseReuse _ v body) = ownedUsedGo targets wanted (hit st (RCLoc v)) body
    step (RReuseOffer _ sc dupOnShared dropOnUnique body) =
        ownedUsedGo targets wanted (hits (hits (hit st (RCLoc sc)) (map RCLoc dupOnShared)) (map RCLoc dropOnUnique)) body
    -- `Compiler.RC2.RC` never sees either (both are built later, by
    -- `Compiler.RC2.Loop`); they are covered here so that this walk stays
    -- right for a tree that has one.
    step (RLoop _ _ initial prologueDrop body) =
        ownedUsedGo targets wanted (hits (hits st initial) (map RCLoc prologueDrop)) body
    step (RLoopContinue _ args postDrop) = hits (hits st args) (map RCLoc postDrop)
    step (RMemoize _ _ _ body) = ownedUsedGo targets wanted st body
    step _ = st

||| `intersection targets (freeLocalsR e)`, without ever building
||| `freeLocalsR e`: only locals in `targets` are collected, and the
||| walk stops as soon as all of them have been found.
|||
||| This is the shape every ownership decision in `Compiler.RC2.RC`
||| actually wants -- "which of the handful of locals I currently own
||| are still used below" -- and asking it directly rather than via
||| `freeLocalsR` is what keeps it off the pass's own critical path.
||| `freeLocalsR body` at every `RLet` and every branch arm builds a set
||| of *every* local below that point, so a nested case tree or a long
||| ANF let chain re-derives (and re-allocates) an ever-larger set per
||| level, which dominates the pass's own time on large programs.
|||
||| Binder subtraction is deliberately skipped: a target is by
||| construction a local already bound *above* the point being asked
||| about, and every local id within a definition is unique
||| (`Compiler.RC2.Util`'s own `VarId`), so nothing below can rebind
||| one.
export
ownedUsedIn : (targets : SortedSet RCLocal) -> RCExp -> SortedSet RCLocal
ownedUsedIn targets e =
    fst (ownedUsedGo targets (length (Prelude.toList targets)) (empty, 0) e)

||| `contains l (freeLocalsR e)` without building the set: the same kinds and the same binders, but it
||| stops at the first hit.
export
mentionsLocal : RCLocal -> RCExp -> Bool
mentionsLocal l e = any (\(k, x) => isUse k && x == l) (nodeRefs e) || inScopes (childScopes e)
  where
    -- the last child is a tail call, as in the hand-written clauses (`a || b` with `b` the last)
    inScopes : List (List LocalId, RCExp) -> Bool
    inScopes [] = False
    inScopes [(bs, c)] = not (elem l (map RCLoc bs)) && mentionsLocal l c
    inScopes ((bs, c) :: rest) = (not (elem l (map RCLoc bs)) && mentionsLocal l c) || inScopes rest

||| `contains l (mentionedLocals e)` without building the set: `l` named in any kind of position anywhere in
||| `e`, binders ignored; it stops at the first hit.
export
namedAnywhere : RCLocal -> RCExp -> Bool
namedAnywhere l e = any ((== l) . snd) (nodeRefs e) || inChildren (children e)
  where
    inChildren : List RCExp -> Bool
    inChildren [] = False
    inChildren [c] = namedAnywhere l c
    inChildren (c :: rest) = namedAnywhere l c || inChildren rest

||| How many times `l` is referenced anywhere in `e` -- unlike
||| `freeLocalsR`'s set (which collapses repeats), RC.idr's
||| `inlineableRep` needs the exact count to tell "referenced exactly
||| once, safe to splice its defining expression in at that one site
||| instead of declaring a variable" apart from "referenced more than
||| once, inlining would duplicate its computation." Counts the `isUse`
||| kinds, an `RDup` for `S extra` references, and does not look at binders.
export
countUsesR : RCLocal -> RCExp -> Nat
countUsesR l e = here + sum (map (countUsesR l) (children e))
  where
    here : Nat
    here = case e of
                RDup _ v extra _ => if RCLoc v == l then S extra else 0
                _ => length (filter (\(k, x) => isUse k && x == l) (nodeRefs e))

export
usedConstructorsR : RCExp -> SortedSet Name
usedConstructorsR (RLet _ _ _ value body) = union (usedConstructorsR value) (usedConstructorsR body)
usedConstructorsR (RCon _ n _ _ _ _) = singleton n
usedConstructorsR (RRetPack _ n _ _) = singleton n
usedConstructorsR (RStackCon _ n _ _ _) = singleton n
usedConstructorsR (RCmpCase _ _ _ _ t f) = union (usedConstructorsR t) (usedConstructorsR f)
usedConstructorsR (RConCase _ _ alts mDef) =
    let altsCons = map (\(MkRConAlt _ _ _ _ body) => usedConstructorsR body) alts
    in concat (maybe altsCons (\d => usedConstructorsR d :: altsCons) mDef)
usedConstructorsR (RConstCase _ _ alts mDef) =
    let altsCons = map (\(MkRConstAlt _ body) => usedConstructorsR body) alts
    in concat (maybe altsCons (\d => usedConstructorsR d :: altsCons) mDef)
usedConstructorsR (RDup _ _ _ body) = usedConstructorsR body
usedConstructorsR (RDrop _ _ body) = usedConstructorsR body
usedConstructorsR (RFree _ _ body) = usedConstructorsR body
usedConstructorsR (RReleaseReuse _ _ body) = usedConstructorsR body
usedConstructorsR (RReuseOffer _ _ _ _ body) = usedConstructorsR body
usedConstructorsR (RMemoize _ _ _ body) = usedConstructorsR body
usedConstructorsR _ = empty

------------------------------------------------------------------------
-- Generic `Name`-collecting fold
--
-- `Compiler.RC2.DeadCode`'s reachability walk and
-- `Compiler.RC2.Emit.ExternRefs`'s two forward-declaration walks are
-- the same exhaustive `RCExp`/`RCLocal` recursion, differing only in
-- which name-bearing nodes they care about. That recursion is written
-- once here so a new `RCExp`/`RCLocal` constructor forces a single
-- update rather than three. `freeLocalsR`/`countUsesR`/
-- `usedConstructorsR` above stay separate on purpose: they collect
-- `RCLocal`s / use counts / *constructor* names, a different question
-- with a different accumulator, not a `Name`-set the callbacks below
-- could express.

||| What a name-bearing `RCExp`/`RCLocal` node contributes to a
||| `foldRCNamesR` pass -- each field answers "given this name (and,
||| for a call, its arguments), what does it add to the result", and
||| the fold supplies every bit of the structural recursion.
public export
record RCNameFold m where
  constructor MkRCNameFold
  ||| `RAppName` -- a saturated direct call. `args` in full so a caller
  ||| can take `length args` for the arity.
  onAppName : Name -> List RCLocal -> m
  ||| `RAppNameRep` -- a dual-ABI worker call.
  onAppNameRep : Name -> m
  ||| `RUnderApp` -- a partial-application closure build.
  onUnderApp : Name -> m
  ||| `RUnderApp` again, with the arguments it supplies (not `RDelay`, which
  ||| has no known argument list of the callee).
  onUnderAppArgs : Name -> List RCLocal -> m
  ||| `RCon` (dynamic) and `RCConstCon` (`ConstFold`-folded literal) --
  ||| `tag` distinguishes the untagged ones that carry a runtime
  ||| name string (`doc/constructor-layout.md`).
  onCon : Name -> (tag : Maybe Int) -> m
  ||| `RCConstPartial` -- a `ConstFold`-folded closure over constants.
  onConstClosure : Name -> m
  ||| An alternative of an `RConCase`: an untagged one is matched against
  ||| the runtime name string of its constructor.
  onConAlt : Name -> (tag : Maybe Int) -> m

||| An `RCNameFold` contributing nothing anywhere -- start from this
||| and override only the fields a given walker cares about (record
||| update syntax: `{ onAppName := ... } noRCNames`).
public export
noRCNames : Monoid m => RCNameFold m
noRCNames = MkRCNameFold (\_,_ => neutral) (\_ => neutral) (\_ => neutral) (\_,_ => neutral)
                         (\_,_ => neutral) (\_ => neutral) (\_,_ => neutral)

export
foldRCNamesL : Monoid m => RCNameFold m -> RCLocal -> m
foldRCNamesL nf (RCConstPartial n _ caps) = nf.onConstClosure n <+> concatMap (foldRCNamesL nf) caps
foldRCNamesL nf (RCConstCon n _ tag args) = nf.onCon n tag <+> concatMap (foldRCNamesL nf) args
foldRCNamesL _  (RCLoc _)                 = neutral
foldRCNamesL _  RCNull                    = neutral
foldRCNamesL _  RCErased                  = neutral
foldRCNamesL _  RCWorld                   = neutral
foldRCNamesL _  (RCConst _)               = neutral
foldRCNamesL _  (RCEmptyCon {})           = neutral

export
foldRCNamesR : Monoid m => RCNameFold m -> RCExp -> m
foldRCNamesR nf = go
  where
    l : RCLocal -> m
    l = foldRCNamesL nf

    ls : List RCLocal -> m
    ls = concatMap l

    go : RCExp -> m
    go (RV _ x) = l x
    go (RAppName _ _ n args) = nf.onAppName n args <+> ls args
    go (RAppNameRep _ n _ _ postDrop args) = nf.onAppNameRep n <+> ls (map RCLoc postDrop) <+> ls args
    go (RAppFFIInline _ _ _ _ postDrop args) = ls (map RCLoc postDrop) <+> ls args
    go (RUnderApp _ n _ args) = nf.onUnderApp n <+> nf.onUnderAppArgs n args <+> ls args
    go (RDelay _ _ n caps) = nf.onUnderApp n <+> ls caps
    go (RForce _ _ v postDrop) = l v <+> ls (map RCLoc postDrop)
    go (RApp _ _ c args) = l c <+> ls (forget args)
    go (RLet _ _ _ value body) = go value <+> go body
    go (RCon _ n _ tag args reuseFrom) = nf.onCon n tag <+> ls args <+> maybe neutral l reuseFrom
    go (RRetPack _ n tag fields) = nf.onCon n (Just tag) <+> ls fields
    go (RStackCon _ n _ tag args) = nf.onCon n (Just tag) <+> ls args
    go (ROp _ _ _ args postDrop) = ls (toList args) <+> ls (map RCLoc postDrop)
    go (RExtPrim _ _ _ args postDrop) = ls args <+> ls (map RCLoc postDrop)
    go (RStructGet _ structVar _ postDrop) = l structVar <+> ls (map RCLoc postDrop)
    go (RStructSet _ structVar _ value postDrop) = l structVar <+> l value <+> ls (map RCLoc postDrop)
    go (RFill _ cell field value postDrop) = l cell <+> l field <+> l value <+> ls (map RCLoc postDrop)
    go (RCmpCase _ _ args postDrop whenTrue whenFalse) =
        ls (toList args) <+> ls (map RCLoc postDrop) <+> go whenTrue <+> go whenFalse
    go (RConCase _ sc alts mDef) =
        l sc <+> concatMap (\(MkRConAlt n _ tag _ body) => nf.onConAlt n tag <+> go body) alts <+> maybe neutral go mDef
    go (RConstCase _ sc alts mDef) =
        l sc <+> concatMap (\(MkRConstAlt _ body) => go body) alts <+> maybe neutral go mDef
    go (RPrimVal _ _) = neutral
    go (RErased _) = neutral
    go (RCrash _ _) = neutral
    go (RDup _ v _ body) = l (RCLoc v) <+> go body
    go (RDrop _ vars body) = ls (map RCLoc vars) <+> go body
    go (RFree _ v body) = l (RCLoc v) <+> go body
    go (RReleaseReuse _ v body) = l (RCLoc v) <+> go body
    go (RLoop _ _ initial prologueDrop body) = ls initial <+> ls (map RCLoc prologueDrop) <+> go body
    go (RLoopContinue _ args postDrop) = ls args <+> ls (map RCLoc postDrop)
    go (RReuseOffer _ sc dupOnShared dropOnUnique body) =
        l (RCLoc sc) <+> ls (map RCLoc dupOnShared) <+> ls (map RCLoc dropOnUnique) <+> go body
    go (RMemoize _ _ _ body) = go body
    go (RJoin _ _ params scope body) = go scope <+> go body
    go (RJump _ _ args) = ls args

||| `foldRCNamesR` lifted over a whole `RCDef` (only `MkRCFun`/
||| `MkRCError` carry an `RCExp` body).
export
foldRCNamesD : Monoid m => RCNameFold m -> RCDef -> m
foldRCNamesD nf (MkRCFun _ _ _ body) = foldRCNamesR nf body
foldRCNamesD nf (MkRCError body)     = foldRCNamesR nf body
foldRCNamesD _  (MkRCCon _ _ _)      = neutral
foldRCNamesD _  (MkRCForeign _ _ _)  = neutral

------------------------------------------------------------------------
-- Generic post-RC walks, shared by Compiler.RC2.PushCon and
-- Compiler.RC2.DualABI's struct return.

||| The operands a node reads itself, leaving out the positions that
||| only release or reuse a local (`drop`, `reuseOffer`'s scrutinee,
||| `releaseReuse`, a constructor's `reuse=`).
export
directReads : RCExp -> List RCLocal
directReads e = mapMaybe (\(k, l) => if isRead k then Just l else Nothing) (nodeRefs e)
  where
    isRead : RefKind -> Bool
    isRead DropOf = False
    isRead ReleaseOf = False
    isRead OfferScrutinee = False
    isRead ReuseFrom = False
    isRead _ = True

conAltBody : RConAlt -> RCExp
conAltBody (MkRConAlt _ _ _ _ b) = b

setConAltBody : RConAlt -> RCExp -> RConAlt
setConAltBody (MkRConAlt n ci t as _) b = MkRConAlt n ci t as b

constAltBody : RConstAlt -> RCExp
constAltBody (MkRConstAlt _ b) = b

setConstAltBody : RConstAlt -> RCExp -> RConstAlt
setConstAltBody (MkRConstAlt c _) b = MkRConstAlt c b

||| The alternatives with the bodies of `ks` in order; one without a child keeps its own.
zipConAlts : List RConAlt -> List RCExp -> List RConAlt
zipConAlts [] _ = []
zipConAlts (a :: rest) ks = setConAltBody a (fromMaybe (conAltBody a) (head' ks)) :: zipConAlts rest (drop 1 ks)

zipConstAlts : List RConstAlt -> List RCExp -> List RConstAlt
zipConstAlts [] _ = []
zipConstAlts (a :: rest) ks = setConstAltBody a (fromMaybe (constAltBody a) (head' ks)) :: zipConstAlts rest (drop 1 ks)

||| The default replaced by the one child that is left, if there is a default.
defKeep : Maybe RCExp -> List RCExp -> Maybe RCExp
defKeep (Just m) rest = Just (case rest of { [d] => d; _ => m })
defKeep Nothing _ = Nothing

nonEmptyZipCon : NonEmpty alts -> NonEmpty (zipConAlts alts as)
nonEmptyZipCon IsNonEmpty = IsNonEmpty

nonEmptyZipConst : NonEmpty alts -> NonEmpty (zipConstAlts alts as)
nonEmptyZipConst IsNonEmpty = IsNonEmpty

||| `e` with its `children` replaced, in the same order.
export
withChildren : RCExp -> List RCExp -> RCExp
withChildren (RLet fc v r _ _) [value, body] = RLet fc v r value body
withChildren (RCmpCase fc op args pd _ _) [t, f] = RCmpCase fc op args pd t f
withChildren (RConCase {ne} fc sc alts mDef) ks =
    let (as, rest) = splitAt (length alts) ks
    in RConCase {ne = nonEmptyZipCon ne} fc sc (zipConAlts alts as) (defKeep mDef rest)
withChildren (RConstCase {ne} fc sc alts mDef) ks =
    let (as, rest) = splitAt (length alts) ks
    in RConstCase {ne = nonEmptyZipConst ne} fc sc (zipConstAlts alts as) (defKeep mDef rest)
withChildren (RDup fc v x _) [k] = RDup fc v x k
withChildren (RDrop fc vs _) [k] = RDrop fc vs k
withChildren (RFree fc v _) [k] = RFree fc v k
withChildren (RReleaseReuse fc v _) [k] = RReleaseReuse fc v k
withChildren (RReuseOffer fc sc ds us _) [k] = RReuseOffer fc sc ds us k
withChildren (RLoop fc ps i pd _) [k] = RLoop fc ps i pd k
withChildren (RMemoize fc n r _) [k] = RMemoize fc n r k
withChildren (RJoin fc label params _ _) [scope, body] = RJoin fc label params scope body
withChildren e _ = e

||| The locals bound with a `Rep` other than `RBoxed` (a parameter of `args`,
||| a `let`, a loop parameter): they own nothing, so handing one over
||| releases nothing either.
export
nativeBoundLocals : List (LocalId, Rep) -> RCExp -> SortedSet LocalId
nativeBoundLocals args body = go (fromList (mapMaybe native args)) body
  where
    native : (LocalId, Rep) -> Maybe LocalId
    native (_, RBoxed) = Nothing
    native (i, _) = Just i

    go : SortedSet LocalId -> RCExp -> SortedSet LocalId
    go acc e = let acc' = case e of
                               RLet _ x RBoxed _ _ => acc
                               RLet _ x _ _ _ => insert x acc
                               RLoop _ ps _ _ _ => foldl (\s, p => maybe s (\i => insert i s) (native p)) acc ps
                               _ => acc
               in foldl go acc' (children e)

||| The tail positions directly below a node that only passes its value on:
||| a `let` body, an ownership wrapper's continuation, every arm of a branch.
||| `Nothing` for any other node, which is itself a tail (or is not one).
||| The one place that says which nodes a tail walk goes through.
export
tailChildren : RCExp -> Maybe (List RCExp)
tailChildren (RLet _ _ _ _ body) = Just [body]
tailChildren (RDup _ _ _ k) = Just [k]
tailChildren (RDrop _ _ k) = Just [k]
tailChildren (RFree _ _ k) = Just [k]
tailChildren (RReleaseReuse _ _ k) = Just [k]
tailChildren (RReuseOffer _ _ _ _ k) = Just [k]
tailChildren (RCmpCase _ _ _ _ t f) = Just [t, f]
tailChildren (RConCase _ _ alts mDef) = Just (map (\(MkRConAlt _ _ _ _ b) => b) alts ++ toList mDef)
tailChildren (RConstCase _ _ alts mDef) = Just (map (\(MkRConstAlt _ b) => b) alts ++ toList mDef)
tailChildren (RJoin _ _ _ scope body) = Just [scope, body]
tailChildren _ = Nothing

||| `tailChildren` in an `Applicative`: `e` rebuilt with `f` run on each tail
||| below it, left to right (alternatives first, then the default); `Nothing`
||| when `e` passes nothing on. `Core`'s own `Applicative` is a named
||| implementation, so a caller in `Core` passes `@{Applicative.CORE}`.
export
traverseTailChildren : Applicative f => (RCExp -> f RCExp) -> RCExp -> Maybe (f RCExp)
traverseTailChildren f (RLet fc v r value body) = Just (RLet fc v r value <$> f body)
traverseTailChildren f (RDup fc v n k) = Just (RDup fc v n <$> f k)
traverseTailChildren f (RDrop fc vs k) = Just (RDrop fc vs <$> f k)
traverseTailChildren f (RFree fc v k) = Just (RFree fc v <$> f k)
traverseTailChildren f (RReleaseReuse fc v k) = Just (RReleaseReuse fc v <$> f k)
traverseTailChildren f (RReuseOffer fc sc ds us k) = Just (RReuseOffer fc sc ds us <$> f k)
traverseTailChildren f (RCmpCase fc op args pd t e) = Just (RCmpCase fc op args pd <$> f t <*> f e)
traverseTailChildren f (RConCase {ne} fc sc alts mDef) =
    Just ((\(alts' ** d' ** ne') => RConCase {ne = ne'} fc sc alts' d')
          <$> traverseCase (\(MkRConAlt n ci t as b) => MkRConAlt n ci t as <$> f b) f alts mDef ne)
traverseTailChildren f (RConstCase {ne} fc sc alts mDef) =
    Just ((\(alts' ** d' ** ne') => RConstCase {ne = ne'} fc sc alts' d')
          <$> traverseCase (\(MkRConstAlt c b) => MkRConstAlt c <$> f b) f alts mDef ne)
traverseTailChildren f (RJoin fc label params scope body) = Just (RJoin fc label params <$> f scope <*> f body)
traverseTailChildren _ _ = Nothing

||| `v` is only ever released or reused below, never read or `dup`'d:
||| the post-RC form of "`v` doesn't escape", which also makes it unique.
export
onlyReleased : LocalId -> RCExp -> Bool
onlyReleased v e = not (elem (RCLoc v) (directReads e)) && all (onlyReleased v) (children e)

||| Rebuilds `e` with `f` applied to each immediate child.
export
mapChildren : (RCExp -> RCExp) -> RCExp -> RCExp
mapChildren f (RLet fc v r value body) = RLet fc v r (f value) (f body)
mapChildren f (RCmpCase fc op args pd t e) = RCmpCase fc op args pd (f t) (f e)
mapChildren f (RConCase {ne} fc sc alts mDef) =
    RConCase {ne = nonEmptyMap ne} fc sc (map (\(MkRConAlt n ci t as b) => MkRConAlt n ci t as (f b)) alts) (map f mDef)
mapChildren f (RConstCase {ne} fc sc alts mDef) =
    RConstCase {ne = nonEmptyMap ne} fc sc (map (\(MkRConstAlt c b) => MkRConstAlt c (f b)) alts) (map f mDef)
mapChildren f (RDup fc x n k) = RDup fc x n (f k)
mapChildren f (RDrop fc vs k) = RDrop fc vs (f k)
mapChildren f (RFree fc x k) = RFree fc x (f k)
mapChildren f (RReleaseReuse fc x k) = RReleaseReuse fc x (f k)
mapChildren f (RReuseOffer fc sc ds us k) = RReuseOffer fc sc ds us (f k)
mapChildren f (RLoop {sameLen} fc ps initial pd k) = RLoop fc ps initial pd (f k)
mapChildren f (RMemoize fc n r k) = RMemoize fc n r (f k)
mapChildren f (RJoin fc label params scope body) = RJoin fc label params (f scope) (f body)
mapChildren _ e = e

||| `mapChildren` in an `Applicative`: rebuilds `e` with `f` run on each
||| immediate child, left to right.
export
traverseChildren : Applicative f => (RCExp -> f RCExp) -> RCExp -> f RCExp
traverseChildren f (RLet fc v r value body) = RLet fc v r <$> f value <*> f body
traverseChildren f (RCmpCase fc op args pd t e) = RCmpCase fc op args pd <$> f t <*> f e
traverseChildren f (RConCase {ne} fc sc alts mDef) =
    (\(alts' ** d' ** ne') => RConCase {ne = ne'} fc sc alts' d')
    <$> traverseCase (\(MkRConAlt n ci tag as b) => MkRConAlt n ci tag as <$> f b) f alts mDef ne
traverseChildren f (RConstCase {ne} fc sc alts mDef) =
    (\(alts' ** d' ** ne') => RConstCase {ne = ne'} fc sc alts' d')
    <$> traverseCase (\(MkRConstAlt c b) => MkRConstAlt c <$> f b) f alts mDef ne
traverseChildren f (RDup fc x n k) = RDup fc x n <$> f k
traverseChildren f (RDrop fc vs k) = RDrop fc vs <$> f k
traverseChildren f (RFree fc x k) = RFree fc x <$> f k
traverseChildren f (RReleaseReuse fc x k) = RReleaseReuse fc x <$> f k
traverseChildren f (RReuseOffer fc sc ds us k) = RReuseOffer fc sc ds us <$> f k
traverseChildren f (RLoop {sameLen} fc ps initial pd k) = RLoop fc ps initial pd <$> f k
traverseChildren f (RMemoize fc n r k) = RMemoize fc n r <$> f k
traverseChildren f (RJoin fc label params scope body) = RJoin fc label params <$> f scope <*> f body
traverseChildren _ e = pure e

||| A constant that two of `cs` are, by `==` (as in C for a `Double`: `0.0` and `-0.0` are one). The alternatives of a
||| case must have none (`MkRConstAlt`).
export
duplicateConst : List Constant -> Maybe Constant
duplicateConst [] = Nothing
duplicateConst (c :: cs) = if elem c cs then Just c else duplicateConst cs
