module CNames

-- `Emit.Util.cName` (rc2/doc/c-names.md): how some names are written, and that no two of all the
-- short names have one C name. The short names are made from pieces that used to run together: a
-- symbol and its word, `_`, a digit, a capital, a character and its code.

import Compiler.RC2.Emit.Util

import Core.Name
import Core.Name.Namespace

import Data.List
import Data.SortedMap
import Data.String

%default covering

basic, field : String -> Name
basic = UN . Basic
field = UN . Field

-- Every string of at most `n` pieces.
strings : Nat -> List String
strings Z = [""]
strings (S n) = "" :: [ p ++ rest | p <- ["f", "P", "_", "'", "0", "tick", "minus", "u3042", "あ", "-", "+"], rest <- strings n ]

startsAs : (Char -> Bool) -> String -> Bool
startsAs ok s = case strM s of
    StrCons c _ => ok c
    StrNil => False

letter : Char -> Bool
letter c = isAlpha c || c == '_' || c > chr 160

isIdent, isPart : String -> Bool
isIdent s = startsAs letter s && all (\c => letter c || isDigit c || c == '\'') (unpack s)
isPart s = isIdent s && startsAs (\c => isUpper c || c > chr 160) s

names : List Name
names = do
    s <- filter (startsAs (not . isDigit)) (strings 2)
    [basic s, MN s 0, MN s 10] ++ (if isIdent s then [field s] else [])

spaces : List Namespace
spaces = let parts = filter isPart (strings 2) in
    map (unsafeFoldNamespace . singleton) parts ++ [ unsafeFoldNamespace [q, p] | p <- filter isPart (strings 1), q <- parts ]

clashes : SortedMap String Name -> List Name -> List (Name, Name)
clashes _ [] = []
clashes seen (n :: ns) = case lookup (cName n) seen of
    Just m => if m == n then clashes seen ns else (m, n) :: clashes seen ns
    Nothing => clashes (insert (cName n) n seen) ns

export
cNames : IO ()
cNames = do
    putStrLn "-- cName: how a name is written in C"
    for_ [ inMain (basic "f"), inMain (basic "f'"), inMain (basic "f_tick"), inMain (MN "f" 0), inMain (basic "f_0")
         , inMain (basic "-"), inMain (basic "__"), inMain (field "x"), inMain (basic "fé"), inMain (basic "あ"), inMain (basic "u3042")
         , NS (mkNamespace "A.B") (basic "g"), NS (mkNamespace "A_B") (basic "g"), NS (mkNamespace "A") (basic "B_g")
         , NS (mkNamespace "A") (basic "B'"), NS (mkNamespace "A.B") (basic "tick")
         , MN "idris2rc2_worker_Main_f__0" 3, basic "a_c_function" ] $ \n => putStrLn (show n ++ " = " ++ cName n)
    let all' = [ NS ns n | ns <- spaces, n <- names ]
    putStrLn $ show (length all') ++ " short names"
    for_ (clashes empty all') $ \(m, n) => putStrLn (show m ++ " and " ++ show n ++ " are both " ++ cName n)
  where
    inMain : Name -> Name
    inMain = NS (mkNamespace "Main")
