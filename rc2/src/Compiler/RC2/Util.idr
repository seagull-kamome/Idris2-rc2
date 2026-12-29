||| Small, dependency-light helpers shared by two or more other
||| Compiler.RC2 modules with nothing else in common. Kept leaf-level on
||| purpose: this module must never depend on anything beyond Compiler.RC2.RCExp/Types, so
||| every existing pass module stays free to import it without risking
||| an import cycle.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Util

import Compiler.RC2.RCExp
import Compiler.RC2.Types

import Core.CompileExpr
import Core.Context

import Data.SortedMap
import Data.SortedSet
import Data.Vect

%default total

||| `concatMap f xs` of a `List`, for a list as long as the whole program: in
||| linear time, where `concatMap` is quadratic (code-style-Idris2.md), and
||| without recursing as deep as `xs` is long, as `foldr` would.
export
concatMapLinear : (a -> List b) -> List a -> List b
concatMapLinear f xs = reverse (foldl (\acc, x => reverseOnto acc (f x)) [] xs)

||| RC.idr wraps a branch/scope body in a leading `RDrop` node whenever
||| there are dead owned variables at its entry. Peel it off so its
||| drop list can be inspected/refined by a later pass instead of
||| unconditionally emitting the drops as-is.
export
peelDrop : RCExp -> (List LocalId, RCExp)
peelDrop (RDrop _ locs cont) = (locs, cont)
peelDrop e = ([], e)

||| Whether the operation can neither fail nor trap, so it may run where it did not
||| (hoisted ahead of a guard) or not run where it did (its result never read). An
||| integer `Div`/`Mod` qualifies only with a literal divisor that can neither trap
||| (zero) nor overflow (`-1`, as in `INT_MIN / -1`). `Crash` never qualifies.
||| Double division and every other operation always do.
export
opCannotFail : PrimFn n -> List RCLocal -> Bool
opCannotFail fn args = case fn of
    Div ty => divisionOk ty args
    Mod ty => divisionOk ty args
    Crash => False
    _ => True
  where
    literalOk : Constant -> Bool
    literalOk (I x) = x /= 0 && x /= -1
    literalOk (I8 x) = x /= 0 && x /= -1
    literalOk (I16 x) = x /= 0 && x /= -1
    literalOk (I32 x) = x /= 0 && x /= -1
    literalOk (I64 x) = x /= 0 && x /= -1
    literalOk (BI x) = x /= 0 && x /= -1
    literalOk (B8 x) = x /= 0
    literalOk (B16 x) = x /= 0
    literalOk (B32 x) = x /= 0
    literalOk (B64 x) = x /= 0
    literalOk _ = False

    divisionOk : PrimType -> List RCLocal -> Bool
    divisionOk _ [_, RCConst c] = literalOk c
    divisionOk DoubleType _ = True
    divisionOk _ _ = False

||| Whether `step` accepts the body of every function that running `ns` can
||| reach. `step acc e` is `Nothing` if it rejects `e`, else what `e` calls,
||| after `acc`. A name without a body here (a C function, another module's in
||| an incremental compile) is rejected, as nothing is known of it.
export covering
reachOnly : (step : List Name -> RCExp -> Maybe (List Name)) -> SortedMap Name RCDef -> List Name -> Bool
reachOnly step defOf = go empty
  where
    go : SortedSet Name -> List Name -> Bool
    go _ [] = True
    go seen (n :: ns) =
        if contains n seen then go seen ns
        else case lookup n defOf of
                  Just (MkRCFun _ _ _ body) => maybe False (go (insert n seen)) (step ns body)
                  _ => False

||| Assign consecutive fresh ids, starting at `nextId`, to each eligible
||| `(p, ty)` pair -- pairing each original id with its own shadow id
||| and the native type it was found eligible at.
export
assignShadowIds : (nextId : Int) -> List (LocalId, ty) -> List (LocalId, LocalId, ty)
assignShadowIds _ [] = []
assignShadowIds nextId ((p, ty) :: rest) = (p, MkLocalId nextId, ty) :: assignShadowIds (nextId + 1) rest

||| `RCLocal`'s own representation, given `reps` -- the "missing id
||| defaults to `RBoxed`" convention every caller relies on (a
||| top-level function argument, or an as-yet-unseen bound local, is
||| always genuinely Boxed at that point -- `reps` only ever records a
||| *promotion* away from that default). The same lookup
||| `Compiler.RC2.Emit.Util`'s own (`Core`-monadic, `RepMap`-backed)
||| `repOfLocal` performs at emission time, just written as a pure
||| function here for passes that have no `Core` context of their own
||| to thread a ref through.
export
localRepIn : SortedMap LocalId Rep -> RCLocal -> Rep
localRepIn _ RCNull = RBoxed
localRepIn _ RCErased = RBoxed
localRepIn _ RCWorld = RBoxed
localRepIn reps (RCLoc i) = fromMaybe RBoxed (lookup i reps)
localRepIn _ (RCConst c) = fromMaybe RBoxed (RNative . TPrim <$> litRep c)
localRepIn _ (RCEmptyCon {}) = RBoxed
localRepIn _ (RCConstCon {}) = RBoxed
localRepIn _ (RCConstPartial {}) = RBoxed

||| A per-pass monotonic counter, `Ref`-keyed by the empty phantom
||| `FreshId`. `Compiler.RC2.Opts.DualABI` and `Compiler.RC2.Opts.MutualLoop` each
||| bracket their own run with `newRef FreshId 0` and pull disambiguating
||| ids from here. Their own `freshName` builders stay per-module -- the
||| naming schemes differ.
export
data FreshId : Type where

export
freshId : {auto r : Ref FreshId Int} -> Core Int
freshId = do i <- get FreshId; put FreshId (i + 1); pure i

||| A single monotonic counter for every `RCLoc`/argument variable id in the
||| whole program (one `toRCDefs` call), so fresh ids never collide and no
||| body scan is needed. Starts at `1` (`newRef VarId 1`): `0` is reserved as
||| `Compiler.RC2.Opts.DeadVars`' "no real variable" marker; see
||| rc2/doc/dead-vars.md.
export
data VarId : Type where

export
freshVarId : {auto v : Ref VarId Int} -> Core LocalId
freshVarId = do i <- get VarId; put VarId (i + 1); pure (MkLocalId i)

||| Plain text (no comment-syntax wrapper of its own -- every call site
||| embeds this in whatever comment marker its own output format
||| needs) naming exactly which `--directive <d>` (CLI) / `%cg rc2 <d>`
||| (source pragma) flags were active for this compile --
||| rc2/doc/directives.md has the full list and what each one does.
||| `Compiler.RC2.RC2`'s `compileExprWhole`/`incCompile` embed this at
||| the very top of both the generated `.c` (via `Compiler.RC2.Emit`'s
||| own `header`, wrapped in a `/* ... */` C comment -- C has no `--`
||| line-comment syntax) and, when `dumprcexpr` is itself one of the
||| active directives, the `.rcexpr` dump (via `Compiler.RC2.Pretty`'s
||| `prettyProgram`, wrapped in a `-- ` line to match
||| `Language.RCExpr.Parser`'s own comment convention -- its
||| `parseProgram` skips a leading line shaped that way, see its own
||| note, so this never needs stripping back off before a `.rcexpr`
||| dump can be re-parsed) -- so a file found later (a bug report, a
||| stale `install/` copy, comparing two runs that disagree) says which
||| optimization stages actually ran, without needing to reproduce the
||| build just to find out.
export
directiveText : List String -> String
directiveText directiveList =
    "rc2 directives: " ++
    (if null directiveList
        then "(none)"
        else showSep " " (map ("--directive " ++) (nub directiveList)))

||| Whether `ci` is one of the four nullary constructors that live as C `NULL`.
export
isNullCon : ConInfo -> Bool
isNullCon ci = ci == NIL || ci == NOTHING || ci == ZERO || ci == UNIT

||| The most fields an `IDRIS2RC2_ConstConstructor<n>` (idris2rc2_datatypes.h) has.
export
maxConstConFields : Nat
maxConstConFields = 20

||| Whether `rep` is a native representation (`RNative`/`RInlineNative`).
export
isNativeRep : Rep -> Bool
isNativeRep RBoxed = False
isNativeRep RBorrowed = False
isNativeRep _ = True

||| Whether `rep` is Boxed.
export
isBoxed : Rep -> Bool
isBoxed RBoxed = True
isBoxed _ = False

||| How C holds a value of `rep`: a borrowed one as a Boxed one, since whose
||| reference it is does not show in the C.
export
heldRep : Rep -> Rep
heldRep RBorrowed = RBoxed
heldRep rep = rep

||| Constructors whose cells are real heap objects with an `args` array.
export
heapCon : ConInfo -> Bool
heapCon DATACON = True
heapCon CONS = True
heapCon JUST = True
heapCon RECORD = True
heapCon _ = False

||| `ret`'s own peeled type -- `CFIORes t`'s payload `t`, or `ret`
||| itself for a non-IO (pure) `%foreign` declaration.
export
peelIORes : CFType -> CFType
peelIORes (CFIORes t) = t
peelIORes t = t

||| The functions to raise, given each candidate's tails (`tbl`): the
||| greatest set in which every tail call (`callee`) lands inside the set,
||| keeping only those that reach a tail `reaching` accepts, directly or
||| through a tail call to one that does. Shared by `ArityRaise` and
||| `ArityRaiseCExp`, which differ only in their tail type.
export covering
raiseFixpoint : (callee : t -> Maybe Name) -> (reaching : t -> Bool) -> SortedMap Name (List t) -> SortedSet Name
raiseFixpoint callee reaching tbl =
    let closed = shrink (SortedSet.fromList (keys tbl))
    in reach closed (SortedSet.fromList (filter (\n => any reaching (tailsOf n)) (Prelude.toList closed)))
  where
    tailsOf : Name -> List t
    tailsOf n = fromMaybe [] (SortedMap.lookup n tbl)

    shrink : SortedSet Name -> SortedSet Name
    shrink s =
        let s' = SortedSet.fromList (filter (\n => all (maybe True (\g => contains g s) . callee) (tailsOf n))
                                            (Prelude.toList s))
        in if length (Prelude.toList s') == length (Prelude.toList s) then s' else shrink s'

    reach : SortedSet Name -> SortedSet Name -> SortedSet Name
    reach closed ps =
        let ps' = SortedSet.fromList (filter (\n => contains n ps || any (maybe False (\g => contains g ps) . callee) (tailsOf n))
                                             (Prelude.toList closed))
        in if length (Prelude.toList ps') == length (Prelude.toList ps) then ps' else reach closed ps'

||| The direct subexpressions of `e`.
export
subs : NamedCExp -> List NamedCExp
subs (NmLet _ _ v b) = [v, b]
subs (NmApp _ f as) = f :: as
subs (NmLam _ _ b) = [b]
subs (NmCon _ _ _ _ as) = as
subs (NmOp _ _ as) = toList as
subs (NmExtPrim _ _ as) = as
subs (NmForce _ _ t) = [t]
subs (NmDelay _ _ t) = [t]
subs (NmConCase _ sc alts def) = sc :: map (\(MkNConAlt _ _ _ _ b) => b) alts ++ maybe [] pure def
subs (NmConstCase _ sc alts def) = sc :: map (\(MkNConstAlt _ b) => b) alts ++ maybe [] pure def
subs _ = []

||| Whether the local `x` is read anywhere in `e`.
export covering
mentions : Name -> NamedCExp -> Bool
mentions x (NmLocal _ y) = x == y
mentions x e = any (mentions x) (subs e)

||| Whether `e` is an atom: a local, a primitive value, or erased --
||| something that is already a value, with no computation of its own.
||| The passes that pass or bind arguments ask this to decide whether a
||| `let` of its own is needed first.
export
atomic : NamedCExp -> Bool
atomic (NmLocal _ _) = True
atomic (NmPrimVal _ _) = True
atomic (NmErased _) = True
atomic _ = False
