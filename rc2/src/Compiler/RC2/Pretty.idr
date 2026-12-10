||| Generates a human-readable, indented dump of the final `RCExp` tree
||| for debugging purposes when the `dumprcexpr` directive is active.
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Compiler.RC2.Pretty

import Compiler.RC2.RCExp
import Compiler.RC2.Types

import Core.CompileExpr
import Core.TT

import Data.DPair
import Data.List1
import Data.SortedSet
import Data.String
import Data.Vect

%default covering

indent : Nat -> String
indent n = pack (replicate (2 * n) ' ')

export
prettyRep : Rep -> String
prettyRep RBoxed = "Boxed"
prettyRep (RNative ty) = "Native " ++ show ty
prettyRep (RInlineNative ty) = "InlineNative " ++ show ty
prettyRep (RRet n layout) =
    "Ret" ++ show n ++ concatMap (\(t, fs) => ":" ++ show t ++ "=" ++ joinBy "," (map (maybe "Boxed" show) (toList fs))) layout

lazyPrefix : Maybe LazyReason -> String
lazyPrefix Nothing = ""
lazyPrefix (Just r) = "~" ++ show r ++ " "

-- A constant hole index prints bare (`fill v1 . 2`), a local as itself
-- (`fill v1 . v7`).
fieldText : RCLocal -> String
fieldText (RCConst (I k)) = show k
fieldText l = show l

||| The ` postDrop= ...` tail of a node line; nothing when the list is empty.
postDropNote : List LocalId -> String
postDropNote [] = ""
postDropNote pd = " postDrop= " ++ show pd

mutual
  prettyExp : Nat -> RCExp -> String
  prettyExp d (RV _ v) = indent d ++ show v ++ "\n"
  prettyExp d (RAppName _ lazy n args) =
      indent d ++ lazyPrefix lazy ++ "call " ++ dumpName n ++ " " ++ show args ++ "\n"
  prettyExp d (RAppNameRep _ n argReps retRep postDrop args) =
      indent d ++ "callRep " ++ dumpName n ++ " "
        ++ show (map prettyRep argReps) ++ " -> " ++ prettyRep retRep
        ++ " postDrop= " ++ show postDrop ++ " " ++ show args ++ "\n"
  prettyExp d (RAppFFIInline _ ccs fargs ret postDrop args) =
      indent d ++ "callFFIInline " ++ show ccs ++ " "
        ++ show fargs ++ " -> " ++ show ret
        ++ " postDrop= " ++ show postDrop ++ " " ++ show args ++ "\n"
  prettyExp d (RUnderApp _ n missing args) =
      indent d ++ "partial " ++ dumpName n ++ " missing= " ++ show missing ++ " " ++ show args ++ "\n"
  prettyExp d (RApp _ lazy c args) =
      indent d ++ lazyPrefix lazy ++ "apply " ++ show c ++ " " ++ show (forget args) ++ "\n"
  prettyExp d (RLet _ var rep value body) =
      indent d ++ "let " ++ show var ++ " : " ++ prettyRep rep ++ " =\n"
      ++ prettyExp (d + 1) value
      ++ prettyExp d body
  prettyExp d (RCon _ n ci tag args reuseFrom) =
      indent d ++ "con " ++ dumpName n ++ " " ++ show ci ++ " tag= " ++ show tag
        ++ " " ++ show args
        ++ maybe "" (\r => " reuse= " ++ show r) reuseFrom ++ "\n"
  prettyExp d (RRetPack _ n tag fields) =
      indent d ++ "retpack " ++ dumpName n ++ " tag= " ++ show tag ++ " " ++ show fields ++ "\n"
  prettyExp d (RStackCon _ n ci tag args) =
      indent d ++ "stackcon " ++ dumpName n ++ " " ++ show ci ++ " tag= " ++ show tag ++ " " ++ show args ++ "\n"
  prettyExp d (ROp _ lazy op args postDrop) =
      indent d ++ lazyPrefix lazy ++ "op " ++ show op ++ " " ++ show (toList args)
        ++ postDropNote postDrop ++ "\n"
  prettyExp d (RExtPrim _ lazy p args postDrop) =
      indent d ++ lazyPrefix lazy ++ "extprim " ++ show p ++ " " ++ show args
        ++ postDropNote postDrop ++ "\n"
  prettyExp d (RStructGet _ structVar (MkStructField sn _ fn _ _) postDrop) =
      indent d ++ "structGet " ++ show structVar ++ " . " ++ fn ++ " ( " ++ sn ++ " )"
        ++ postDropNote postDrop ++ "\n"
  prettyExp d (RStructSet _ structVar (MkStructField sn _ fn _ _) value postDrop) =
      indent d ++ "structSet " ++ show structVar ++ " . " ++ fn ++ " ( " ++ sn ++ " ) = " ++ show value
        ++ postDropNote postDrop ++ "\n"
  prettyExp d (RFill _ cell field value postDrop) =
      indent d ++ "fill " ++ show cell ++ " . " ++ fieldText field ++ " = " ++ show value
        ++ postDropNote postDrop ++ "\n"
  prettyExp d (RCmpCase _ op args postDrop whenTrue whenFalse) =
      indent d ++ "cmp " ++ show op.fst ++ " " ++ show (toList args)
        ++ postDropNote postDrop ++ "\n"
      ++ indent d ++ "then\n" ++ prettyExp (d + 1) whenTrue
      ++ indent d ++ "else\n" ++ prettyExp (d + 1) whenFalse
  prettyExp d (RConCase _ sc alts mDef) =
      indent d ++ "case " ++ show sc ++ " of\n"
      ++ fastConcat (map (prettyConAlt (d + 1)) alts)
      ++ maybe "" (\body => indent (d + 1) ++ "_ ->\n" ++ prettyExp (d + 2) body) mDef
  prettyExp d (RConstCase _ sc alts mDef) =
      indent d ++ "case " ++ show sc ++ " of\n"
      ++ fastConcat (map (prettyConstAlt (d + 1)) alts)
      ++ maybe "" (\body => indent (d + 1) ++ "_ ->\n" ++ prettyExp (d + 2) body) mDef
  prettyExp d (RPrimVal _ c) = indent d ++ dumpConst c ++ "\n"
  prettyExp d (RErased _) = indent d ++ "erased\n"
  prettyExp d (RCrash _ msg) = indent d ++ "crash " ++ show msg ++ "\n"
  prettyExp d (RDup _ v Z body) = indent d ++ "dup " ++ show v ++ "\n" ++ prettyExp d body
  prettyExp d (RDup _ v extra@(S _) body) = indent d ++ "dup " ++ show v ++ " x" ++ show (S extra) ++ "\n" ++ prettyExp d body
  prettyExp d (RDrop _ vs body) = indent d ++ "drop " ++ show vs ++ "\n" ++ prettyExp d body
  prettyExp d (RFree _ v body) = indent d ++ "free " ++ show v ++ "\n" ++ prettyExp d body
  prettyExp d (RReleaseReuse _ v body) = indent d ++ "releaseReuse " ++ show v ++ "\n" ++ prettyExp d body
  prettyExp d (RReuseOffer _ sc dupOnShared dropOnUnique body) =
      indent d ++ "reuseOffer " ++ show sc ++ " dupOnShared= " ++ show dupOnShared
        ++ (if dropOnUnique == [] then "" else " dropOnUnique= " ++ show dropOnUnique) ++ "\n" ++ prettyExp d body
  prettyExp d (RLoop _ loopParams initial prologueDrop body) =
      indent d ++ "loop " ++ show (map (\(i, r) => "\{show i}:\{prettyRep r}") loopParams)
        ++ " initial= " ++ show initial
        ++ (if prologueDrop == [] then "" else " prologueDrop= " ++ show prologueDrop) ++ "\n"
      ++ prettyExp d body
  prettyExp d (RLoopContinue _ args postDrop) =
      indent d ++ "continue loop " ++ show args
        ++ postDropNote postDrop ++ "\n"
  prettyExp d (RMemoize _ n rep body) =
      indent d ++ "memoize " ++ dumpName n ++ " : " ++ prettyRep rep ++ "\n" ++ prettyExp (d + 1) body
  prettyExp d (RDelay _ lr n caps) =
      indent d ++ "delay " ++ show lr ++ " " ++ dumpName n ++ " " ++ show caps ++ "\n"
  prettyExp d (RForce _ lr v postDrop) =
      indent d ++ "force " ++ show lr ++ " " ++ show v
        ++ postDropNote postDrop ++ "\n"
  prettyExp d (RJoin _ label params scope body) =
      indent d ++ "join j" ++ show label ++ " " ++ show (map (\(i, r) => "\{show i}:\{prettyRep r}") params) ++ "\n"
      ++ prettyExp d scope
      ++ indent d ++ "at j" ++ show label ++ " ->\n"
      ++ prettyExp (d + 1) body
  prettyExp d (RJump _ label args) =
      indent d ++ "jump j" ++ show label ++ " " ++ show args ++ "\n"

  ||| A dead field (`deadId`) as `_`.
  showFields : List LocalId -> String
  showFields args = "[" ++ joinBy ", " (map (\i => if isDeadId i then "_" else show i) args) ++ "]"

  prettyConAlt : Nat -> RConAlt -> String
  prettyConAlt d (MkRConAlt n ci tag args body) =
      indent d ++ dumpName n ++ " " ++ show ci ++ " tag= " ++ show tag
        ++ " args= " ++ showFields args ++ " ->\n"
      ++ prettyExp (d + 1) body

  ||| `u:` before the constant of an always-unboxed type (`B8`, `Char`...):
  ||| the typed-constant evidence `RC.typedConstScrutinees` acts on, which
  ||| rcexpr-lint needs to re-derive the same refcount-free locals.
  immediateMark : Constant -> String
  immediateMark c = if maybe False alwaysUnboxed (litRep c) then "u: " else ""

  prettyConstAlt : Nat -> RConstAlt -> String
  prettyConstAlt d (MkRConstAlt cs body) =
      indent d ++ joinBy " | " (map (\c => immediateMark c ++ dumpConst c) (forget cs)) ++ " ->\n" ++ prettyExp (d + 1) body

||| `lazyCAFs`: names of top-level definitions whose *upstream* CExp
||| body was exactly `Delay e` (`Compiler.RC2.RC2.compileExpr`'s own
||| `collectLazyCAFs`, built off `CompileData.namedDefs` -- see that
||| function's own doc comment) -- purely an observational annotation
||| for this dump, not consumed by any other pass or by codegen: by the
||| time a definition reaches `RCDef`, `Compiler.RC2.LazyCaf` has taken
||| such a CAF's `Delay` off and left its memoization to `RMemoize`
||| (doc/lazy-memoization.md), so this is the only point left where
||| "this was a `delay` CAF" can still be printed at all.
prettyDef : SortedSet Name -> Name -> RCDef -> String
prettyDef lazyCAFs n (MkRCFun args retRep isWorker body) =
    "def " ++ dumpName n ++ "  (fun args= " ++ show (map (\(i, r) => "\{show i}:\{prettyRep r}") args)
      ++ " ret= " ++ prettyRep retRep
      ++ (if isWorker then " worker=True" else "")
      ++ (if contains n lazyCAFs then " lazyCAF=True" else "") ++ ")\n"
    ++ prettyExp 1 body ++ "\n"
prettyDef _ n (MkRCCon tag arity nt) =
    "def " ++ dumpName n ++ "  (con tag= " ++ show tag ++ " arity= " ++ show arity
      ++ " newtype= " ++ show nt ++ ")\n\n"
prettyDef _ n (MkRCForeign ccs fargs ret) =
    "def " ++ dumpName n ++ "  (foreign " ++ show ccs ++ " " ++ show fargs
      ++ " -> " ++ show ret ++ ")\n\n"
prettyDef _ n (MkRCError err) =
    "def " ++ dumpName n ++ "  (error)\n" ++ prettyExp 1 err ++ "\n"

||| The whole program's final RCExp, one `def` block per top-level
||| name, in the same order `Compiler.RC2.RC2.toRCDefs` produced them.
||| `lazyCAFs`: see `prettyDef`'s own doc comment.
export
prettyProgram : SortedSet Name -> List (Name, RCDef) -> String
prettyProgram lazyCAFs defs = fastConcat (map (uncurry (prettyDef lazyCAFs)) defs)

-------------------------------------------------------------------------------
-- The named case trees (`dumpnamed`)
-- Upstream's `Show NamedCExp`, with the constants as `dumpConst` prints them.

mutual
  covering
  namedExp : NamedCExp -> String
  namedExp (NmLocal _ x) = "!" ++ show x
  namedExp (NmRef _ x) = show x
  namedExp (NmLam _ x y) = "(%lam " ++ show x ++ " " ++ namedExp y ++ ")"
  namedExp (NmLet _ x y z) = "(%let " ++ show x ++ " " ++ namedExp y ++ " " ++ namedExp z ++ ")"
  namedExp (NmApp _ x xs) = "(" ++ namedExp x ++ " " ++ namedList xs ++ ")"
  namedExp (NmCon _ x ci tag xs) = "(%con " ++ conFlag ci ++ show x ++ " " ++ show tag ++ " " ++ namedList xs ++ ")"
  namedExp (NmOp _ op xs) = "(" ++ show op ++ " " ++ namedList (toList xs) ++ ")"
  namedExp (NmExtPrim _ p xs) = "(%extern " ++ show p ++ " " ++ namedList xs ++ ")"
  namedExp (NmForce _ lr x) = "(%force " ++ show lr ++ " " ++ namedExp x ++ ")"
  namedExp (NmDelay _ lr x) = "(%delay " ++ show lr ++ " " ++ namedExp x ++ ")"
  namedExp (NmConCase _ sc xs def) =
      "(%case " ++ namedExp sc ++ " [" ++ joinBy ", " (map namedConAlt xs) ++ "] " ++ namedDefault def ++ ")"
  namedExp (NmConstCase _ sc xs def) =
      "(%case " ++ namedExp sc ++ " [" ++ joinBy ", " (map namedConstAlt xs) ++ "] " ++ namedDefault def ++ ")"
  namedExp (NmPrimVal _ x) = dumpConst x
  namedExp (NmErased _) = "___"
  namedExp (NmCrash _ x) = "(CRASH " ++ show x ++ ")"

  covering
  namedList : List NamedCExp -> String
  namedList xs = "[" ++ joinBy ", " (map namedExp xs) ++ "]"

  covering
  namedDefault : Maybe NamedCExp -> String
  namedDefault Nothing = "Nothing"
  namedDefault (Just e) = "Just " ++ namedExp e

  covering
  namedConAlt : NamedConAlt -> String
  namedConAlt (MkNConAlt x ci tag args exp) =
      "(%concase " ++ conFlag ci ++ show x ++ " " ++ show tag ++ " " ++ show args ++ " " ++ namedExp exp ++ ")"

  covering
  namedConstAlt : NamedConstAlt -> String
  namedConstAlt (MkNConstAlt x exp) = "(%constcase " ++ dumpConst x ++ " " ++ namedExp exp ++ ")"

  conFlag : ConInfo -> String
  conFlag DATACON = ""
  conFlag f = show f ++ " "

||| One top-level definition as `dumpnamed` prints it (upstream's `Show NamedDef`).
export covering
namedDef : NamedDef -> String
namedDef (MkNmFun args exp) = show args ++ ": " ++ namedExp exp
namedDef d = show d

export covering
dumpNamedExp : NamedCExp -> String
dumpNamedExp = namedExp
