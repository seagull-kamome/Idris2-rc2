-- A program that compiles: idris2-rc2 exits 0 on it. check.sh compiles the
-- two that do not (UnsupportedExport.idr, MissingCFunction.idr) and wants a
-- nonzero exit status from each.
module Main

main : IO ()
main = putStrLn "compiled"
