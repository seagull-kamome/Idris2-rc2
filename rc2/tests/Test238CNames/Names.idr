module Test238CNames.Names

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- No prelude: an incremental build links only modules built with `--inc rc2`.
import Builtin
import PrimIO

fromString : String -> String
fromString s = s

public export
data Words = None | Some String Words

public export
data Two = MkTwo (String -> String) (String -> String)

export %noinline
f' : Words -> String -> String
f' None acc = acc
f' (Some w ws) acc = f' ws (prim__strAppend (prim__strAppend acc "'") w)

export %noinline
f_tick : Words -> String -> String
f_tick None acc = acc
f_tick (Some w ws) acc = f_tick ws (prim__strAppend (prim__strAppend acc "_tick") w)

-- Its two lambdas are functions of their own, named after it and a number.
export %noinline
f : Words -> String -> Two
f ws y = MkTwo (\x => f' ws (prim__strAppend x y)) (\x => f_tick ws (prim__strAppend y x))

export %noinline
f_0 : Words -> String -> String
f_0 None acc = acc
f_0 (Some w ws) acc = f_0 ws (prim__strAppend (prim__strAppend acc "0") w)

export %noinline
f_1 : Words -> String -> String
f_1 None acc = acc
f_1 (Some w ws) acc = f_1 ws (prim__strAppend (prim__strAppend acc "1") w)

export %noinline
f_2 : Words -> String -> String
f_2 None acc = acc
f_2 (Some w ws) acc = f_2 ws (prim__strAppend (prim__strAppend acc "2") w)

export %noinline
f_3 : Words -> String -> String
f_3 None acc = acc
f_3 (Some w ws) acc = f_3 ws (prim__strAppend (prim__strAppend acc "3") w)

export %noinline
f_4 : Words -> String -> String
f_4 None acc = acc
f_4 (Some w ws) acc = f_4 ws (prim__strAppend (prim__strAppend acc "4") w)

namespace P_Q
  export %noinline
  g : Words -> String -> String
  g None acc = acc
  g (Some w ws) acc = Names.P_Q.g ws (prim__strAppend (prim__strAppend acc "(P_Q)") w)

namespace P
  namespace Q
    export %noinline
    g : Words -> String -> String
    g None acc = acc
    g (Some w ws) acc = Names.P.Q.g ws (prim__strAppend (prim__strAppend acc "(P.Q)") w)


export %noinline
あ : Words -> String -> String
あ None acc = acc
あ (Some w ws) acc = あ ws (prim__strAppend (prim__strAppend acc "(a)") w)

export %noinline
u3042 : Words -> String -> String
u3042 None acc = acc
u3042 (Some w ws) acc = u3042 ws (prim__strAppend (prim__strAppend acc "(u3042)") w)
