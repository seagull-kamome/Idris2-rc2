||| C-rendering primitives used by Compiler.RC2.Emit's own RCExp -> C
||| engine (split out of that module for size): name mangling and
||| literal/primop-to-C-text rendering, the module-state Ref tags
||| (ArgCounter/OutfileText/RepMap/etc.) and their small accessor
||| helpers, Boxed/native value-to-C-expression rendering
||| (rcVarToBoxedC/rcVarToNativeC), closure-building (makeClosure and
||| friends), case-alternative condition/chain rendering
||| (conAltCondExpr/emitAltChain), and the %foreign CFType<->C type
||| mapping (cTypeOfCFType/extractValue/packCFType/collectStructDefs).
||| Nothing in this module ever calls back into Compiler.RC2.Emit --
||| the dependency is one-directional, which is exactly what made this
||| split possible without a mutual-module cycle.
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Compiler.RC2.Emit.Util

import Compiler.RC2.ConstFold
import Compiler.RC2.RCExp
import Compiler.RC2.Types
import Compiler.RC2.Util

import Compiler.CompileExpr


import Idris.Syntax

import Libraries.Data.DList
import Data.List1
import Data.SortedMap
import Data.String
import Data.Vect

import Protocol.Hex



%default total

-- Name mangling (matches Compiler.RC2.RC2's original scheme, kept for
-- generated-symbol stability)

export
cCleanString : String -> String
cCleanString cs = showcCleanString (unpack cs) ""
  where
    showcCleanString : List Char -> String -> String
    showcCleanString [] = id
    showcCleanString (c ::cs) = (showcCleanStringChar c) . showcCleanString cs
      where
        showcCleanStringChar : Char -> String -> String
        showcCleanStringChar ' ' = ("_" ++)
        showcCleanStringChar '!' = ("_bang" ++)
        showcCleanStringChar '"' = ("_quotation" ++)
        showcCleanStringChar '#' = ("_number" ++)
        showcCleanStringChar '$' = ("_dollar" ++)
        showcCleanStringChar '%' = ("_percent" ++)
        showcCleanStringChar '&' = ("_and" ++)
        showcCleanStringChar '\'' = ("_tick" ++)
        showcCleanStringChar '(' = ("_parenOpen" ++)
        showcCleanStringChar ')' = ("_parenClose" ++)
        showcCleanStringChar '*' = ("_star" ++)
        showcCleanStringChar '+' = ("_plus" ++)
        showcCleanStringChar ',' = ("_comma" ++)
        showcCleanStringChar '-' = ("__" ++)
        showcCleanStringChar '.' = ("_dot" ++)
        showcCleanStringChar '/' = ("_slash" ++)
        showcCleanStringChar ':' = ("_colon" ++)
        showcCleanStringChar ';' = ("_semicolon" ++)
        showcCleanStringChar '<' = ("_lt" ++)
        showcCleanStringChar '=' = ("_eq" ++)
        showcCleanStringChar '>' = ("_gt" ++)
        showcCleanStringChar '?' = ("_question" ++)
        showcCleanStringChar '@' = ("_at" ++)
        showcCleanStringChar '[' = ("_bracketOpen" ++)
        showcCleanStringChar '\\' = ("_backslash" ++)
        showcCleanStringChar ']' = ("_bracketClose" ++)
        showcCleanStringChar '^' = ("_hat" ++)
        showcCleanStringChar '_' = ("_" ++)
        showcCleanStringChar '`' = ("_backquote" ++)
        showcCleanStringChar '{' = ("_braceOpen" ++)
        showcCleanStringChar '|' = ("_or" ++)
        showcCleanStringChar '}' = ("_braceClose" ++)
        showcCleanStringChar '~' = ("_tilde" ++)
        showcCleanStringChar c
           = if c < chr 32 || c > chr 126
                then (("u" ++ leftPad '0' 4 (asHex (cast c))) ++)
                else strCons c

||| Idris `Name` -> C identifier mangling. `export`ed for
||| `Compiler.RC2.DualABI`'s own reuse (Stage 4's own worker naming
||| embeds the *original* function's own mangled name -- see
||| `DualABI.idr`'s own `freshName` doc comment -- so a worker's own C
||| name is legible on sight instead of an opaque counter).
export
cName : Name -> String
cName (NS ns n) = cCleanString (showNSWithSep "_" ns) ++ "_" ++ cName n
cName (UN n) = cUserName n
  where
    cUserName : UserName -> String
    cUserName (Basic n) = cCleanString n
    cUserName (Field n) = "rec__" ++ cCleanString n
    cUserName Underscore = cCleanString "_"
cName (MN n i) = cCleanString n ++ "_" ++ cCleanString (show i)
cName (PV n d) = "pat__" ++ cName n
cName (DN _ n) = cName n
cName (Nested i n) = "n__" ++ cCleanString (show i) ++ "_" ++ cName n
cName (CaseBlock x y) = "case__" ++ cCleanString (show x) ++ "_" ++ cCleanString (show y)
cName (WithBlock x y) = "with__" ++ cCleanString (show x) ++ "_" ++ cCleanString (show y)
cName (Resolved i) = "fn__" ++ cCleanString (show i)

||| The C function a module defining `main` gets for running it, which the
||| `main()` written at the link of an incremental build calls.
export
entryHelperName : Name -> String
entryHelperName n = "idris2rc2_entry_" ++ cName n

||| Fails unless `IDRIS2RC2_Constructor`'s 16-bit fields can hold the
||| constructor's field count and tag (`rc2/doc/constructor-layout.md`).
export
checkConLayout : Name -> (arity : Nat) -> (tag : Maybe Int) -> Core ()
checkConLayout n arity tag =
    when (arity > 65535 || maybe False (\t => t < 0 || t > 32767) tag) $
        throw $ InternalError "[rc2] constructor \{show n}: \{show arity} fields, tag \{show tag} exceed IDRIS2RC2_Constructor's 16-bit arity/tag"

||| A C expression for `c`'s codepoint: a quoted char literal for
||| printable/alphanumeric chars (Idris's own `show` conveniently doubles
||| as valid C syntax for those), or a bare decimal codepoint otherwise.
||| Must NOT go through an intermediate `(char)` cast -- `char` is a
||| *signed* 8-bit type on most platforms, so for any codepoint above 127
||| (e.g. '\x9f' = 159) that cast reinterprets it as negative before it
||| gets used/widened again at the call site, corrupting the value.
export
escapeChar : Char -> String
escapeChar c = if isAlphaNum c || isNL c
                  then show c
                  else show (ord c)

export
cStringQuoted : String -> String
cStringQuoted cs = strCons '"' (showCString (unpack cs) "\"")
  where
    -- C11 6.4.3 forbids universal character names for characters
    -- below U+00A0 other than $, @ and `, so DEL and the C1 controls
    -- need ordinary \x escapes. U+0080..U+009F must keep their UTF-8
    -- encoding (C2 80..C2 9F), not the raw codepoint byte, or the
    -- runtime would see invalid UTF-8.
    hexEscape : Char -> String -> String
    hexEscape c = (("\\x" ++ leftPad '0' 2 (asHex (cast c))) ++ "\"\"" ++)

    showCChar : Char -> String -> String
    showCChar '\\' = ("\\\\" ++)
    showCChar c
       = if c < chr 32
            then hexEscape c
            else if c < chr 127 then strCons c
            else if c < chr 160
                    then if c < chr 128 then hexEscape c
                                        else (("\\xc2" ++) . hexEscape c)
            else if c < chr 65536 then (("\\u" ++ leftPad '0' 4 (asHex (cast c))) ++ "\"\"" ++)
            else (("\\U" ++ leftPad '0' 8 (asHex (cast c))) ++ "\"\"" ++)

    showCString : List Char -> String -> String
    showCString [] = id
    showCString ('"'::cs) = ("\\\"" ++) . showCString cs
    showCString (c ::cs) = (showCChar c) . showCString cs

||| The C expression of an `RCrash`: prints `msg` and exits, never yielding
||| the `value` after it, which is only there for the sink's type.
export
crashExpr : String -> String -> String
crashExpr msg value = "(idris2rc2_crashC(" ++ cStringQuoted msg ++ "), " ++ value ++ ")"

export
showIntMin : Int -> String
showIntMin x = if x == -9223372036854775808
    then "INT64_MIN"
    else "INT64_C("++ show x ++")"

export
showInt64Min : Int64 -> String
showInt64Min x = if x == -9223372036854775808
    then "INT64_MIN"
    else "INT64_C("++ show x ++")"

export
cPrimType : PrimType -> String
cPrimType IntType = "Int64"
cPrimType Int8Type = "Int8"
cPrimType Int16Type = "Int16"
cPrimType Int32Type = "Int32"
cPrimType Int64Type = "Int64"
cPrimType IntegerType = "Integer"
cPrimType Bits8Type = "Bits8"
cPrimType Bits16Type = "Bits16"
cPrimType Bits32Type = "Bits32"
cPrimType Bits64Type = "Bits64"
cPrimType StringType = "string"
cPrimType CharType = "Char"
cPrimType DoubleType = "Double"
cPrimType WorldType = "void"

export
cOp : {0 arity : Nat} -> PrimFn arity -> Vect arity String -> String
cOp (Neg ty)      [x]       = "idris2rc2_negate_"  ++  cPrimType ty ++ "(" ++ x ++ ")"
cOp StrLength     [x]       = "idris2rc2_strLength(" ++ x ++ ")"
cOp StrHead       [x]       = "idris2rc2_strHead(" ++ x ++ ")"
cOp StrTail       [x]       = "idris2rc2_strTail(" ++ x ++ ")"
cOp StrReverse    [x]       = "idris2rc2_strReverse(" ++ x ++ ")"
cOp (Cast i o)    [x]       = "idris2rc2_cast_" ++ (cPrimType i) ++ "_to_" ++ (cPrimType o) ++ "(" ++ x ++ ")"
cOp DoubleExp     [x]       = "idris2rc2_mkDouble(exp(idris2rc2_to_double(" ++ x ++ ")))"
cOp DoubleLog     [x]       = "idris2rc2_mkDouble(log(idris2rc2_to_double(" ++ x ++ ")))"
cOp DoublePow     [x, y]    = "idris2rc2_mkDouble(pow(idris2rc2_to_double(" ++ x ++ "), idris2rc2_to_double(" ++ y ++ ")))"
cOp DoubleSin     [x]       = "idris2rc2_mkDouble(sin(idris2rc2_to_double(" ++ x ++ ")))"
cOp DoubleCos     [x]       = "idris2rc2_mkDouble(cos(idris2rc2_to_double(" ++ x ++ ")))"
cOp DoubleTan     [x]       = "idris2rc2_mkDouble(tan(idris2rc2_to_double(" ++ x ++ ")))"
cOp DoubleASin    [x]       = "idris2rc2_mkDouble(asin(idris2rc2_to_double(" ++ x ++ ")))"
cOp DoubleACos    [x]       = "idris2rc2_mkDouble(acos(idris2rc2_to_double(" ++ x ++ ")))"
cOp DoubleATan    [x]       = "idris2rc2_mkDouble(atan(idris2rc2_to_double(" ++ x ++ ")))"
cOp DoubleSqrt    [x]       = "idris2rc2_mkDouble(sqrt(idris2rc2_to_double(" ++ x ++ ")))"
cOp DoubleFloor   [x]       = "idris2rc2_mkDouble(floor(idris2rc2_to_double(" ++ x ++ ")))"
cOp DoubleCeiling [x]       = "idris2rc2_mkDouble(ceil(idris2rc2_to_double(" ++ x ++ ")))"
cOp (Add ty)      [x, y]    = "idris2rc2_add_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (Sub ty)      [x, y]    = "idris2rc2_sub_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (Mul ty)      [x, y]    = "idris2rc2_mul_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (Div ty)      [x, y]    = "idris2rc2_div_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (Mod ty)      [x, y]    = "idris2rc2_mod_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (ShiftL ty)   [x, y]    = "idris2rc2_shiftl_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (ShiftR ty)   [x, y]    = "idris2rc2_shiftr_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (BAnd ty)     [x, y]    = "idris2rc2_and_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (BOr ty)      [x, y]    = "idris2rc2_or_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (BXOr ty)     [x, y]    = "idris2rc2_xor_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (LT ty)       [x, y]    = "idris2rc2_lt_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (GT ty)       [x, y]    = "idris2rc2_gt_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (EQ ty)       [x, y]    = "idris2rc2_eq_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (LTE ty)      [x, y]    = "idris2rc2_lte_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp (GTE ty)      [x, y]    = "idris2rc2_gte_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
cOp StrIndex      [x, i]    = "idris2rc2_strIndex(" ++ x ++ ", " ++ i ++ ")"
cOp StrCons       [x, y]    = "idris2rc2_strCons(" ++ x ++ ", " ++ y ++ ")"
cOp StrAppend     [x, y]    = "idris2rc2_strAppend(" ++ x ++ ", " ++ y ++ ")"
cOp StrSubstr     [x, y, z] = "idris2rc2_strSubstr(" ++ x ++ ", " ++ y  ++ ", " ++ z ++ ")"
cOp BelieveMe     [_, _, x] = "idris2rc2_dup(" ++ x ++ ")"
cOp Crash         [_, msg]  = "idris2rc2_crash(" ++ msg ++ ");"
cOp fn args = show fn ++ "(" ++ (showSep ", " $ toList args) ++ ")"

||| `True` for the Boxed `PrimFn`s whose runtime primitive
||| (`idris2rc2_numeric.h`, `idris2rc2_strings.c`) consumes all its operands
||| (the numeric ones reuse a unique one's storage; every one drops the rest);
||| `Emit`'s `ROp` case then skips its own post-call
||| drops. See `rc2/doc/rop-reuse.md` "Which ops count as consuming".
||| `IntType` must be listed wherever `Int64Type` is (same C primitive):
||| missing either one double-drops.
export
isReuseConsumingOp : PrimFn arity -> Bool
isReuseConsumingOp (Add IntegerType)  = True
isReuseConsumingOp (Sub IntegerType)  = True
isReuseConsumingOp (Mul IntegerType)  = True
isReuseConsumingOp (Mod IntegerType)  = True
isReuseConsumingOp (Neg IntegerType)  = True
isReuseConsumingOp (BAnd IntegerType) = True
isReuseConsumingOp (BOr IntegerType)  = True
isReuseConsumingOp (BXOr IntegerType) = True
isReuseConsumingOp (ShiftL IntegerType) = True
isReuseConsumingOp (ShiftR IntegerType) = True
isReuseConsumingOp (Add Int64Type)    = True
isReuseConsumingOp (Sub Int64Type)    = True
isReuseConsumingOp (Mul Int64Type)    = True
isReuseConsumingOp (Div Int64Type)    = True
isReuseConsumingOp (Mod Int64Type)    = True
isReuseConsumingOp (Neg Int64Type)    = True
isReuseConsumingOp (BAnd Int64Type)   = True
isReuseConsumingOp (BOr Int64Type)    = True
isReuseConsumingOp (BXOr Int64Type)   = True
isReuseConsumingOp (ShiftL Int64Type) = True
isReuseConsumingOp (ShiftR Int64Type) = True
isReuseConsumingOp (Add IntType)    = True
isReuseConsumingOp (Sub IntType)    = True
isReuseConsumingOp (Mul IntType)    = True
isReuseConsumingOp (Div IntType)    = True
isReuseConsumingOp (Mod IntType)    = True
isReuseConsumingOp (Neg IntType)    = True
isReuseConsumingOp (BAnd IntType)   = True
isReuseConsumingOp (BOr IntType)    = True
isReuseConsumingOp (BXOr IntType)   = True
isReuseConsumingOp (ShiftL IntType) = True
isReuseConsumingOp (ShiftR IntType) = True
isReuseConsumingOp (Add Bits64Type)    = True
isReuseConsumingOp (Sub Bits64Type)    = True
isReuseConsumingOp (Mul Bits64Type)    = True
isReuseConsumingOp (Div Bits64Type)    = True
isReuseConsumingOp (Mod Bits64Type)    = True
isReuseConsumingOp (BAnd Bits64Type)   = True
isReuseConsumingOp (BOr Bits64Type)    = True
isReuseConsumingOp (BXOr Bits64Type)   = True
isReuseConsumingOp (ShiftL Bits64Type) = True
isReuseConsumingOp (ShiftR Bits64Type) = True
isReuseConsumingOp (Add DoubleType) = True
isReuseConsumingOp (Sub DoubleType) = True
isReuseConsumingOp (Mul DoubleType) = True
isReuseConsumingOp (Div DoubleType) = True
isReuseConsumingOp (Neg DoubleType) = True
isReuseConsumingOp StrTail     = True
isReuseConsumingOp StrReverse  = True
isReuseConsumingOp StrIndex    = True
isReuseConsumingOp StrCons     = True
isReuseConsumingOp StrAppend   = True
isReuseConsumingOp StrSubstr   = True
isReuseConsumingOp _ = False

||| The C variable of the variable numbered `i`.
export
idName : LocalId -> String
idName i = "var_" ++ show i.num

export
varName : RCLocal -> String
varName (RCLoc i) = idName i
varName (RCNull)  = "NULL"
varName RCErased = "NULL"
varName RCWorld = "NULL"
-- Unreachable in practice: repOfLocal/inlineExprFor always intercept an
-- RCConst before anything falls back to reading its "variable name" (it
-- never had one -- see RCExp.idr's module note). Kept total regardless.
varName (RCConst _) = "/* [rc2] unreachable RCConst varName */"
-- Unlike RCConst, this *is* the real rendering path (not just a
-- defensive fallback): a nullary constructor's value is already
-- Value*-shaped, not a native scalar that would need boxing via
-- nativeMk, so it needs no RNative/InlineMap detour -- just a bare
-- tagged-pointer constant expression, exactly like RCNull's "NULL"
-- above. Reuses idris2rc2_mkBits32 as-is (identical bit pattern to a
-- dedicated constructor-tag encoding, and every constructor tag fits
-- comfortably in 32 bits) rather than adding a new runtime function.
varName (RCEmptyCon _ _ tag) = "idris2rc2_mkBits32(\{show tag})"
-- Unreachable in practice, same reasoning as RCConst above:
-- repOfLocal/inlineExprFor always intercept a RCConstCon first.
varName (RCConstCon {}) = "/* [rc2] unreachable RCConstCon varName */"
-- Unreachable in practice, same reasoning as RCConstCon above:
-- repOfLocal/inlineExprFor always intercept a RCConstPartial first.
varName (RCConstPartial {}) = "/* [rc2] unreachable RCConstPartial varName */"

------------------------------------------------------------------------
-- Native (unboxed) codegen, driven by Compiler.RC2.Types' Rep inference.

export
nativeCType : PrimType -> String
nativeCType IntType = "int64_t"
nativeCType Int8Type = "int8_t"
nativeCType Int16Type = "int16_t"
nativeCType Int32Type = "int32_t"
nativeCType Int64Type = "int64_t"
nativeCType Bits8Type = "uint8_t"
nativeCType Bits16Type = "uint16_t"
nativeCType Bits32Type = "uint32_t"
nativeCType Bits64Type = "uint64_t"
nativeCType DoubleType = "double"
nativeCType CharType = "uint32_t"
nativeCType _ = "void*" -- unreachable: Types.nativeEligible excludes these

||| The C type of a struct-return value of `n` fields
||| (`doc/struct-return.md`).
export
retCType : Nat -> String
retCType n = "IDRIS2RC2_Ret" ++ show n

||| The member of an `IDRIS2RC2_RetField` a native field of type `ty` is
||| kept in (`doc/struct-return.md`), and that member's C type: every
||| integer type widens to `int64_t`.
export
retMember : PrimType -> String
retMember DoubleType = "d"
retMember _ = "i"

export
retMemberCType : PrimType -> String
retMemberCType DoubleType = "double"
retMemberCType _ = "int64_t"

export
nativeMk : PrimType -> String -> String
nativeMk IntType x = "idris2rc2_mkInt64(" ++ x ++ ")"
nativeMk Int8Type x = "idris2rc2_mkInt8(" ++ x ++ ")"
nativeMk Int16Type x = "idris2rc2_mkInt16(" ++ x ++ ")"
nativeMk Int32Type x = "idris2rc2_mkInt32(" ++ x ++ ")"
nativeMk Int64Type x = "idris2rc2_mkInt64(" ++ x ++ ")"
nativeMk Bits8Type x = "idris2rc2_mkBits8(" ++ x ++ ")"
nativeMk Bits16Type x = "idris2rc2_mkBits16(" ++ x ++ ")"
nativeMk Bits32Type x = "idris2rc2_mkBits32(" ++ x ++ ")"
nativeMk Bits64Type x = "idris2rc2_mkBits64(" ++ x ++ ")"
nativeMk DoubleType x = "idris2rc2_mkDouble(" ++ x ++ ")"
nativeMk CharType x = "idris2rc2_mkChar(" ++ x ++ ")"
nativeMk _ x = x -- unreachable

export
nativeUnbox : PrimType -> String -> String
nativeUnbox IntType x = "idris2rc2_to_i64(" ++ x ++ ")"
nativeUnbox Int8Type x = "idris2rc2_to_i8(" ++ x ++ ")"
nativeUnbox Int16Type x = "idris2rc2_to_i16(" ++ x ++ ")"
nativeUnbox Int32Type x = "idris2rc2_to_i32(" ++ x ++ ")"
nativeUnbox Int64Type x = "idris2rc2_to_i64(" ++ x ++ ")"
nativeUnbox Bits8Type x = "idris2rc2_to_u8(" ++ x ++ ")"
nativeUnbox Bits16Type x = "idris2rc2_to_u16(" ++ x ++ ")"
nativeUnbox Bits32Type x = "idris2rc2_to_u32(" ++ x ++ ")"
nativeUnbox Bits64Type x = "idris2rc2_to_u64(" ++ x ++ ")"
nativeUnbox DoubleType x = "idris2rc2_to_double(" ++ x ++ ")"
nativeUnbox CharType x = "idris2rc2_to_char(" ++ x ++ ")"
nativeUnbox _ x = x -- unreachable

||| `nativeCType` over `NativeTy`: a pointer is an `IDRIS2RC2_Raw *`.
export
tyCType : NativeTy -> String
tyCType (TPrim WorldType) = "IDRIS2RC2_World *"
tyCType (TPrim ty) = nativeCType ty
tyCType TPtr = "IDRIS2RC2_Raw *"
tyCType TErased = "IDRIS2RC2_Erased *"

||| `nativeMk` over `NativeTy`.
export
tyMk : NativeTy -> String -> String
tyMk (TPrim WorldType) _ = "((IDRIS2RC2_Value *)NULL)"
tyMk (TPrim ty) x = nativeMk ty x
tyMk TPtr x = "idris2rc2_mkPtr(" ++ x ++ ")"
tyMk TErased _ = "((IDRIS2RC2_Value *)NULL)"

||| The C `NULL` of a native type: a typed null pointer for the pointer-like
||| types, `0` for a scalar. What a constant `[__]`, `[erased]` or `[world]`
||| reads as where a native `ty` is wanted.
export
nullOfTy : NativeTy -> String
nullOfTy TPtr = "((IDRIS2RC2_Raw *)NULL)"
nullOfTy TErased = "((IDRIS2RC2_Erased *)NULL)"
nullOfTy (TPrim WorldType) = "((IDRIS2RC2_World *)NULL)"
nullOfTy _ = "0"

||| `nativeUnbox` over `NativeTy`.
export
tyUnbox : NativeTy -> String -> String
tyUnbox (TPrim WorldType) _ = "((IDRIS2RC2_World *)NULL)"
tyUnbox (TPrim ty) x = nativeUnbox ty x
tyUnbox TPtr x = "idris2rc2_toPtr(" ++ x ++ ")"
tyUnbox TErased _ = "((IDRIS2RC2_Erased *)NULL)"

export
isSigned : PrimType -> Bool
isSigned IntType = True
isSigned Int8Type = True
isSigned Int16Type = True
isSigned Int32Type = True
isSigned Int64Type = True
isSigned _ = False

-- Bit width suffix for the idris2rc2_ediv_iN/idris2rc2_emod_iN family
-- (signed Euclidean division/modulo), shared by nativeOpExpr's Div and
-- Mod cases below.
export
intBits : PrimType -> String
intBits IntType = "64"; intBits Int8Type = "8"; intBits Int16Type = "16"
intBits Int32Type = "32"; intBits Int64Type = "64"; intBits _ = "64"

-- `+ - *` and unary minus on the fixed-width integer types are computed in
-- `uint64_t`, where overflow wraps, and truncated back to the type's C type.
-- Signed overflow in C is undefined, and an operand narrower than `int` is
-- promoted first, so the plain operator neither wraps at the type's width nor
-- is defined for every input.
fixedWidthInt : PrimType -> Bool
fixedWidthInt IntType = True
fixedWidthInt Int8Type = True
fixedWidthInt Int16Type = True
fixedWidthInt Int32Type = True
fixedWidthInt Int64Type = True
fixedWidthInt Bits8Type = True
fixedWidthInt Bits16Type = True
fixedWidthInt Bits32Type = True
fixedWidthInt Bits64Type = True
fixedWidthInt _ = False

wrappingOp : PrimType -> String -> String -> String -> String
wrappingOp ty op x y =
    if fixedWidthInt ty
       then "((" ++ nativeCType ty ++ ")((uint64_t)(" ++ x ++ ") " ++ op ++ " (uint64_t)(" ++ y ++ ")))"
       else "(" ++ x ++ " " ++ op ++ " " ++ y ++ ")"

export
nativeOpExpr : {0 arity : Nat} -> PrimFn arity -> Vect arity String -> String
nativeOpExpr (Add ty)    [x, y] = wrappingOp ty "+" x y
nativeOpExpr (Sub ty)    [x, y] = wrappingOp ty "-" x y
nativeOpExpr (Mul ty)    [x, y] = wrappingOp ty "*" x y
nativeOpExpr (Div ty)    [x, y] =
    if isSigned ty then "idris2rc2_ediv_i" ++ intBits ty ++ "(" ++ x ++ ", " ++ y ++ ")"
                   else "(" ++ x ++ " / " ++ y ++ ")"
nativeOpExpr (Mod ty)    [x, y] =
    if isSigned ty then "idris2rc2_emod_i" ++ intBits ty ++ "(" ++ x ++ ", " ++ y ++ ")"
                   else "(" ++ x ++ " % " ++ y ++ ")"
nativeOpExpr (Neg ty)    [x]    = if fixedWidthInt ty then wrappingOp ty "-" "0" x else "(-(" ++ x ++ "))"
-- Not C's `<<`/`>>`: a count of the width or more is undefined there
-- (idris2rc2_numeric.h's shift helpers).
nativeOpExpr (ShiftL ty) [x, y] = "idris2rc2_shl_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
nativeOpExpr (ShiftR ty) [x, y] = "idris2rc2_shr_" ++ cPrimType ty ++ "(" ++ x ++ ", " ++ y ++ ")"
nativeOpExpr (BAnd ty)   [x, y] = "(" ++ x ++ " & " ++ y ++ ")"
nativeOpExpr (BOr ty)    [x, y] = "(" ++ x ++ " | " ++ y ++ ")"
nativeOpExpr (BXOr ty)   [x, y] = "(" ++ x ++ " ^ " ++ y ++ ")"
-- A bare C cast to uint32_t would just reinterpret whatever bits
-- survive truncation as a codepoint; Char casts need the same
-- Unicode-scalar-range validation Compiler.RC2.Types.cfTypeNative's
-- own doc comment and support/rc2/numeric.h's boxed
-- idris2rc2_cast_*_to_Char already give the Boxed path, or this native
-- path (reachable whenever every operand of the cast chain is itself
-- native-eligible, e.g. two Int32/Bits32 literals) would silently
-- disagree with it for the exact same source expression.
nativeOpExpr (Cast DoubleType CharType) [x] = "idris2rc2_charFromCodepoint((int64_t)idris2rc2_double_to_wrapped(" ++ x ++ "))"
nativeOpExpr (Cast i CharType) [x] = "idris2rc2_charFromCodepoint((int64_t)(" ++ x ++ "))"
-- A Double out of the target type's range is undefined in C: see
-- `idris2rc2_double_to_wrapped` in idris2rc2_numeric.h.
nativeOpExpr (Cast DoubleType o) [x] =
    if fixedWidthInt o then "((" ++ nativeCType o ++ ")idris2rc2_double_to_wrapped(" ++ x ++ "))"
                       else "((" ++ nativeCType o ++ ")(" ++ x ++ "))"
nativeOpExpr (Cast i o)  [x]    = "((" ++ nativeCType o ++ ")(" ++ x ++ "))"
nativeOpExpr DoubleExp     [x] = "exp(" ++ x ++ ")"
nativeOpExpr DoubleLog     [x] = "log(" ++ x ++ ")"
nativeOpExpr DoublePow  [x, y] = "pow(" ++ x ++ ", " ++ y ++ ")"
nativeOpExpr DoubleSin     [x] = "sin(" ++ x ++ ")"
nativeOpExpr DoubleCos     [x] = "cos(" ++ x ++ ")"
nativeOpExpr DoubleTan     [x] = "tan(" ++ x ++ ")"
nativeOpExpr DoubleASin    [x] = "asin(" ++ x ++ ")"
nativeOpExpr DoubleACos    [x] = "acos(" ++ x ++ ")"
nativeOpExpr DoubleATan    [x] = "atan(" ++ x ++ ")"
nativeOpExpr DoubleSqrt    [x] = "sqrt(" ++ x ++ ")"
nativeOpExpr DoubleFloor   [x] = "floor(" ++ x ++ ")"
nativeOpExpr DoubleCeiling [x] = "ceil(" ++ x ++ ")"
nativeOpExpr fn args = "0 /* [rc2] unreachable native op " ++ show fn ++ " */"

||| The raw C boolean expression for a fused comparison (RCmpCase) --
||| `x`/`y` are already-native-or-unboxed operand expressions (see
||| `rcVarToNativeC`), same convention as `nativeOpExpr`. Unlike `cOp`'s
||| own LT/GT/EQ/LTE/GTE handling (which calls a runtime function
||| returning a freshly boxed Bool), this never allocates -- it's only
||| ever used as the condition of an `if` (or the initialiser of an `int`)
||| by `emitRC`'s own RCmpCase case, the comparison's result never becomes
||| a value at all. No outer parentheses: `if ((a == b))` is a clang
||| `-Wparentheses-equality` error under `-Werror`. So it is a bare
||| expression: not for embedding in a larger one.
export
nativeCmpExpr : PrimFn 2 -> Vect 2 String -> String
nativeCmpExpr (LT ty)  [x, y] = x ++ " < "  ++ y
nativeCmpExpr (GT ty)  [x, y] = x ++ " > "  ++ y
nativeCmpExpr (EQ ty)  [x, y] = x ++ " == " ++ y
nativeCmpExpr (LTE ty) [x, y] = x ++ " <= " ++ y
nativeCmpExpr (GTE ty) [x, y] = x ++ " >= " ++ y
nativeCmpExpr fn _ = "0 /* [rc2] unreachable native comparison " ++ show fn ++ " */"


||| The raw C `int` condition for a fused comparison over Boxed operands
||| (`Integer`/`String`, `Types.boxedCmpEligible`): the same
||| `idris2rc2_<op>_<ty>` helper `cOp` names, minus the `mkBool` wrapper
||| (`idris2rc2_<op>_<ty>_raw`, support/rc2/idris2rc2_numeric.h). `x`/`y`
||| are Boxed operand expressions (`boxOpArg`).
export
boxedCmpExpr : PrimFn 2 -> Vect 2 String -> String
boxedCmpExpr (LT ty)  [x, y] = "idris2rc2_lt_"  ++ cPrimType ty ++ "_raw(" ++ x ++ ", " ++ y ++ ")"
boxedCmpExpr (GT ty)  [x, y] = "idris2rc2_gt_"  ++ cPrimType ty ++ "_raw(" ++ x ++ ", " ++ y ++ ")"
boxedCmpExpr (EQ ty)  [x, y] = "idris2rc2_eq_"  ++ cPrimType ty ++ "_raw(" ++ x ++ ", " ++ y ++ ")"
boxedCmpExpr (LTE ty) [x, y] = "idris2rc2_lte_" ++ cPrimType ty ++ "_raw(" ++ x ++ ", " ++ y ++ ")"
boxedCmpExpr (GTE ty) [x, y] = "idris2rc2_gte_" ++ cPrimType ty ++ "_raw(" ++ x ++ ", " ++ y ++ ")"
boxedCmpExpr fn _ = "0 /* [rc2] unreachable boxed comparison " ++ show fn ++ " */"

||| A `Double` as a C literal, the same whichever backend built rc2: `show`
||| gives the shortest digits on both, but Chez writes `4.611686018427388e18`
||| where rc2 writes `4611686018427388000.0`. The digits and the power of ten
||| are written again as `d.ddde<n>`; what is not a plain number is left to
||| `show` (rc2/doc/self-hosting.md, the fixed point).
export
cDouble : Double -> String
cDouble x =
    let s = show x
        (neg, body) = case unpack s of
                           ('-' :: cs) => (True, cs)
                           cs => (False, cs)
        (mant, ex) = break (\c => c == 'e' || c == 'E') body
        (ip, fp) = break (== '.') mant
        frac = drop 1 fp
        expn : Maybe Integer
        expn = case ex of
                    [] => Just 0
                    (_ :: '+' :: ds) => parseInteger (pack ds)
                    (_ :: ds) => parseInteger (pack ds)
        digits = ip ++ frac
        lead = length (takeWhile (== '0') digits)
        sig = reverse (dropWhile (== '0') (reverse (drop lead digits)))
    in if not (all isDigit digits) || null digits then s
       else case (expn, sig) of
            (Nothing, _) => s
            (_, []) => (if neg then "-" else "") ++ "0.0"
            (Just e, d :: ds) =>
                -- the point sits after `ip`; the first significant digit is
                -- at `lead`, so it is worth 10^(len ip - lead - 1 + e)
                let pow = e + cast (length ip) - cast lead - 1
                in (if neg then "-" else "") ++ pack [d] ++ "." ++ (if null ds then "0" else pack ds)
                     ++ "e" ++ show pow

export
nativeLitExpr : Constant -> String
nativeLitExpr (I x) = showIntMin x
nativeLitExpr (I8 x) = "INT8_C(\{show x})"
nativeLitExpr (I16 x) = "INT16_C(\{show x})"
nativeLitExpr (I32 x) = "INT32_C(\{show x})"
nativeLitExpr (I64 x) = showInt64Min x
nativeLitExpr (B8 x) = "UINT8_C(\{show x})"
nativeLitExpr (B16 x) = "UINT16_C(\{show x})"
nativeLitExpr (B32 x) = "UINT32_C(\{show x})"
nativeLitExpr (B64 x) = "UINT64_C(\{show x})"
nativeLitExpr (Db x) = cDouble x
nativeLitExpr (Ch x) = "((uint32_t)" ++ escapeChar x ++ ")"
nativeLitExpr _ = "0 /* [rc2] unreachable native literal */"

export
data ArgCounter : Type where
export
data FunctionDefinitions : Type where
export
data IndentLevel : Type where
export
data HeaderFiles : Type where
export
data ForeignLibs : Type where
-- Raw C text from `%cg rc2 extraRuntime=<path>`/`inlineRuntime=<code>`
-- (Compiler.RC2.RC2's own `compileExpr`), spliced verbatim by `header`
-- right after the `#include`s and before any generated definition --
-- see rc2/doc/directives.md for the design.
export
data InjectedRuntime : Type where
-- A stack (innermost first) of every `RLoop` currently being emitted --
-- `(label, params)` per entry. See rc2/doc/loop-conversion.md's
-- "Multiple loops per function" for why a stack, not a single slot.
export
data LoopParams : Type where
-- Each `RJoin` being emitted: its label -> the C label and the parameters an
-- `RJump` to it assigns (rc2/doc/join-points.md).
export
data JoinParams : Type where
export
data RepMap : Type where
-- Native-rep locals spliced into their sole use site instead of being
-- declared as C variables: local id -> rendered C expression plus pending
-- drop list, read by rcVarToNativeC/rcVarToBoxedC. See
-- rc2/doc/native-type-inference.md "InlineMap".
export
data InlineMap : Type where
-- Struct name -> field name/type list, collected once (Part B,
-- generateCSourceFile) from every %foreign def's own CFStruct before
-- any RStructGet/RStructSet is lowered, and consulted by both `header`
-- (to emit each struct's own C `typedef`) and emitRC's own
-- RStructGet/RStructSet cases (to resolve a field's CFType). See
-- doc/c-struct-support.md's "Design" section, Parts B/C/D.
export
data StructDefs : Type where

-- Whether the file is a library (`--directive staticlib`/`sharedlib`): every function
-- but the `%export` wrappers is `static`, so it cannot clash with the symbols of the
-- host or of another library built by rc2 (rc2/doc/library-output.md).
export
data LibraryMode : Type where

-- The boxed functions whose result is never a pending closure (`Compiler.RC2.Pending`):
-- a non-tail call to one needs no trampoline.
export
data TrampolineFree : Type where
-- Names from `%cg rc2 externStruct=<name>` (`Compiler.RC2.RC2`'s own
-- `getExternStructs`) -- a subset of `StructDefs`'s own keys `header`
-- must not emit its own `typedef struct` for, because `name` is
-- already `typedef`'d by an included system/library header instead.
-- See rc2/doc/directives.md.
export
data ExternStructs : Type where
export
data ConstDef
  = CDI64 String
  | CDB64 String
  | CDDb  String
  | CDStr String
  -- An out-of-range `BI` (a GMP `mpz_t`): the one kind whose staged
  -- definition cannot be a static C initializer, so it stages as a
  -- lazily-initialised accessor function instead (see `genConstant`'s
  -- own `BI` case and `stageRef`). The payload is the cCleanString'd
  -- decimal digits, as in the other cases.
  | CDInt String

||| State for `RCConstCon` staging (`boxedConstConExpr`): a lookup from
||| already-staged value to its file-scope static's name (dedup, same
||| role as `ConstDef`'s own `SortedMap`), paired with a queue of not-
||| yet-flushed static definition text, in staging order -- always
||| children-before-parents, since `boxedConstConExpr` stages a nested
||| `RCConstCon` field before appending its own definition, and a C
||| static initializer can only take the address of an already-declared
||| static. `boxedConstExpr`'s own `orStagen` appends to the same queue
||| for an ordinary `ConstDef` value (not just `RCConstCon`), since both
||| share the same "declared before the def(s) that reference it, no
||| whole-program forward-reference requirement" ordering need --
||| `Compiler.RC2.Emit.generateCSourceFile` flushes this queue right
||| before the def that triggered the staging.
export
data ConstConDef : Type where

export
constantName : ConstDef -> String
constantName = \case
  CDI64 x => go "Int64" x
  CDB64 x => go "Bits64" x
  CDDb x  => go "Double" x
  CDStr x => go "String" x
  CDInt x => go "Integer" x
  where go : String -> String -> String
        go x y = "idris2rc2_constant_\{x}_\{y}"

||| The reference form of a staged value, at every use site: the address
||| of the file-scope static, or -- for the one kind whose staged
||| definition is a function rather than a static initializer (`CDInt`,
||| an out-of-range `BI`) -- a call to that accessor. Both yield a value
||| the caller's own drop bookkeeping discharges: every staged value,
||| static or accessor-made, is immortal (`IDRIS2RC2_REFCOUNT_MAX`), so
||| the `dup`/`drop` pair the bookkeeping performs around it is a no-op
||| -- the same discipline `boxedConstPartialExpr`'s own comment
||| describes for the staged closures.
stageRef : ConstDef -> String
stageRef (CDInt x) = "\{constantName (CDInt x)}()"
stageRef cdef = "((IDRIS2RC2_Value*)&\{constantName cdef})"

genConstant : Constant -> ConstDef -> String
genConstant c cdef = case c of
  I x   => go cdef "Int64" "INT64" (showIntMin x)
  I64 x => go cdef "Int64" "INT64" (showInt64Min x)
  B64 x => go cdef "Bits64" "BITS64" "UINT64_C(\{show x})"
  Db x  => go cdef "Double" "DOUBLE" (cDouble x)
  -- IDRIS2RC2_String carries an explicit byte length (datatypes.h) --
  -- `sizeof(lit) - 1` reads it straight off the very literal `lit`
  -- itself (a compile-time constant, valid in a static initializer),
  -- so it can never disagree with what `lit`'s own escaping actually
  -- emits, whatever codepoints or embedded NULs `x` contains.
  Str x => let lit = cStringQuoted x in
             "static IDRIS2RC2_String const \{constantName cdef}"
               ++ " = { IDRIS2RC2_STOCKVAL(IDRIS2RC2_TAG_STRING), sizeof(\{lit}) - 1, \{lit} };"
  -- An out-of-range `BI`: its value's `mpz_t` needs a runtime call, so
  -- the staged definition cannot be a static C initializer. It is an
  -- accessor instead: one lazily-initialised immortal value per
  -- distinct literal, shared by every use in the compilation unit
  -- instead of a fresh `mpz_set_str` parse at each one. The value goes
  -- immortal (`IDRIS2RC2_REFCOUNT_MAX`, the status the statics'
  -- `STOCKVAL` gives them) before it is stored, so the memo's own
  -- permanent `dup` and every use's `drop` are no-ops and nothing ever
  -- frees it. Thread safety is `RMemoize`'s own machinery: the first
  -- caller wins `claimed` and stores, every other caller waits for the
  -- stored value; the `done` fast path keeps the common case to one
  -- acquire load. The digits are the string `idris2rc2_mkIntegerLiteral`
  -- would have taken; the name is `constantName`'s, over the same
  -- `cCleanString` the other staged kinds use.
  BI x => let nm   = constantName cdef
              memo = "idris2rc2_memo_Integer_\{cCleanString (show x)}"
              lit  = cStringQuoted (show x)
          in "static idris2rc2_memo_boxed \{memo} = IDRIS2RC2_MEMO_BOXED_INIT;\n"
          ++ "static IDRIS2RC2_Value *\{nm}(void) {\n"
          ++ "  if (atomic_load_explicit(&\{memo}.done, memory_order_acquire))\n"
          ++ "    return \{memo}.value;\n"
          ++ "  if (idris2rc2_memo_boxed_claim(&\{memo})) {\n"
          ++ "    IDRIS2RC2_Value *v = idris2rc2_mkIntegerLiteral(\{lit});\n"
          ++ "    v->header.rc = IDRIS2RC2_REFCOUNT_MAX;\n"
          ++ "    idris2rc2_memo_boxed_store(&\{memo}, v);\n"
          ++ "    return v;\n"
          ++ "  }\n"
          ++ "  return idris2rc2_memo_boxed_wait(&\{memo}, \{lit});\n"
          ++ "}"
  _ => "/* bad constant */"
  where go : ConstDef -> String -> String -> String -> String
        go cdef ty tag v =
          "static IDRIS2RC2_\{ty} const \{constantName cdef}"
            ++ " = { IDRIS2RC2_STOCKVAL(IDRIS2RC2_TAG_\{tag}), \{v} };"

------------------------------------------------------------------------

export
data OutfileText : Type where

||| A definition's C lines so far, and the drops `removeVars` or the dups
||| `dupVars` hold back so that a run of them goes out as few calls
||| (rc2/doc/batched-drops.md): their variables, last first, whether they
||| are dups, and their indentation.
export
record Output where
  constructor MkOutput
  body : DList String
  pending : List String
  pendingIsDup : Bool
  pendingIndent : String

export
emptyOutput : Output
emptyOutput = MkOutput DList.Nil [] False ""

batchCall : (fn : String) -> String -> List String -> String
batchCall fn ind vs = ind ++ fn ++ show (length vs) ++ "(" ++ concat (intersperse ", " vs) ++ ");"

-- The held-back run as lines: `fn`3..`fn`6 calls, a run of seven or eight
-- split so that no call takes fewer than three, one or two inline
-- (rc2/doc/batched-drops.md).
pendingLines : (fn : String) -> String -> List String -> List String
pendingLines fn ind (a :: b :: c :: d :: e :: f :: rest@(_ :: _ :: _ :: _)) = batchCall fn ind [a, b, c, d, e, f] :: pendingLines fn ind rest
pendingLines fn ind [a, b, c, d, e, f, g] = [batchCall fn ind [a, b, c, d], batchCall fn ind [e, f, g]]
pendingLines fn ind [a, b, c, d, e, f, g, h] = [batchCall fn ind [a, b, c, d, e], batchCall fn ind [f, g, h]]
pendingLines fn ind vs@(_ :: _ :: _ :: _) = [batchCall fn ind vs]
pendingLines fn ind vs = map (\v => ind ++ fn ++ "(" ++ v ++ ");") vs

flushPending : Output -> Output
flushPending o = case o.pending of
    [] => o
    ds => { body $= \ls => DList.appendR ls (pendingLines (if o.pendingIsDup then "idris2rc2_dup" else "idris2rc2_drop") o.pendingIndent (reverse ds)),
            pending := [] } o

-- Holds `vs` back as drops (`False`) or dups (`True`) at `indent`, after a
-- held-back run of the other kind or at another indentation is written.
holdBack : Bool -> String -> List String -> Output -> Output
holdBack dups indent vs o =
    let o' = if indent == o.pendingIndent && dups == o.pendingIsDup then o else flushPending o
    in { pending := reverse vs ++ o'.pending, pendingIsDup := dups, pendingIndent := indent } o'

||| Every line of `o`, the held-back drops included.
export
outputLines : Output -> List String
outputLines o = reify (flushPending o).body

------------------------------------------------------------------------

export
getNextCounter : {auto a : Ref ArgCounter Nat} -> Core String
getNextCounter = do
    c <- get ArgCounter
    put ArgCounter (S c)
    pure $ show c

export
getNewVarThatWillNotBeFreedAtEndOfBlock : {auto a : Ref ArgCounter Nat} -> Core String
getNewVarThatWillNotBeFreedAtEndOfBlock = pure $ "tmp_" ++ !(getNextCounter)

export
maxLineLengthForComment : Nat
maxLineLengthForComment = 60

export
increaseIndentation : {auto il : Ref IndentLevel Nat} -> Core ()
increaseIndentation = update IndentLevel S

export
decreaseIndentation : {auto il : Ref IndentLevel Nat} -> Core ()
decreaseIndentation = update IndentLevel pred

export
indentation : {auto il : Ref IndentLevel Nat} -> Core String
indentation = do
    iLevel <- get IndentLevel
    pure $ pack $ replicate (4 * iLevel) ' '

export
emit
  : {auto oft : Ref OutfileText Output} ->
    {auto il : Ref IndentLevel Nat} ->
    FC -> String -> Core ()
emit EmptyFC line = do
    indent <- indentation
    update OutfileText (\o => { body $= flip DList.snoc (indent ++ line) } (flushPending o))
emit fc line = do
    let comment = "// " ++ show fc
    indent <- indentation
    let indentedLine = indent ++ line
    update OutfileText $ \o => { body $= case isLTE (length indentedLine) maxLineLengthForComment of
        (Yes _) => flip DList.snoc (padRight maxLineLengthForComment ' ' indentedLine ++ " " ++ comment)
        (No _)  => flip DList.appendR [indentedLine, (padRight maxLineLengthForComment ' ' "" ++ " " ++ comment)] } (flushPending o)

export
applyFunctionToVars : {auto oft : Ref OutfileText Output}
                    -> {auto il : Ref IndentLevel Nat}
                    -> String
                    -> List String
                    -> Core ()
applyFunctionToVars fun vars = traverse_ (\v => emit EmptyFC $ fun ++ "(" ++ v ++ ");" ) vars

-- `removeVars` and `dupVars`: hold `vs` back as drops or dups.
holdBackVars : {auto oft : Ref OutfileText Output} -> {auto il : Ref IndentLevel Nat}
            -> Bool -> List String -> Core ()
holdBackVars _ [] = pure ()
holdBackVars dups vs = do
    indent <- indentation
    update OutfileText (holdBack dups indent vs)

export
removeVars : {auto oft : Ref OutfileText Output}
           -> {auto il : Ref IndentLevel Nat}
           -> List String
           -> Core ()
removeVars = holdBackVars False

export
dupVars : {auto oft : Ref OutfileText Output}
           -> {auto il : Ref IndentLevel Nat}
           -> List String
           -> Core ()
dupVars = holdBackVars True

||| For `extra=0` a dup of `v` held back like `dupVars [v]`'s. For `extra > 0` (made by
||| `Compiler.RC2.DupMerge`), emits `idris2rc2_dup_n(v, N);` where
||| `N = extra + 1`, a runtime primitive doing one increment of `N`
||| instead of `N` separate `idris2rc2_dup` calls. See
||| `Compiler.RC2.RCExp`'s `RDup` and its own `extra` field.
export
dupVarExtra : {auto oft : Ref OutfileText Output}
           -> {auto il : Ref IndentLevel Nat}
           -> String -> Nat -> Core ()
dupVarExtra v Z     = dupVars [v]
dupVarExtra v extra = emit EmptyFC $ "idris2rc2_dup_n(" ++ v ++ ", " ++ show (S extra) ++ ");"

export
freeVars : {auto oft : Ref OutfileText Output}
           -> {auto il : Ref IndentLevel Nat}
           -> List String
           -> Core ()
freeVars = applyFunctionToVars "idris2rc2_free"

export
removeReuseConstructors : {auto oft : Ref OutfileText Output}
                        -> {auto il : Ref IndentLevel Nat}
                        -> List String
                        -> Core ()
removeReuseConstructors = applyFunctionToVars "idris2rc2_releaseReuse"

export
repOfLocal : {auto r : Ref RepMap (SortedMap LocalId Rep)} -> RCLocal -> Core Rep
repOfLocal l = (\reps => localRepIn reps l) <$> get RepMap

||| Dedup key for `ConstDef`'s own map: `I`/`I64` stage to the exact
||| same computed `ConstDef`/C rendering below (`genConstant`'s own
||| cases both fold to `CDI64`/the `"Int64"` tag -- the same `I`-vs-
||| `I64` equivalence `isReuseConsumingOp`'s own doc comment documents
||| for `cPrimType`), so the cache key must collapse them too -- keying
||| by the raw `Constant` left an `I x` and an `I64 x` of the same
||| number as two distinct map entries, each independently staging the
||| identical `idris2rc2_constant_Int64_...` name and producing a C
||| redefinition. Only ever reachable once a native-eligible literal is
||| forced through `boxedConstExpr` despite `litRep` covering it (i.e.
||| from a `RCConstCon` field via `constConFieldExpr`'s `RCConst` case,
||| never from `inlineExprFor`'s own `RCConst` arm, which renders a
||| native-eligible literal inline instead).
constDefKey : Constant -> Constant
constDefKey (I x) = I64 (cast x)
constDefKey c      = c

||| The boxed C expression for constant `c`: a reference to an
||| already-staged value (`ConstDef`, if this exact value has been
||| staged before -- deduplicates across the *whole compilation unit*,
||| not just one definition; the reference form is `stageRef`'s), or
||| (`dyngen`) a C constant (an immediate), a fresh stage (`orStagen`),
||| or -- the small native scalars -- a fresh allocation minted right
||| here every time it's evaluated. An out-of-range `BI` stages as
||| `CDInt`: one lazily-initialised immortal accessor per distinct
||| literal (`genConstant`'s own `BI` case), so a hot loop parses its
||| decimal string once instead of once per use. Shared by `emitRC`'s
||| own `RPrimVal` case (an ordinary let-bound literal) and
||| `inlineExprFor`'s `RCConst` case (a non-native-eligible literal
||| RC.idr's `bindOne` decided needs no let-binding at all -- currently
||| only `Str` and an in-range `BI`, both of which always land in the
||| immediate/`orStagen` branches below; an out-of-range `BI` never
||| reaches an `RCConst` at all -- see `bindOne`'s own comment for why
||| that one is deliberately excluded from RCConst).
export
boxedConstExpr : {auto a : Ref ArgCounter Nat}
              -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
              -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
              -> Constant -> Core String
boxedConstExpr c = do
    constdefs <- get ConstDef
    case lookup (constDefKey c) constdefs of
         Just cdef => pure (stageRef cdef)
         Nothing => dyngen
  where
    orStagen : ConstDef -> Core String
    orStagen cdef = do
        constdefs <- get ConstDef
        put ConstDef $ insert (constDefKey c) cdef constdefs
        update ConstConDef $ \(names, pending) => (names, pending ++ [genConstant c cdef])
        pure (stageRef cdef)
    dyngen : Core String
    dyngen = case c of
        I x => if immInt64 (cast x)
            then pure "IDRIS2RC2_IMM_INT64(INT64_C(\{show x}))"
            else orStagen $ CDI64 $ cCleanString $ show x
        I8 x  => pure "idris2rc2_mkInt8(INT8_C(\{show x}))"
        I16 x => pure "idris2rc2_mkInt16(INT16_C(\{show x}))"
        I32 x => pure "idris2rc2_mkInt32(INT32_C(\{show x}))"
        I64 x => if immInt64 (cast x)
            then pure "IDRIS2RC2_IMM_INT64(INT64_C(\{show x}))"
            else orStagen $ CDI64 $ cCleanString $ show x
        BI x => if immInt64 x
            then pure "IDRIS2RC2_IMM_INT64(INT64_C(\{show x}))"
            else orStagen $ CDInt $ cCleanString $ show x
        B8 x  => pure "idris2rc2_mkBits8(UINT8_C(\{show x}))"
        B16 x => pure "idris2rc2_mkBits16(UINT16_C(\{show x}))"
        B32 x => pure "idris2rc2_mkBits32(UINT32_C(\{show x}))"
        B64 x => if cast x < the Integer 9223372036854775808
           then pure "IDRIS2RC2_IMM_BITS64(UINT64_C(\{show x}))"
           else orStagen $ CDB64 $ show x
        Db x => orStagen $ CDDb $ cCleanString $ cDouble x
        Ch x  => pure "idris2rc2_mkChar(\{escapeChar x})"
        Str _ => orStagen $ CDStr !(getNextCounter)
        PrT t => pure $ cPrimType t
        WorldVal => pure "(NULL /* World */)"

||| Dedupe-then-reference skeleton shared by `boxedConstConExpr`/
||| `boxedConstPartialExpr`: reuse `l`'s own already-staged file-scope
||| static from `ConstConDef`'s own name cache if one exists, otherwise
||| mint a fresh `prefix`-named one, ask `mkDef` for its own C
||| definition text (called only on this fresh-staging path, never on a
||| cache hit -- callers that recursively stage nested consts, e.g.
||| `boxedConstConExpr`'s own field rendering, rely on that to avoid
||| re-running that recursion pointlessly), and register both before
||| returning the same reference form either path ends in.
stageConstCon : {auto a : Ref ArgCounter Nat}
             -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
             -> RCLocal -> String -> (String -> Core String) -> Core String
stageConstCon l nmPrefix mkDef = do
    (names, _) <- get ConstConDef
    case lookup l names of
         Just nm => pure "((IDRIS2RC2_Value*)&\{nm})"
         Nothing => do
             nm <- (nmPrefix ++) <$> getNextCounter
             def <- mkDef nm
             (names', defs') <- get ConstConDef
             put ConstConDef (insert l nm names', defs' ++ [def])
             pure "((IDRIS2RC2_Value*)&\{nm})"

mutual
    ||| C initializer text for one `RCConstCon` field: `l` is always
    ||| already one of `RCLocal`'s constant forms, enforced by `prf`
    ||| (`IsAnyConstLocal`, RCExp.idr) rather than a runtime check -- an
    ||| `RCLoc` can't reach here at all, so there's no case for it and
    ||| no crash to write. `RCNull`/`RCEmptyCon` render exactly as
    ||| `varName` would (they're never InlineMap'd -- no detour
    ||| needed); `RCConst` goes through `boxedConstExpr`, the same
    ||| staging a let-bound literal of the same value would use; a
    ||| nested `RCConstCon` stages itself first via `boxedConstConExpr`,
    ||| which requires the narrower `IsConstLocal` (a fresh `ItIsConstCon`
    ||| built here, not unwrapped from `prf` -- see its own doc comment).
    constConFieldExpr : {auto a : Ref ArgCounter Nat}
                     -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
                     -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
                     -> (l : RCLocal) -> {0 prf : IsAnyConstLocal l} -> Core String
    constConFieldExpr RCNull               = pure "NULL"
    constConFieldExpr RCErased             = pure "NULL"
    constConFieldExpr RCWorld              = pure "NULL"
    constConFieldExpr (RCConst c)          = boxedConstExpr c
    constConFieldExpr (RCEmptyCon _ _ tag) = pure "idris2rc2_mkBits32(\{show tag})"
    constConFieldExpr l@(RCConstCon {})    = boxedConstConExpr l {prf=ItIsConstCon}
    constConFieldExpr l@(RCConstPartial {}) = boxedConstPartialExpr l {prf=ItIsConstPartial}
    constConFieldExpr (RCLoc _) {prf=_} impossible

    ||| Walks `args` alongside its own `All` proof so each element's
    ||| individual `IsAnyConstLocal` witness reaches `constConFieldExpr`.
    ||| The proof stays erased (`0`) the whole way down -- Idris2 still
    ||| lets an erased value be pattern-matched to guide which case of
    ||| a *callee* runs (here, which `constConFieldExpr` clause), as
    ||| long as nothing downstream ever treats the matched pieces as a
    ||| kept value.
    constConFieldExprsFor : {auto a : Ref ArgCounter Nat}
                          -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
                          -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
                          -> (args : List RCLocal) -> (0 argsConst : All IsAnyConstLocal args) -> Core (List String)
    constConFieldExprsFor [] [] = pure []
    constConFieldExprsFor (l :: ls) (p :: ps) = do
        e  <- constConFieldExpr l {prf=p}
        es <- constConFieldExprsFor ls ps
        pure (e :: es)

    ||| The boxed C expression for constant constructor value `l` (an
    ||| `RCConstCon` -- see `Compiler.RC2.ConstFold`), staged as a
    ||| fixed-size mirror of `IDRIS2RC2_Constructor`'s own layout (see
    ||| `emitRC`'s `RCon` case for the dynamic-allocation equivalent) --
    ||| a flexible array member has no static-initializer syntax in
    ||| plain C. The field count varies per constructor (`Cons` has 2,
    ||| `Just` has 1, ...), so `idris2rc2_datatypes.h` pre-declares one fixed-size
    ||| named type per field count from 1 (a genuinely zero-arity
    ||| `RCConstCon` can't happen -- `ConstFold`'s own `RCon`-folding
    ||| comment: NIL/NOTHING/ZERO/UNIT take the separate `RCNull` route)
    ||| through 20 (`IDRIS2RC2_Closure`'s own established real-arity
    ||| range), selected here by `length args`; a field count above 20
    ||| can't happen in practice either but still falls back correctly
    ||| to an anonymous per-call-site struct rather than being assumed
    ||| away.
    boxedConstConExpr : {auto a : Ref ArgCounter Nat}
                      -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
                      -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
                      -> (l : RCLocal) -> {0 prf : IsConstLocal l} -> Core String
    boxedConstConExpr l@(RCConstCon n _ tag args {argsConst}) {prf=ItIsConstCon} =
        stageConstCon l "constcon_" $ \nm => do
            checkConLayout n (length args) tag
            argExprs <- constConFieldExprsFor args argsConst
            let tagField = maybe "-1" show tag
            let arity = length args
            -- An untagged constructor carries its name in one extra slot
            -- after its fields, as `idris2rc2_newConstructor` lays it out.
            let slots = maybe (argExprs ++ ["(IDRIS2RC2_Value *)(void *)idris2rc2_constr_\{cName n}"]) (const argExprs) tag
            let tyName = if isJust tag && arity >= 1 && arity <= maxConstConFields
                            then "IDRIS2RC2_ConstConstructor\{show arity}"
                            else "struct { IDRIS2RC2_Header header; uint16_t arity; int16_t tag; IDRIS2RC2_Value *args[\{show (length slots)}]; }"
            pure "static \{tyName} const \{nm} = { IDRIS2RC2_STOCKVAL(IDRIS2RC2_TAG_CONSTRUCTOR), \{show arity}, \{tagField}, { \{showSep ", " slots} } };"

    ||| The boxed C expression for a closure over constants only (an
    ||| `RCConstPartial`), staged as `IDRIS2RC2_ConstClosureArgs<n>`, laid out as
    ||| `IDRIS2RC2_Closure` with `n` elements in its array (a struct of that
    ||| shape in place for more than 20, as `staticClosure` below). Immortal, so
    ||| no `drop` frees it, and an `apply` of it never grows it in place
    ||| (`idris2rc2_isUnique` is false for an immortal value).
    boxedConstPartialExpr : {auto a : Ref ArgCounter Nat}
                          -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
                          -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
                          -> (l : RCLocal) -> {0 prf : IsConstPartialLocal l} -> Core String
    boxedConstPartialExpr l@(RCConstPartial n missing caps {capsConst}) {prf=ItIsConstPartial} =
        stageConstCon l (if null caps then "constclosure_" else "constpartial_") $ \nm => do
            argExprs <- constConFieldExprsFor caps capsConst
            let filled = length caps
            let tyName = if filled == 0
                            then "IDRIS2RC2_ConstClosure"
                            else if filled <= 20
                            then "IDRIS2RC2_ConstClosureArgs\{show filled}"
                            else "struct { IDRIS2RC2_Header header; uint8_t arity; uint8_t filled; void *fn; IDRIS2RC2_Value *args[\{show filled}]; }"
            let argsInit = if filled == 0 then "" else ", .args = { \{showSep ", " argExprs} }"
            pure "static \{tyName} const \{nm} = { .header = IDRIS2RC2_STOCKVAL(IDRIS2RC2_TAG_CLOSURE), .arity = \{show (filled + missing)}, .filled = \{show filled}, .fn = (IDRIS2RC2_Value *(*)())\{cName n}\{argsInit} };"

||| `Just` the C expression text standing in for `l`'s never-declared
||| variable if it's an InlineMap-registered local, or an RCConst (see
||| InlineMap's and RCLocal's own comments -- a native-eligible one
||| renders as a plain native literal, ready to box; anything else
||| RC.idr's `bindOne` still chose to make an RCConst goes through
||| `boxedConstExpr`, the same staging/caching a let-bound literal of
||| the same value would use), `Nothing` for an ordinary declared local.
||| Also returns any pending drop the stashed expression itself still
||| owes (only ever non-empty for an `RCLoc` InlineMap entry -- see
||| InlineMap's own doc comment): the caller, not this function, is what
||| actually embeds the expression text in a statement, so it -- not
||| this function -- must discharge the drop, and only *after* doing so
||| (the canonical read-before-drop rule, see `Compiler.RC2.Emit`'s
||| `emitRC` doc comment).
export
inlineExprFor : {auto a : Ref ArgCounter Nat}
             -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
             -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
             -> {auto lm : Ref InlineMap (SortedMap LocalId (String, List String))}
             -> RCLocal -> Core (Maybe (String, List String))
inlineExprFor RCNull = pure Nothing
inlineExprFor RCErased = pure Nothing
inlineExprFor RCWorld = pure Nothing
inlineExprFor (RCConst c) = (\e => Just (e, [])) <$> case litRep c of
    Just _  => pure $ nativeLitExpr c
    Nothing => boxedConstExpr c
-- Nothing, same as RCNull: rendered directly by varName, not through
-- the InlineMap/RNative detour (see repOfLocal above).
inlineExprFor (RCEmptyCon {}) = pure Nothing
inlineExprFor l@(RCConstCon {}) = (\e => Just (e, [])) <$> boxedConstConExpr l {prf=ItIsConstCon}
inlineExprFor l@(RCConstPartial {}) = (\e => Just (e, [])) <$> boxedConstPartialExpr l {prf=ItIsConstPartial}
inlineExprFor (RCLoc i) = do
    inlined <- get InlineMap
    pure $ SortedMap.lookup i inlined

||| RCLocal -> C, Rep-aware: a bare use of `l` if it's already Boxed, or a
||| fresh box of its native value otherwise (natives have no refcount, so
||| boxing them here always allocates an independent fresh value -- there
||| is no borrow/move distinction to make). Any dup this use needed was
||| already made explicit as a wrapping RDup node earlier in the tree (see
||| the module note), so this never dups on its own. An InlineMap'd local
||| (or a non-native-eligible RCConst, see `inlineExprFor`) has no `var_N`
||| to read in the first place -- its expression text is used as-is.
|||
||| Also returns any pending drop `l`'s own stashed expression owes (see
||| `inlineExprFor`'s own doc comment) -- the caller, not this function,
||| is what actually embeds the returned expression text in a statement,
||| so discharging this list is the caller's job too, and only *after*
||| doing so.
export
rcVarToBoxedC : {auto a : Ref ArgCounter Nat}
             -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
             -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
             -> {auto r : Ref RepMap (SortedMap LocalId Rep)}
             -> {auto lm : Ref InlineMap (SortedMap LocalId (String, List String))}
             -> RCLocal -> Core (String, List String)
rcVarToBoxedC l = do
    rep <- repOfLocal l
    inlined <- inlineExprFor l
    let (exprOrVar, pending) = fromMaybe (varName l, []) inlined
    case rep of
         RRet _ _ => throw $ InternalError "[rc2] rcVarToBoxedC: a struct-return local (RetN) reached a Boxed context, see doc/struct-return.md"
         _ => pure $ case rep of
                RNative ty => (tyMk ty exprOrVar, pending)
                -- Always InlineMap'd by construction (Rep.RInlineNative's
                -- own doc comment) -- the `Nothing` fallback above is
                -- defensive totality, not a real fallback path.
                RInlineNative ty => (tyMk ty exprOrVar, pending)
                -- A non-native-eligible RCConst (String/small Integer) can
                -- be RBoxed; every other RBoxed local is a genuine `RCLoc`
                -- whose `inlineExprFor` is always `Nothing`.
                _ => (exprOrVar, pending)

||| `boxOpArg`, with the fresh box (`Nothing` for an `RBoxed` operand) kept
||| apart from the pending drops of `l`'s own inlined expression. A
||| reuse-consuming primitive (`isReuseConsumingOp`) disposes of the box it
||| is handed, but not of what the inlined expression read: those drops are
||| still owed.
export
boxOpArgParts : {auto a : Ref ArgCounter Nat}
             -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
             -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
             -> {auto r : Ref RepMap (SortedMap LocalId Rep)}
             -> {auto lm : Ref InlineMap (SortedMap LocalId (String, List String))}
             -> {auto oft : Ref OutfileText Output}
             -> {auto il : Ref IndentLevel Nat}
             -> FC -> RCLocal -> Core (String, Maybe String, List String)
boxOpArgParts fc l = do
    rep <- repOfLocal l
    (expr, pending) <- rcVarToBoxedC l
    case rep of
         RBoxed => pure (expr, Nothing, pending)
         _ => do
             let tmp = "opBox_" ++ !(getNextCounter)
             emit fc $ "IDRIS2RC2_Value *" ++ tmp ++ " = " ++ expr ++ ";"
             pure (tmp, Just tmp, pending)

||| An operand for a Boxed-result `ROp` (see its own `emitRC` case
||| below): an already-`RBoxed` local renders via `rcVarToBoxedC` as-is,
||| ownership already accounted for elsewhere -- nothing extra to free.
||| A `RNative`/`RInlineNative` operand still needs `rcVarToBoxedC`'s own
||| fresh `nativeMk` box to feed the Boxed C primitive, but unlike that
||| function's other call sites (a constructor field, a return value --
||| contexts that immediately hand the fresh box's ownership off to
||| someone else), an `ROp` argument has nowhere to hand it to: the C
||| primitive only reads it, so the fresh box must be named here and
||| dropped once the op is done reading it, or it leaks (see
||| `Test110Loop/LoopContinuePostDrop.idr`: `Types.repOf` never promotes a
||| `case`/`if`-valued `RLet` to Native even when a branch's own value is
||| a plain native arithmetic chain, so that branch's `ROp` ends up
||| Boxed-result while still reading a genuinely Native operand). Any
||| pending drop `rcVarToBoxedC` itself already owed for `l` (its own
||| InlineMap'd expression, see its own doc comment) is folded into this
||| same returned list -- both need exactly the same "after the op has
||| actually read this operand" discharge timing.
export
boxOpArg : {auto a : Ref ArgCounter Nat}
        -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
        -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
        -> {auto r : Ref RepMap (SortedMap LocalId Rep)}
        -> {auto lm : Ref InlineMap (SortedMap LocalId (String, List String))}
        -> {auto oft : Ref OutfileText Output}
        -> {auto il : Ref IndentLevel Nat}
        -> FC -> RCLocal -> Core (String, List String)
boxOpArg fc l = do
    (expr, fresh, pending) <- boxOpArgParts fc l
    pure (expr, maybe pending (:: pending) fresh)

||| The C expression to use for `l` as an operand of a native op expecting
||| type `ty`: the raw variable if it's already native, or an inline
||| unboxing extraction if it's boxed. Never dups/drops -- reading a value
||| for a native op doesn't take ownership either way. An InlineMap'd
||| local inlines its expression text directly instead of reading back a
||| `var_N` that was never declared. Also returns any pending drop `l`'s
||| own stashed expression owes, same reasoning as `rcVarToBoxedC`'s own
||| doc comment.
export
rcVarToNativeC : {auto a : Ref ArgCounter Nat}
              -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
              -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
              -> {auto r : Ref RepMap (SortedMap LocalId Rep)}
              -> {auto lm : Ref InlineMap (SortedMap LocalId (String, List String))}
              -> NativeTy -> RCLocal -> Core (String, List String)
-- `RCNull` here is never a real value to unbox -- it only ever reaches
-- this function as one of Compiler.RC2.MutualLoop's own `RCNull`
-- padding slots (a smaller-arity member's unused trailing loop param,
-- see `buildGroup`'s own `padded`), reaching a param
-- Compiler.RC2.Loop's native-shadow promotion happened to promote to
-- `RNative` because some *other* member of the same merged group does
-- read that slot natively -- MutualLoop's own invariant ("members with
-- a smaller arity simply never reference their own unused trailing
-- slots") guarantees this specific value is never actually read on the
-- path that receives it. `nativeUnbox`'s ordinary `RBoxed` case would
-- otherwise unbox a literal C `NULL`, straight into a null-pointer
-- dereference in the runtime accessor -- a real crash this exact
-- pattern would hit without this clause.
rcVarToNativeC ty RCNull = pure (nullOfTy ty, [])
rcVarToNativeC ty RCErased = pure (nullOfTy ty, [])
rcVarToNativeC ty RCWorld = pure (nullOfTy ty, [])
rcVarToNativeC ty l = do
    rep <- repOfLocal l
    inlined <- inlineExprFor l
    let (exprOrVar, pending) = fromMaybe (varName l, []) inlined
    pure $ case rep of
                -- Unreachable in practice: a non-native-eligible RCConst
                -- (the only source of an RBoxed `inlined`) is never a
                -- native op's own operand (String/Integer are never
                -- native-eligible types to begin with) -- guarded anyway
                -- for the same reason `nativeCType`/`nativeMk`/
                -- `nativeUnbox`'s own catch-all cases are.
                RBoxed => (tyUnbox ty exprOrVar, pending)
                _ => (exprOrVar, pending)

||| The reuse-reservation C variable's name for scrutinee `sc` -- a pure,
||| deterministic function of `sc`'s own id, computed identically
||| wherever it's needed (the offering RConAlt's own uniqueness check,
||| the RCon(s) that may claim it, any RReleaseReuse that releases it)
||| with no lookup table required at all: Compiler.RC2.Reuse already resolved *which* RCon (if any)
||| claims a given offer, encoding that pairing directly as data
||| (RCon.reuseFrom = Just sc) rather than something Emit has to
||| rediscover via a name-keyed map at emission time.
export
reuseVarName : RCLocal -> String
reuseVarName sc = "reuse_" ++ varName sc

||| Mechanically lower an `RReuseOffer` node (see its own doc comment in
||| RCExp.idr): declare the reservation variable and emit the runtime
||| uniqueness check that either repurposes `sc`'s storage in place or
||| (if `sc` turned out shared) dup's every entry in `dupOnShared` --
||| already exactly the set that needs it, precomputed by
||| Compiler.RC2.Reuse -- and drops `sc` normally. A fixed template,
||| the same shape every time; no set computation of any kind happens
||| here.
|||
||| The unique branch also drops every `dropOnUnique` entry -- fields
||| destructured out of `sc` but never referenced past this point,
||| whose release the not-unique branch gets for free from `sc`'s own
||| recursive drop below. The unique branch never drops `sc` itself
||| (its storage is reserved for reuse instead), so that free ride
||| doesn't happen there -- these need an explicit drop of their own,
||| in this branch only (see `RReuseOffer`'s own doc comment for the
||| leak this fixes).
export
emitReuseOffer : {auto oft : Ref OutfileText Output}
               -> {auto il : Ref IndentLevel Nat}
               -> LocalId -> (dupOnShared : List LocalId) -> (dropOnUnique : List LocalId) -> Core ()
emitReuseOffer sc dupOnShared dropOnUnique = do
    let sc' = idName sc
    let reuseVar = reuseVarName (RCLoc sc)
    emit EmptyFC $ "IDRIS2RC2_Constructor* " ++ reuseVar ++ " = NULL;"
    emit EmptyFC $ "if (idris2rc2_isUnique(" ++ sc' ++ ")) {"
    increaseIndentation
    emit EmptyFC $ reuseVar ++ " = (IDRIS2RC2_Constructor*)" ++ sc' ++ ";"
    removeVars (idName <$> dropOnUnique)
    decreaseIndentation
    emit EmptyFC "} else {"
    increaseIndentation
    dupVars (idName <$> dupOnShared)
    removeVars [sc']
    decreaseIndentation
    emit EmptyFC "}"

public export
data TailPositionStatus = InTailPosition | NotInTailPosition

||| Where a fully-evaluated RCExp's value goes: a named C variable
||| (`SinkVar True _` freshly declared here, `SinkVar False _` already
||| declared, e.g. a case result slot, see `resolveSink`) or a C `return`
||| (`SinkReturn`, only in tail position). Branches write straight into it
||| instead of a throwaway `switchReturnVar`.
||| The `Rep` is the slot's: `RBoxed` is `IDRIS2RC2_Value *`, `RNative`/
||| `RInlineNative` a raw C scalar that every leaf must render natively
||| (`SinkReturn` carries the function's `retRep`). A Boxed slot costs one
||| box per arm. See `rc2/doc/dual-abi.md` "Stage 3b" and "What stays Boxed
||| after this".
public export
data Sink = SinkVar Bool String Rep | SinkReturn Rep

||| The C declaration prefix (type plus its own trailing space) a
||| `Sink`'s own variable is declared with.
export
sinkCType : Rep -> String
sinkCType RBoxed = "IDRIS2RC2_Value * "
sinkCType (RNative ty) = tyCType ty ++ " "
sinkCType (RInlineNative ty) = tyCType ty ++ " "
sinkCType (RRet n _) = retCType n ++ " "

||| The pre-branch placeholder value a `Sink`'s own variable is
||| initialised to -- see `resolveSink`.
export
sinkZero : Rep -> String
sinkZero RBoxed = "NULL"
sinkZero (RRet n _) = "(\{retCType n}){ 0 }"
sinkZero _ = "0"

||| Turn a `Sink` that might still need its own variable declared
||| (`SinkVar True _ _`) into one that's guaranteed already-declared
||| (`SinkVar False _ _`, unchanged if already such; `SinkReturn` always
||| passes through unchanged) -- emitting the variable's own
||| zero-initialised declaration up front if needed. Shared by every
||| multi-branch construct (`RCmpCase`/`RConCase`/`RConstCase`) that must
||| pre-declare its result slot exactly *once*, before any branch, so
||| every branch can then just plainly assign into the same
||| already-in-scope variable -- declaring it separately inside each
||| branch's own `{ }` block would scope it to that block alone, making
||| it unreadable the moment the `if`/`switch` closes.
export
resolveSink : {auto oft : Ref OutfileText Output}
           -> {auto il : Ref IndentLevel Nat}
           -> FC -> Sink -> Core Sink
resolveSink fc (SinkVar True target rep) = do
    -- A native slot is initialised too, not left indeterminate: an alt
    -- chain whose own conditions gcc can't see are exhaustive would
    -- otherwise read as a may-be-uninitialised warning, and the Boxed
    -- path has always had its own `NULL` for exactly the same reason.
    emit fc "\{sinkCType rep}\{target} = \{sinkZero rep};"
    pure (SinkVar False target rep)
resolveSink _ sink = pure sink

||| Emit the one statement that finally disposes of an already-evaluated
||| expression string per `sink` -- the common tail end of every leaf
||| (non-branching) `RCExp` shape `emitInto` ever falls back to plain
||| `emitRC` for.
export
finalizeSink : {auto oft : Ref OutfileText Output}
            -> {auto il : Ref IndentLevel Nat}
            -> FC -> Sink -> String -> Core ()
finalizeSink fc (SinkVar True target rep) valStr = emit fc "\{sinkCType rep}\{target} = \{valStr};"
finalizeSink fc (SinkVar False target _) valStr = emit fc "\{target} = \{valStr};"
finalizeSink fc (SinkReturn _) valStr = emit fc "return \{valStr};"

||| As `finalizeSink`, but also discharges `drop` (already-rendered
||| `varName`s, `postDrop`-style) immediately after `valStr` has actually
||| been embedded in a statement -- the canonical read-before-drop rule
||| (see `Compiler.RC2.Emit`'s `emitRC` doc comment). A `SinkReturn` has
||| no statement position after it for the drop to land in (same problem
||| `emitNativeReturn` solves for a native return), so a non-empty `drop`
||| captures `valStr` into a scratch temporary first. Every other sink
||| assigns `valStr` straight into its own destination and drops after
||| -- which is the whole point of routing a leaf through here rather
||| than materialising its own unconditional scratch variable: a
||| `SinkVar` then reads `IDRIS2RC2_Value *var_N = <expr>;` instead of
||| a two-line `primVar_N = <expr>; var_N = primVar_N;`.
export
finalizeSinkWithDrop : {auto a : Ref ArgCounter Nat}
                     -> {auto oft : Ref OutfileText Output}
                     -> {auto il : Ref IndentLevel Nat}
                     -> FC -> Sink -> String -> List String -> Core ()
finalizeSinkWithDrop fc sink valStr [] = finalizeSink fc sink valStr
finalizeSinkWithDrop fc sink valStr drop = case sink of
    SinkReturn rep => do
        tmp <- getNewVarThatWillNotBeFreedAtEndOfBlock
        emit fc "\{sinkCType rep}\{tmp} = \{valStr};"
        removeVars drop
        emit fc "return \{tmp};"
    _ => do
        finalizeSink fc sink valStr
        removeVars drop

||| Whether a case's alts need `else`-chaining at all. Every branch
||| reached under `SinkReturn` is guaranteed (inductively, via
||| `emitInto`'s own dispatch -- see its doc comment) to end in either
||| `return` or `goto loop;`, both of which leave the enclosing function
||| entirely -- so a later alt's own condition is provably never even
||| reached once an earlier one has already matched, `else` or not.
||| Dropping it lets each alt stand as an independent `if`, matching
||| what actually happens at runtime, and skips re-checking a condition
||| control could never still reach anyway. Any other `Sink` (a plain
||| variable) falls through after its own assignment -- exactly one
||| branch must run, so the chain must stay `if`/`else if`/`else` to
||| guarantee that.
export
chainsWithElse : Sink -> Bool
chainsWithElse (SinkReturn _) = False
chainsWithElse (SinkVar _ _ _) = True

export
integerSwitch : List RConstAlt -> Bool
integerSwitch [] = True
integerSwitch (MkRConstAlt (c ::: _) _ :: _) =
    case c of
        (I x) => True
        (I8 x) => True
        (I16 x) => True
        (I32 x) => True
        (I64 x) => True
        (B8 x) => True
        (B16 x) => True
        (B32 x) => True
        (B64 x) => True
        (Ch x) => True
        _ => False

||| Whether `s` is a bare C identifier (or a number): a name that stands for
||| the same value wherever it is read, so it needs no scratch copy.
export
isCIdentifier : String -> Bool
isCIdentifier s = not (null (unpack s)) && all (\c => isAlphaNum c || c == '_') (unpack s)

||| The int64 an RConstCase "integer switch" compares, read with the
||| accessor for the alts' constant type (every alt shares one, per
||| `integerSwitch`). An immediate carries no type of its own
||| (doc/immediate-ints.md): `idris2rc2_extractInt` reads it as signed,
||| which is wrong for a `Bits64` of 2^62 or more.
export
extractIntExpr : Constant -> String -> String
extractIntExpr (I8 _) x = "idris2rc2_to_i8(\{x})"
extractIntExpr (I16 _) x = "idris2rc2_to_i16(\{x})"
extractIntExpr (I32 _) x = "idris2rc2_to_i32(\{x})"
extractIntExpr (I64 _) x = "idris2rc2_to_i64(\{x})"
extractIntExpr (I _) x = "idris2rc2_to_i64(\{x})"
extractIntExpr (B8 _) x = "idris2rc2_to_u8(\{x})"
extractIntExpr (B16 _) x = "idris2rc2_to_u16(\{x})"
extractIntExpr (B32 _) x = "idris2rc2_to_u32(\{x})"
extractIntExpr (B64 _) x = "(int64_t)idris2rc2_to_u64(\{x})"
extractIntExpr (Ch _) x = "idris2rc2_to_char(\{x})"
extractIntExpr _ x = "idris2rc2_extractInt(\{x})"

||| The test an `RConstCase` alt on an `Integer` constant makes. An
||| Integer that fits is always immediate (doc/immediate-ints.md), so
||| one word comparison decides such a constant.
export
integerAltCond : String -> Integer -> String
integerAltCond sc x = if immInt64 x
    then "\{sc} == IDRIS2RC2_IMM_INT64(INT64_C(\{show x}))"
    else "idris2rc2_integerEqualsLiteral(\{sc}, \"\{show x}\")"

export
const2Integer : Constant -> Integer -> String
const2Integer c i =
    case c of
        (I x) => showIntMin x
        (I8 x) => "INT8_C(\{show x})"
        (I16 x) => "INT16_C(\{show x})"
        (I32 x) => "INT32_C(\{show x})"
        (I64 x) => showInt64Min x
        (BI x) => show x
        (Ch x) => escapeChar x
        (B8 x) => "UINT8_C(\{show x})"
        (B16 x) => "UINT16_C(\{show x})"
        (B32 x) => "UINT32_C(\{show x})"
        (B64 x) => "UINT64_C(\{show x})"
        _ => show i

||| The closures a program builds over constants only (`pure ()` is a call of `pure`
||| with the unit) are file-scope statics, immortal like `RCConstCon`, not a heap
||| allocation each time (`rc2/doc/static-closures.md`). `Nothing` if one of the
||| captured values is a variable, or its C expression is not a constant.
staticClosure : {auto a : Ref ArgCounter Nat}
             -> {auto oft : Ref OutfileText Output}
             -> {auto il : Ref IndentLevel Nat}
             -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
             -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
             -> {auto r : Ref RepMap (SortedMap LocalId Rep)}
             -> {auto lm : Ref InlineMap (SortedMap LocalId (String, List String))}
             -> Name -> List RCLocal -> Nat -> Core (Maybe String)
staticClosure n args missing =
    let nargs : Nat := length args in
    -- `allConstLocal` is the check that no captured value is a variable
    if nargs == 0 || nargs > 20 || isNothing (allConstLocal args) then pure Nothing else do
        strs <- traverse constExpr args
        if not (all constantExpr strs) then pure Nothing else do
            nm <- ("constclosure_" ++) <$> getNextCounter
            let fields = concat (intersperse ", " strs)
            update ConstConDef $ \(names, pending) => (names, pending ++ [def nm nargs fields])
            pure (Just "((IDRIS2RC2_Value*)&\{nm})")
  where
    def : (nm : String) -> (nargs : Nat) -> (fields : String) -> String
    def nm nargs fields = """
      static IDRIS2RC2_ConstClosureArgs\{show nargs} const \{nm} = {
        .header = IDRIS2RC2_STOCKVAL(IDRIS2RC2_TAG_CLOSURE),
        .arity = \{show (nargs + missing)}, .filled = \{show nargs},
        .fn = (void *)\{cName n}, .args = { \{fields} } };
      """

    -- A literal is rendered as a boxed constant (an immediate or a static), not as the
    -- `mk...` call of a native one.
    constExpr : RCLocal -> Core String
    constExpr (RCConst c) = boxedConstExpr c
    constExpr l = fst <$> rcVarToBoxedC l

    constantExpr : String -> Bool
    constantExpr s = any (\p => isPrefixOf p s) (the (List String) ["((IDRIS2RC2_Value*)&", "IDRIS2RC2_IMM_", "NULL", "(NULL"])

||| Populate `target` with a newly-built closure over `n`, `missing`
||| args still unset for further partial application -- either
||| declaring it fresh (`declare = True`, `target` not yet in scope: an
||| enclosing `RLet`'s own `var_N`) or assigning into an existing
||| variable (`declare = False`: a `Sink`'s own already-declared
||| variable, see `buildClosureIntoSink`/`resolveSink`). Takes the
||| target name explicitly rather than always minting a fresh
||| `closure_N` so a caller that already has its own destination
||| variable in hand can build directly into it instead of declaring/
||| using a throwaway `closure_N` and immediately copying it into the
||| real target right after -- two statements doing the work of one.
export
makeClosureInto : {auto a : Ref ArgCounter Nat}
                -> {auto oft : Ref OutfileText Output}
                -> {auto il : Ref IndentLevel Nat}
                -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
                -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
                -> {auto r : Ref RepMap (SortedMap LocalId Rep)}
                -> {auto lm : Ref InlineMap (SortedMap LocalId (String, List String))}
                -> FC
                -> (declare : Bool)
                -> (target : String)
                -> Name
                -> List RCLocal
                -> Nat
                -> Core ()
makeClosureInto fc declare target n args missing = do
    let decl : String = if declare then "IDRIS2RC2_Value *" else ""
    Nothing <- staticClosure n args missing
      | Just ref => emit fc "\{decl}\{target} = \{ref};"
    let nargs = length args
    emit fc "\{decl}\{target} = (IDRIS2RC2_Value *)idris2rc2_mkClosure((IDRIS2RC2_Value *(*)())\{cName n}, \{show $ nargs + missing}, \{show nargs});"
    let arglist = "((IDRIS2RC2_Closure*)\{target})->args"
    _ <- foldlC (\k, v => do
        (vStr, pending) <- rcVarToBoxedC v
        emit EmptyFC $ "\{arglist}[\{show k}] = \{vStr};"
        removeVars pending
        pure (S k)) 0 args
    pure ()

||| As `makeClosureInto`, but mints its own fresh `closure_N` name and
||| returns it as an expression -- for call sites where the closure is
||| just a sub-expression (e.g. a tail call's own trampoline argument)
||| with no existing destination variable to build into directly.
export
makeClosure : {auto a : Ref ArgCounter Nat}
            -> {auto oft : Ref OutfileText Output}
            -> {auto il : Ref IndentLevel Nat}
            -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
            -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
            -> {auto r : Ref RepMap (SortedMap LocalId Rep)}
            -> {auto lm : Ref InlineMap (SortedMap LocalId (String, List String))}
            -> FC
            -> Name
            -> List RCLocal
            -> Nat
            -> Core String
makeClosure fc n args missing = do
    let closure = "closure_\{!(getNextCounter)}"
    makeClosureInto fc True closure n args missing
    pure closure

||| As `makeClosureInto`, but resolving a `Sink` first instead of a bare
||| `(declare, target)` pair: an existing variable destination builds
||| directly into it, same as `makeClosureInto` always did; `SinkReturn`
||| has no variable to build into at all (a closure needs several
||| statements -- the `mkClosure` call plus one assignment per field --
||| so it can never collapse into a single `return` expression), so this
||| mints its own throwaway temporary (same as plain `makeClosure`) and
||| returns *that* via a trailing `return` statement.
export
buildClosureIntoSink : {auto a : Ref ArgCounter Nat}
                     -> {auto oft : Ref OutfileText Output}
                     -> {auto il : Ref IndentLevel Nat}
                     -> {auto _ : Ref ConstDef (SortedMap Constant ConstDef)}
                     -> {auto cc : Ref ConstConDef (SortedMap RCLocal String, List String)}
                     -> {auto r : Ref RepMap (SortedMap LocalId Rep)}
                     -> {auto lm : Ref InlineMap (SortedMap LocalId (String, List String))}
                     -> FC -> Sink -> Name -> List RCLocal -> Nat -> Core ()
buildClosureIntoSink fc (SinkVar declare target _) n args missing =
    makeClosureInto fc declare target n args missing
buildClosureIntoSink fc (SinkReturn _) n args missing = do
    closure <- makeClosure fc n args missing
    emit fc "return \{closure};"

-- Must match the dispatch switch in support/rc2/idris2rc2_rt.c
-- (`idris2rc2_dispatchFn`'s `IDRIS2RC2_FUN0`..`FUN32`/`FUNSTAR`
-- function-pointer types, all-`IDRIS2RC2_Value*`-only).
-- Governs two things, both about a function that CAN be dispatched
-- through that closure machinery -- i.e. an ordinary function or a
-- dual-ABI wrapper, never a dual-ABI *worker* (see `MkRCFun`'s own
-- `isWorker` field doc comment and `createCFunctions`'s own use of it
-- below -- a worker is only ever called via a direct, statically-named
-- `RAppNameRep`, never stored in a `Closure`, so it's exempt from both
-- of these regardless of its own argument count):
-- 1. `emitRC`'s own `RAppName`/`NotInTailPosition` case above: past
--    this many arguments, a non-tail call builds a closure and
--    trampolines it rather than calling directly (unrelated to
--    dual-ABI, `RAppName` is never a dual-ABI call).
-- 2. `createCFunctions`'s own C declaration shape for a non-worker
--    `MkRCFun`: past this many arguments, the function is declared
--    taking a single `IDRIS2RC2_Value *var_arglist[]` instead of
--    individually-typed positional parameters, matching
--    `IDRIS2RC2_FUNSTAR`.
export
MaxExtractFunArgs : Nat
MaxExtractFunArgs = 32

||| Split a non-empty list into everything but its last element, and the
||| last element itself, in order -- `Nothing` for an empty list. Used
||| by `emitAltChain` to single out a case's final alt, the one that can
||| skip its own condition check when there's no explicit default (see
||| its own doc comment).
export
splitLast : List a -> Maybe (List a, a)
splitLast xs = case reverse xs of
    [] => Nothing
    (l :: ls) => Just (reverse ls, l)

renameLoc : (from : LocalId) -> (to : LocalId) -> LocalId -> LocalId
renameLoc from to x = if x == from then to else x

||| When `chain` is nothing but `RDup`/`RDrop` wrappers around a final
||| `RV` of a `RCLoc`: that local, and `chain` with every mention of it
||| renamed to `to`.
export
projectChain : (to : LocalId) -> RCExp -> Maybe (LocalId, RCExp)
projectChain to (RV fc (RCLoc x)) = Just (x, RV fc (RCLoc to))
projectChain to (RDup fc v extra cont) = do
    (f, cont') <- projectChain to cont
    pure (f, RDup fc (renameLoc f to v) extra cont')
projectChain to (RDrop fc vs cont) = do
    (f, cont') <- projectChain to cont
    pure (f, RDrop fc (map (renameLoc f to) vs) cont')
projectChain _ _ = Nothing

||| `conAltCondExpr` for a struct scrutinee (`doc/struct-return.md`):
||| only the tag, since a struct holds no NULL or tagged-pointer form.
export
retAltCondExpr : String -> RConAlt -> Core String
retAltCondExpr sc' (MkRConAlt name _ (Just t) _ _) = pure "\{sc'}.tag == \{show t} /* \{show name} */"
retAltCondExpr _ (MkRConAlt name _ Nothing _ _) =
    throw $ InternalError "[rc2] struct-return case on untagged constructor \{show name}"

||| The raw boolean C expression (no `if (...)` wrapper) deciding
||| whether scrutinee `sc'` (already rendered via `varName`) matches
||| `alt`'s own constructor.
export
conAltCondExpr : String -> RConAlt -> Core String
conAltCondExpr sc' (MkRConAlt name coninfo tag args body) = do
    let erased = isNullCon coninfo
    pure $ if erased then "NULL == \{sc'} /* \{show name} \{show coninfo} */"
           else if coninfo == CONS || coninfo == JUST || coninfo == SUCC
           then "NULL != \{sc'} /* \{show name} \{show coninfo} */"
           else case tag of
                -- Untagged (name-compared) constructors are never
                -- zero-argument+tagged, so RCEmptyCon never covers them
                -- -- sc' is always a real heap IDRIS2RC2_Constructor*
                -- here.
                Nothing   => "! strcmp(idris2rc2_conName(\{sc'}), idris2rc2_constr_\{cName name})"
                -- sc' may be a tagged pointer (a zero-argument
                -- constructor of *this* ADT, see RCEmptyCon in
                -- RCExp.idr) as well as a real heap
                -- IDRIS2RC2_Constructor* -- idris2rc2_conTag
                -- (support/rc2/idris2rc2_datatypes.h) checks which.
                Just tag' => "idris2rc2_conTag(\{sc'}) == \{show tag'} /* \{show name} */"

||| The condition of a constant alternative: any of its constants (`1 | 2 -> ..`), the pending drops of all.
export
orConsts : (Constant -> Core (String, List String)) -> RConstAlt -> Core (String, List String)
orConsts f (MkRConstAlt cs _) =
    case forget cs of
         [c] => f c
         cs' => do
             rs <- traverse f cs'
             pure (joinBy " || " (map (\(s, _) => "(" ++ s ++ ")") rs), nub (concatMap snd rs))

||| Render a case's `if`-chain over `alts`, given a condition renderer and a
||| body renderer per alt, plus an optional `renderDefault`. Shared by
||| `emitConCaseInto` and `emitConstCaseInto` (`RCmpCase` has exactly two
||| alts, rendered directly). With no default the last alt skips its
||| condition; under `SinkReturn` the else-chaining and braces go too
||| (`chainsWithElse`), and with no conditional alt at all the lone body
||| is emitted bare, under any sink. See `rc2/doc/case-hoisting-scope.md`.
||| `condExpr`'s second component is a pending drop owed by the condition
||| string (InlineMap-sourced); discharge it right after the condition is
||| embedded (read-before-drop, see `Compiler.RC2.Emit`'s `emitRC`).
export
emitAltChain : {auto oft : Ref OutfileText Output}
            -> {auto il : Ref IndentLevel Nat}
            -> Sink -> (alt -> Core (String, List String)) -> (alt -> Core ()) -> Maybe (Core ()) -> List alt -> Core ()
emitAltChain sink condExpr renderBody renderDefault alts = do
    let chained = chainsWithElse sink
    let (condAlts, tailAlt) = case (renderDefault, splitLast alts) of
             (Nothing, Just (initAlts, lastAlt)) => (initAlts, Just lastAlt)
             _ => (alts, Nothing)
    finalEls <- foldlC (\els, alt => do
        (cond, pending) <- condExpr alt
        emit emptyFC "\{els}if (\{cond}) {"
        removeVars pending
        increaseIndentation
        renderBody alt
        decreaseIndentation
        if chained
           then pure "} else "
           else do
               emit emptyFC "}"
               pure "") "" condAlts
    let trailing : Maybe (Core ()) = maybe renderDefault (Just . renderBody) tailAlt
    whenJust trailing $ \body =>
        if chained && not (null condAlts)
           then do
               emit emptyFC "\{finalEls}{"
               increaseIndentation
               body
               decreaseIndentation
               emit emptyFC "}"
           else body

-- RefC-tagged foreign calls go to our own runtime (buffer.c's own
-- functions, which expect the whole IDRIS2RC2_Buffer.buf allocation
-- including its `int size` header -- they read/write it themselves), so
-- CFBuffer is unwrapped one level only. C-tagged foreign calls (e.g.
-- `supportC`'s libidris2_support functions like idris2_readBufferData) are
-- generic byte-buffer functions with no notion of that header -- they
-- expect a flat pointer straight to the data, so CFBuffer must skip past
-- it too. Mirrors RefC.idr's `CLang`/`CLangC`/`CLangRefC` split.
public export
data CLang = CLangC | CLangRefC

||| The C type a `%foreign` argument/return, or a struct field, of this
||| `CFType` is rendered as. Lifted out of `createCFunctions`'s own
||| `where` so
||| `RStructGet`/`RStructSet`'s own lowering (Part D,
||| doc/c-struct-support.md) can share it for a field's own `CFType`,
||| not just a whole `%foreign` def's. Placed ahead of the `mutual`
||| block below (rather than alongside `createCFunctions`) so `emitRC`'s own `RStructGet`/`RStructSet` cases,
||| earlier in that same block, can see it.
export
cTypeOfCFType : CFType -> String
cTypeOfCFType CFUnit          = "void"
cTypeOfCFType CFInt           = "int64_t"
cTypeOfCFType CFInt8          = "int8_t"
cTypeOfCFType CFInt16         = "int16_t"
cTypeOfCFType CFInt32         = "int32_t"
cTypeOfCFType CFInt64         = "int64_t"
cTypeOfCFType CFUnsigned8     = "uint8_t"
cTypeOfCFType CFUnsigned16    = "uint16_t"
cTypeOfCFType CFUnsigned32    = "uint32_t"
cTypeOfCFType CFUnsigned64    = "uint64_t"
cTypeOfCFType CFString        = "const char *"
cTypeOfCFType CFDouble        = "double"
cTypeOfCFType CFChar          = "char"
cTypeOfCFType CFInteger       = "mpz_t"
cTypeOfCFType CFPtr           = "void *"
cTypeOfCFType CFGCPtr         = "void *"
cTypeOfCFType CFBuffer        = "void *"
cTypeOfCFType CFWorld         = "void *"
cTypeOfCFType (CFFun x y)     = "void *"
cTypeOfCFType (CFIORes x)     = "void *"
cTypeOfCFType (CFStruct x ys) = "void *"
cTypeOfCFType (CFUser x ys)   = "void *"
cTypeOfCFType CFForeignObj    = "void *"

||| Read a C value of this `CFType` out of a Boxed `varName` (a
||| `%foreign` argument, or -- Part D -- an `RStructGet`'s own field
||| read). Lifted out of `createCFunctions`'s own `where` for the same
||| reason as `cTypeOfCFType` above.
|||
||| `CFStruct`'s own case reuses `CFPtr`'s line verbatim (see
||| doc/c-struct-support.md's "Part A"): a struct is always accessed by
||| pointer in this design, and `cTypeOfCFType` renders both
||| identically (`"void *"`).
export
extractValue : (cLang : CLang) -> (cfType:CFType) -> (varName:String) -> String
extractValue _ CFUnit           varName = "NULL"
extractValue _ CFInt            varName = "(idris2rc2_to_i64(" ++ varName ++ "))"
extractValue _ CFInt8           varName = "(idris2rc2_to_i8(" ++ varName ++ "))"
extractValue _ CFInt16          varName = "(idris2rc2_to_i16(" ++ varName ++ "))"
extractValue _ CFInt32          varName = "(idris2rc2_to_i32(" ++ varName ++ "))"
extractValue _ CFInt64          varName = "(idris2rc2_to_i64(" ++ varName ++ "))"
extractValue _ CFUnsigned8      varName = "(idris2rc2_to_u8(" ++ varName ++ "))"
extractValue _ CFUnsigned16     varName = "(idris2rc2_to_u16(" ++ varName ++ "))"
extractValue _ CFUnsigned32     varName = "(idris2rc2_to_u32(" ++ varName ++ "))"
extractValue _ CFUnsigned64     varName = "(idris2rc2_to_u64(" ++ varName ++ "))"
extractValue _ CFString         varName = "((IDRIS2RC2_String*)" ++ varName ++ ")->str"
extractValue _ CFDouble         varName = "(idris2rc2_to_double(" ++ varName ++ "))"
extractValue _ CFChar           varName = "((char)idris2rc2_to_char(" ++ varName ++ "))"
-- The Integer as a read-only `mpz_t`: a boxed one's own GMP state, or an
-- immediate one viewed through a compound literal living as long as the
-- enclosing block -- the call it is an argument of (doc/immediate-ints.md).
-- A callee must never write through it.
extractValue _ CFInteger        varName = "((mpz_ptr)idris2rc2_integerView(" ++ varName ++ ", &(IDRIS2RC2_IntegerView){0}))"
extractValue _ CFPtr            varName = "idris2rc2_toPtr(" ++ varName ++ ")"
extractValue _ CFGCPtr          varName = "idris2rc2_toPtr(((IDRIS2RC2_GCPointer*)" ++ varName ++ ")->p)"
extractValue CLangRefC CFBuffer varName = "((IDRIS2RC2_Buffer*)" ++ varName ++ ")->buf"
extractValue CLangC    CFBuffer varName = "((IDRIS2RC2_RawBuffer*)((IDRIS2RC2_Buffer*)" ++ varName ++ ")->buf)->data"
extractValue _ CFWorld          _       = "(IDRIS2RC2_Value *)NULL"
extractValue _ (CFFun x y)      varName = "(IDRIS2RC2_Closure*)" ++ varName
extractValue c (CFIORes x)      varName = extractValue c x varName
extractValue _ (CFStruct x xs)  varName = "idris2rc2_toPtr(" ++ varName ++ ")"
extractValue _ (CFUser x xs)    varName = "(IDRIS2RC2_Value*)" ++ varName
extractValue _ CFForeignObj     varName = "(IDRIS2RC2_Value*)" ++ varName
extractValue _ n _ = assert_total $ idris_crash ("INTERNAL ERROR: Unknown FFI type in rc2 backend: " ++ show n)

||| Wrap a raw C value of this `CFType` (a `%foreign` return, or --
||| Part D -- the value read for an `RStructGet`, or `RStructSet`'s own
||| field being written) into a Boxed `IDRIS2RC2_Value*`. Lifted out of
||| `createCFunctions`'s own `where` for the same reason as
||| `cTypeOfCFType` above.
|||
||| `CFStruct`'s own case reuses `CFPtr`'s line verbatim -- see
||| `extractValue`'s own doc comment above, same reasoning.
export
packCFType : (cfType:CFType) -> (varName:String) -> String
packCFType CFUnit          varName = "((IDRIS2RC2_Value *)NULL)"
packCFType CFInt           varName = "idris2rc2_mkInt64(" ++ varName ++ ")"
packCFType CFInt8          varName = "idris2rc2_mkInt8(" ++ varName ++ ")"
packCFType CFInt16         varName = "idris2rc2_mkInt16(" ++ varName ++ ")"
packCFType CFInt32         varName = "idris2rc2_mkInt32(" ++ varName ++ ")"
packCFType CFInt64         varName = "idris2rc2_mkInt64(" ++ varName ++ ")"
packCFType CFUnsigned64    varName = "idris2rc2_mkBits64(" ++ varName ++ ")"
packCFType CFUnsigned32    varName = "idris2rc2_mkBits32(" ++ varName ++ ")"
packCFType CFUnsigned16    varName = "idris2rc2_mkBits16(" ++ varName ++ ")"
packCFType CFUnsigned8     varName = "idris2rc2_mkBits8(" ++ varName ++ ")"
packCFType CFString        varName = "idris2rc2_mkString(" ++ varName ++ ")"
packCFType CFDouble        varName = "idris2rc2_mkDouble(" ++ varName ++ ")"
packCFType CFChar          varName = "idris2rc2_mkChar((unsigned char)" ++ varName ++ ")"
-- An `Integer`-returning `%foreign` call passes a fresh
-- `IDRIS2RC2_Integer`'s own `mpz_t` as an extra leading out-parameter,
-- GMP's own `rop`-first convention (`mpz_add(rop, op1, op2)`), so a
-- declaration binds straight onto a real GMP function. `varName` names
-- that `IDRIS2RC2_Integer *`; packing only normalizes it to an immediate
-- when it fits (doc/immediate-ints.md).
packCFType CFInteger       varName = "idris2rc2_integerNormalize(" ++ varName ++ ")"
packCFType CFPtr           varName = "idris2rc2_mkPtr(" ++ varName ++ ")"
packCFType CFGCPtr         varName = "idris2rc2_mkGCPointer(" ++ varName ++ ", NULL)"
packCFType CFBuffer        varName = "idris2rc2_mkBuffer(" ++ varName ++ ")"
packCFType CFWorld         _       = "(IDRIS2RC2_Value *)NULL"
packCFType (CFIORes x)     varName = packCFType x varName
packCFType (CFStruct x xs) varName = "idris2rc2_mkPtr(" ++ varName ++ ")"
packCFType (CFUser x xs)   varName = varName
packCFType CFForeignObj    varName = varName
-- No `CFFun` case: a `%foreign` declaration's own return type is
-- rejected well before Emit ever runs if its peeled type is `CFFun`
-- (`Compiler.RC2.RC`'s own `checkForeignReturn`) -- there is no
-- working C shape for this. Falls
-- through to the catch-all below, same as any other genuinely
-- unreachable `CFType`.
packCFType n _ = assert_total $ idris_crash ("INTERNAL ERROR: Unknown FFI type in rc2 backend: " ++ show n)

||| Every `CFStruct` reachable inside a `%foreign` def's own argument/
||| return `CFType`s, by struct name, keyed the first time each name is
||| seen (later re-occurrences of the same name are assumed identical,
||| matching upstream's own Chez backend -- see
||| doc/c-struct-support.md's "Part B"). Recurses into `CFIORes`/
||| `CFFun`, and into a `CFStruct`'s own field types too (a field can
||| itself be a nested struct pointer). Direct algorithmic port of
||| Chez's own `mkStruct`/`Structs` (`Compiler/Scheme/Chez.idr`),
||| rewritten in rc2's own idiom -- a `SortedMap` built via `foldl`
||| instead of a `List String` `Ref` threaded through Scheme-code
||| generation, since there's no Scheme code to emit here.
export
covering
collectStructDefs : CFType -> SortedMap String (List (String, CFType)) -> SortedMap String (List (String, CFType))
collectStructDefs (CFStruct n flds) acc =
    if isJust (lookup n acc)
       then acc
       else foldl (\acc', (_, ty) => collectStructDefs ty acc') (insert n flds acc) flds
collectStructDefs (CFIORes t) acc = collectStructDefs t acc
collectStructDefs (CFFun a b) acc = collectStructDefs b (collectStructDefs a acc)
collectStructDefs _ acc = acc

