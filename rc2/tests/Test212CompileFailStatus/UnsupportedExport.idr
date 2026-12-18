-- rc2 throws an error while generating C: %export does not take a List.
module UnsupportedExport

%export "C:idris2rc2_test_unsupported_export"
count : List Int -> Int
count xs = cast (length xs)

main : IO ()
main = printLn (count [1, 2])
