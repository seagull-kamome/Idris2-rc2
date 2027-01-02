module Test119FFINoRefc.FFIInteger

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Regression test for TODO.md's "`Integer` (`CFInteger`) has no
-- `%foreign` codegen support at all": a `%foreign` declaration with an
-- `Integer` argument used to crash rc2's own codegen outright
-- ("INTERNAL ERROR: Unknown FFI type in rc2 backend: Integer").
-- `Compiler.RC2.EmitUtil`'s `extractValue` now hands a real GMP
-- function `IDRIS2RC2_Integer`'s own embedded `mpz_t` directly (no
-- copy, no truncation) -- confirmed here with values well outside
-- `Int`'s 64-bit range, both positive and negative, by round-tripping
-- through a real `mpz_get_str` on the C side and comparing against
-- Idris's own `show` of the exact same value.
--
-- Also covers `Integer` (`CFInteger`) as a `%foreign` RETURN type
-- (formerly a separate Test55FFIIntegerReturn.idr, merged in below):
-- such a declaration now compiles to a call with an extra, implicit
-- *leading* `mpz_t` out-parameter (a freshly allocated
-- `IDRIS2RC2_Integer`'s own embedded state) rather than assigning from
-- a nonexistent C-level return value -- matching every real GMP API's
-- own out-parameter convention exactly, `rop` always first
-- (`mpz_add(rop, op1, op2)`, `mpz_set_str(rop, str, base)`, etc. --
-- none of them return one), so a declaration can bind directly to a
-- real GMP function's own signature with no wrapper of its own needed.
-- `Compiler.RC2.Emit` has two independent call-emission paths that
-- both needed this (`emitGenericForeignWrapper`'s own hand-rolled
-- logic for the always-Boxed wrapper, and `ffiRawCall`, shared by
-- `Compiler.RC2.Opts.DualABI`'s Stage 5 inline splice) -- exercised here via
-- two declarations, one all-Boxed (never DualABI-eligible, so only
-- ever compiled through `emitGenericForeignWrapper`) and one with a
-- native `Int` argument alongside the `Integer` one (DualABI-eligible,
-- so its own non-tail call sites below go through the inline path
-- instead) -- each in both a plain and a `PrimIO`-wrapped form, to
-- cover both of `Emit.idr`'s own new `CFInteger`/`CFIORes CFInteger`
-- branches in each path. Reuses this file's own `bigValue` above
-- (well outside `Int`'s 64-bit range) rather than redefining an
-- identical constant.

%foreign "C:idris2rc2_test54_toDecimalString,libc,Test54FFIInteger.h"
prim__integerToDecimal : Integer -> String

%foreign "C:idris2rc2_test55_fromDecimalString,libc,Test54FFIInteger.h"
prim__integerFromString : String -> Integer

%foreign "C:idris2rc2_test55_fromDecimalStringIO,libc,Test54FFIInteger.h"
prim__integerFromStringIO : String -> PrimIO Integer

%foreign "C:idris2rc2_test55_addInt,libc,Test54FFIInteger.h"
prim__integerAddInt : Integer -> Int -> Integer

%foreign "C:idris2rc2_test55_addIntIO,libc,Test54FFIInteger.h"
prim__integerAddIntIO : Integer -> Int -> PrimIO Integer

-- Integer results (`$r`, the mpz_t out-parameter of the result) and
-- arguments, bound straight to GMP functions. The `C:` twins take the
-- out-parameter as a leading argument, as every `C:` Integer result does.
%foreign "CExpr:mpz_add($r, $1, $2),libgmp,gmp.h"
         "C:idris2rc2_test128_gmpadd,libc,Test54FFIInteger.h"
prim__gmpAdd : Integer -> Integer -> Integer

%foreign "CExpr:mpz_mul($r, $1, $2),libgmp,gmp.h"
         "C:idris2rc2_test128_gmpmul,libc,Test54FFIInteger.h"
prim__gmpMul : Integer -> Integer -> Integer

%foreign "CExpr:mpz_sub($r, $1, $2),libgmp,gmp.h"
         "C:idris2rc2_test128_gmpsub,libc,Test54FFIInteger.h"
prim__gmpSub : Integer -> Integer -> Integer

%foreign "CExpr:mpz_set_si($r, (long)($1)),libgmp,gmp.h"
         "C:idris2rc2_test128_gmpfromint,libc,Test54FFIInteger.h"
prim__gmpFromInt : Int -> Integer

%foreign "CExpr:mpz_pow_ui($r, $1, (unsigned long)($2)),libgmp,gmp.h"
         "C:idris2rc2_test128_gmppow,libc,Test54FFIInteger.h"
prim__gmpPow : Integer -> Int -> Integer

%foreign "CExpr:mpz_set_ui($r, 42),libgmp,gmp.h"
         "C:idris2rc2_test128_gmp42,libc,Test54FFIInteger.h"
prim__gmp42 : PrimIO Integer

%foreign "CExpr:mpz_add($r, $1, $2),libgmp,gmp.h"
         "C:idris2rc2_test128_gmpadd,libc,Test54FFIInteger.h"
prim__gmpAddIO : Integer -> Integer -> PrimIO Integer

-- A repeated $r, one of them not the first argument.
%foreign "CExpr:(mpz_set_si($r, 3), mpz_mul($r, $1, $r), mpz_add_ui($r, $r, 1)),libgmp,gmp.h"
         "C:idris2rc2_test128_gmp3x1,libc,Test54FFIInteger.h"
prim__gmp3x1 : Integer -> Integer

-- A value-returning GMP function: Int result, Integer argument.
%foreign "CExpr:mpz_sgn($1),libgmp,gmp.h"
         "C:idris2rc2_test128_gmpsgn,libc,Test54FFIInteger.h"
prim__gmpSgn : Integer -> Int

apply2g : (Integer -> Integer -> Integer) -> Integer -> Integer
apply2g f x = f x 7

bigValue : Integer
bigValue = 123456789012345678901234567890

export
run : IO ()
run = do
    printLn (prim__integerToDecimal bigValue == show bigValue)
    printLn (prim__integerToDecimal (negate bigValue) == show (negate bigValue))
    putStrLn (prim__integerToDecimal bigValue)
    -- absorbed from former Test55FFIIntegerReturn
    printLn (prim__integerFromString "123456789012345678901234567890" == bigValue)
    fromStringIO <- primIO (prim__integerFromStringIO "123456789012345678901234567890")
    printLn (fromStringIO == bigValue)

    printLn (prim__integerAddInt bigValue 42 == bigValue + 42)
    addIntIO <- primIO (prim__integerAddIntIO bigValue 42)
    printLn (addIntIO == bigValue + 42)

    -- Integer results through `$r`: immediates, heap Integers, negatives,
    -- and results that fall back into the immediate range.
    let big = bigValue
    let edge = 4611686018427387904 -- 2^62, the first heap Integer
    printLn (prim__gmpAdd 20 22, prim__gmpAdd (-5) 3)
    printLn (prim__gmpMul 6 7, prim__gmpSub 3 10)
    printLn (prim__gmpAdd big big == big * 2, prim__gmpAdd big big)
    printLn (prim__gmpMul big (negate big) == negate (big * big))
    printLn (prim__gmpSub big big == 0, prim__gmpSub big (big + 1))
    printLn (prim__gmpAdd edge edge, prim__gmpSub (prim__gmpAdd edge edge) edge == edge)
    printLn (prim__gmpAdd (negate edge) (negate edge) - 1)
    printLn (prim__gmpFromInt 5, prim__gmpFromInt (-9223372036854775807))
    printLn (prim__gmpPow 2 100, prim__gmpPow big 0, prim__gmpPow (-3) 3)
    printLn (prim__gmpPow big 3 == big * big * big)
    s <- primIO prim__gmp42
    printLn s
    t <- primIO (prim__gmpAddIO big s)
    printLn (t == big + 42)
    printLn (prim__gmp3x1 big == 3 * big + 1, prim__gmp3x1 (-4))
    printLn (prim__gmpSgn big, prim__gmpSgn (negate big), prim__gmpSgn 0, prim__gmpSgn (-7))

    -- Integer declarations used as values (generic wrapper), also run
    -- on heap Integers.
    printLn (apply2g prim__gmpAdd big == big + 7)
    printLn (map (\f => apply2g f 10) [prim__gmpAdd, prim__gmpMul, prim__gmpSub])
    printLn (map (\f => apply2g f big == apply2g f big) [prim__gmpMul])
    let go : Integer -> Nat -> Integer
        go acc Z = acc
        go acc (S k) = go (prim__gmpMul (prim__gmpAdd acc 1) 3) k
    printLn (go 0 40)
