module Test238CNames.Report

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

import Builtin
import PrimIO
import Test238CNames.Names

fromString : String -> String
fromString s = s

%foreign "C:puts,libc 6"
prim__puts : String -> PrimIO Int

say : String -> IO ()
say s = io_bind (fromPrim (prim__puts s)) (\_ => io_pure ())

then_ : IO () -> IO () -> IO ()
then_ a b = io_bind a (\_ => b)

both : Two -> IO ()
both (MkTwo a b) = then_ (say (a "x")) (say (b "x"))

%foreign "C:abs,libc 6"
prim__abs : Int -> PrimIO Int

-- Made from a number only known when the program runs, and every function below is used twice, or it
-- would be evaluated or inlined away.
words : Int -> Words
words 0 = None
words n = Some "a" (words (prim__sub_Int n 1))

export
report : IO ()
report = io_bind (fromPrim (prim__abs 2)) (\n => let ws = words n in
  then_ (both (MkTwo (f' ws) (f' (Some "b" ws)))) (
  then_ (both (MkTwo (f_tick ws) (f_tick (Some "b" ws)))) (
  then_ (both (MkTwo (f_0 ws) (f_0 (Some "b" ws)))) (
  then_ (both (MkTwo (f_1 ws) (f_1 (Some "b" ws)))) (
  then_ (both (MkTwo (f_2 ws) (f_2 (Some "b" ws)))) (
  then_ (both (MkTwo (f_3 ws) (f_3 (Some "b" ws)))) (
  then_ (both (MkTwo (f_4 ws) (f_4 (Some "b" ws)))) (
  then_ (both (MkTwo (P_Q.g ws) (P_Q.g (Some "b" ws)))) (
  then_ (both (MkTwo (P.Q.g ws) (P.Q.g (Some "b" ws)))) (
  then_ (both (MkTwo (あ ws) (あ (Some "b" ws)))) (
  then_ (both (MkTwo (u3042 ws) (u3042 (Some "b" ws)))) (
  both (f ws "y")))))))))))))
