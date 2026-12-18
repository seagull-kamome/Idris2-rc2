-- rc2 generates C, and the C compiler rejects it: no header declares the
-- foreign function.
module MissingCFunction

%foreign "C:idris2rc2_test_no_such_function,libidris2rc2_test_none"
prim__missing : Int -> Int

main : IO ()
main = printLn (prim__missing 1)
