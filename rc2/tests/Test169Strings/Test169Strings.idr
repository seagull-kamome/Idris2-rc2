module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- String edge cases checked against a saved output: embedded NUL, invalid UTF-8, the buffer size at the largest length and a part outside the String.
-- Each section is a formerly separate test kept verbatim as its own
-- module (its `main` renamed `run`); see rc2/tests/README.md.

import Test169Strings.StringNul
import Test169Strings.Utf8Invalid
import Test169Strings.StrBufLen
import Test169Strings.SubstrRange

main : IO ()
main = do
    StringNul.run
    Utf8Invalid.run
    StrBufLen.run
    SubstrRange.run
