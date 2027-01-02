module IncMain

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- No prelude: an incremental build links only modules built with `--inc rc2`.
import Builtin
import PrimIO

fromString : String -> String
fromString s = s

%foreign "C:puts,libc 6"
prim__puts : String -> PrimIO Int

%foreign "C:rand,libc 6"
prim__rand : PrimIO Int

-- CSE names the end of `greet`, which no other function has: in one module a
-- single use is enough.
%noinline
greet : String -> PrimIO Int
greet name w = case prim__puts name w of
  MkIORes _ w1 => case prim__puts "b" w1 of
    MkIORes _ w2 => prim__puts "c" w2

-- Two draws from equal definitions.
left, right : Int
left = unsafePerformIO (fromPrim prim__rand)
right = unsafePerformIO (fromPrim prim__rand)

draws : Int -> Int -> String
draws x y = case prim__eq_Int x y of
  0 => "two draws"
  _ => "one draw"

main : IO Int
main = io_bind (fromPrim (greet "x"))
         (\_ => io_bind (fromPrim (greet "y"))
                  (\_ => fromPrim (prim__puts (draws left right))))
