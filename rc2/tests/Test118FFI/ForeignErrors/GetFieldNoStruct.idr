module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Must fail to compile with the message in GetFieldNoStruct.err (checked by
-- ../check.sh); never imported by Test118FFI.

import System.FFI

-- "ghost" appears in no %foreign signature.
Ghost : Type
Ghost = Struct "ghost" [("x", Int)]

peek : Ghost -> Int
peek g = getField g "x"

main : IO ()
main = printLn (peek (believe_me ()))
