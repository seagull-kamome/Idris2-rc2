module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Regression test for Language.RCExpr.{AST,Lexer,Parser}: parses a
-- hand-written `.rcexpr` sample covering the awkward shapes actually
-- found while building this parser against real `--directive
-- dumprcexpr` output from rc2's own refc-suite (see the parser's own
-- module note for the full rationale of each). Each of these was a
-- real parse failure (or, for the `dup vN xM` case, a silent
-- miscount) this test now pins down as a regression:
--   - `dup vN xM` -- the count is glued onto `x` as one token
--     (`x2`, not `x` then `2`); reading it as two separate tokens
--     silently undercounted every multi-dup by its own extra amount.
--   - `#Name@tag(args)` (`RCConstCon`) -- recursive, `(`/`)` nested
--     with the outer list's own `[`/`]`.
--   - `#'"'` -- a `Show Char` constant whose own character is `"`
--     itself; naively lexed, the `"` looks like the start of a
--     quoted string.
--   - `Prelude.Types.SnocList.(<>>)` -- an operator's own namespaced
--     display, syntactically identical up to the `(` to a
--     `RCConstCon`'s own args list.
--   - `Prelude.Show.(show_Show_(List $a))` -- the same, with the
--     parentheses nested (an interface method implementation's name).
--   - `Idris.Pretty.prettyPrec_Pretty_IdrisSyntax_(PBinder' KindedName)`
--     -- parentheses glued onto the middle of a name, not after a `.`.
--   - `bufferData'` -- an ordinary identifier with a trailing prime.
--   - `Foo.Bar at Foo:1:1--2:2` -- `Core.Name`'s own `Show` can
--     suffix a display name with source-location text.
--   - `callFFIInline`'s own `ret= IORes String` -- `CFType`'s own
--     `Show` is not always a single bare word.
--   - `structGet v . f ( struct tm )` -- a struct known by its tag
--     (`externStruct=struct tm`) has a space in its name.
--   - `neg Double`/`op_strcons`/`==Int` -- a `PrimFn`'s own `Show` is
--     sometimes two words, sometimes glued to its type, never
--     predictable from the keyword alone.
--   - `case #1 of` -- a constant scrutinee: a number read as words
--     took the `of` too.
--   - `#'-'` beside `#"-"` -- a `Char` constant and a one-character
--     `String` stay apart (both were once read back as `"-"`).

import Language.RCExpr.AST
import Language.RCExpr.Parser
import Data.List

sample : String
sample = """
def Main.example  (fun args= ["v2:Boxed"] ret= Boxed)
  let v10 : Boxed =
    #_builtin.CONS@Just 1([#Prelude.Interfaces.MkMonad@Just 0([#{{csegen:1}:0}/1~closure]), #7])
  dup v10 x3
  let v9 : Boxed =
    op neg Double [#1.5]
  let v8 : Boxed =
    op op_strcons [#'"', v2]
  let v7 : Boxed =
    op ==Int [#1, #2]
  let v6 : Boxed =
    call Prelude.Types.SnocList.(<>>) [v10, v9]
  let v5 : Boxed =
    call Data.Buffer.bufferData' [v6]
  let v4 : Boxed =
    callFFIInline ["scheme:blodwen-arg", "C:foo"] [Int, %World] -> IORes String postDrop= [] [v5, v2]
  case v10 of
    Foo.Bar at Foo:1:1--2:2 [record] tag= Just 0 args= [v3, _] ->
      dup v3
      drop [v10]
      v3
    _ ->
      drop [v10]
      v4

def Main.emptyCon  (con tag= Nothing arity= 0 newtype= Nothing)

def Main.foreignStub  (foreign scheme:blodwen-noop [] -> Unit)

def Main.nestedOp  (fun args= ["v1:Boxed"] ret= Boxed)
  call Prelude.Show.(show_Show_(List $a)) [v1]

def Main.midParen  (fun args= ["v1:Boxed"] ret= Boxed)
  call Idris.Pretty.prettyPrec_Pretty_IdrisSyntax_(PBinder' KindedName) [v1]

def Main.spacedStruct  (fun args= ["v1:Boxed"] ret= Boxed)
  let v2 : Boxed =
    structGet v1 . tm_year ( struct tm )
  v2

def Main.spacedStructSet  (fun args= ["v1:Boxed", "v2:Boxed"] ret= Boxed)
  let v3 : Boxed =
    structSet v1 . tm_mday ( struct tm ) = v2 postDrop= [v2]
  v3

def Main.holed  (fun args= ["v1:Boxed", "v2:Boxed"] ret= Boxed)
  let v3 : Native Int =
    hole v1 . 1
  let v4 : Boxed =
    fill v3 = v2 postDrop= []
  v1

def Main.inFrame  (fun args= ["v1:Boxed", "v2:Boxed"] ret= Boxed)
  let v3 : Boxed =
    stackcon _builtin.CONS [cons] tag= 1 [v1, v2]
  v3

def Main.immCase  (fun args= ["v1:Boxed"] ret= Boxed)
  case v1 of
    u: 1 ->
      #1
    u: ' ' ->
      #2
    7 ->
      #3
    _ ->
      #4

def Main.constScrutinee  (fun args= [] ret= Boxed)
  case #1 of
    1 ->
      call Main.f [#'-', #"-"]
    _ ->
      #2

def Main.joined  (fun args= ["v1:Boxed", "v2:Boxed"] ret= Boxed)
  join j0 ["v10:Boxed", "v11:Native Int"]
  case v1 of
    1 ->
      jump j0 [v2, #3]
    _ ->
      jump j0 [v1, #4]
  at j0 ->
    v10

def Main.lent  (fun args= ["v1:Borrowed", "v2:Boxed"] ret= Native Bits8 worker=True)
  let v3 : Borrowed =
    v1
  callRep Main.f ["Borrowed", "Borrowed"] -> Native Bits8 postDrop= [v2] [v3, v2]
"""

main : IO ()
main = case parseProgram sample of
    Left err => putStrLn ("PARSE ERROR: " ++ show err)
    Right prog => do
        printLn (length prog == 13)
        traverse_ (\d => case lookup d prog of
                              Just (RCFun _ _ _ (RCall _ n _)) => putStrLn n
                              _ => putStrLn (d ++ " not found or not a single call"))
                  ["Main.nestedOp", "Main.midParen"]
        -- `u:` marks an alt constant of an always-unboxed type
        -- (`Compiler.RC2.Pretty.immediateMark`); it stays in the text.
        case lookup "Main.immCase" prog of
             Just (RCFun _ _ _ (RConstCaseNode _ alts _)) => printLn (map constVal alts)
             _ => putStrLn "Main.immCase not found or not a constant case"
        -- `structGet v . f ( struct tm )`: a struct known by its tag has a
        -- space in its name, which is read as words between the parens.
        case lookup "Main.spacedStruct" prog of
             Just (RCFun _ _ _ (RLetIn _ _ (RStructGetNode _ f _) _)) => putStrLn f
             _ => putStrLn "Main.spacedStruct not found or not a structGet"
        case lookup "Main.spacedStructSet" prog of
             Just (RCFun _ _ _ (RLetIn _ _ (RStructSetNode _ f _ pd) _)) => putStrLn (f ++ " " ++ show (length pd))
             _ => putStrLn "Main.spacedStructSet not found or not a structSet"
        -- `hole`/`fill`: a hole's address, and the store through it.
        case lookup "Main.holed" prog of
             Just (RCFun _ _ _ (RLetIn _ _ (RHoleNode c f) (RLetIn _ _ (RFillNode h v _) _))) =>
                 putStrLn (show c ++ " " ++ show f ++ " " ++ show h ++ " " ++ show v)
             _ => putStrLn "Main.holed not found or not a hole and a fill"
        -- `stackcon`: a constructor in the frame, its tag a plain number.
        case lookup "Main.inFrame" prog of
             Just (RCFun _ _ _ (RLetIn _ _ (RStackConNode n t fs) _)) => putStrLn (n ++ " " ++ t ++ " " ++ show (length fs))
             _ => putStrLn "Main.inFrame not found or not a stackcon"
        -- `case #1 of`: the scrutinee one constant; a Char apart from a String.
        case lookup "Main.constScrutinee" prog of
             Just (RCFun _ _ _ (RConstCaseNode sc [MkRConstAlt _ (RCall _ _ args)] _)) => printLn (sc :: args)
             _ => putStrLn "Main.constScrutinee not found or not a constant case"
        -- `join`: the scope at its own depth, then `at jN ->` and the body.
        case lookup "Main.joined" prog of
             Just (RCFun _ _ _ (RJoinNode l ps (RConstCaseNode _ [MkRConstAlt _ (RJumpNode l2 as)] _) (RV _))) =>
                 putStrLn (l ++ " " ++ show (length ps) ++ " " ++ l2 ++ " " ++ show as)
             _ => putStrLn "Main.joined not found or not a join"
        -- A borrowed parameter is not Boxed: its reference is the caller's.
        case lookup "Main.lent" prog of
             Just (RCFun [(1, NativeRep n), (2, Boxed)] _ _ (RLetIn 3 (NativeRep m) _ (RCallRep _ _ [RVar 2] _))) =>
                 putStrLn (n ++ " " ++ m)
             _ => putStrLn "Main.lent not found or not a borrowed call"
        case lookup "Main.example" prog of
             Just (RCFun _ _ _ body) => case body of
                 RLetIn 10 Boxed _ (RDupNode (RVar 10) 3 rest) => printLn (checkRest rest)
                 _ => putStrLn ("unexpected body shape: " ++ show (describeTop body))
             _ => putStrLn "Main.example not found or not a RCFun"
  where
    describeTop : RCExp -> String
    describeTop (RLetIn v _ _ _) = "RLetIn v" ++ show v
    describeTop (RDupNode _ _ _) = "RDupNode"
    describeTop _ = "other"
    -- Just confirms the rest of the body parsed into *some* RLetIn
    -- chain ending in a RConCaseNode -- the point of this test is
    -- that parsing succeeds and the dup count came through as 3, not
    -- a full structural re-check of every downstream node (those are
    -- exercised by simply not crashing/erroring above).
    checkRest : RCExp -> Bool
    checkRest (RLetIn _ _ _ next) = checkRest next
    checkRest (RConCaseNode (RVar 10) _ (Just _)) = True
    checkRest _ = False
