module Main

-- Tests of the compiler package itself, on `RCExp` built by hand: shapes of a `case` that no program of the
-- test suite produces (the `IOHashMap` program that once did no longer reaches them).
-- `RConCase`/`RConstCase` carry a proof that the case has an alternative, so `mkConCase`/`mkConstCase` are how
-- a case is built from a list of unknown length: no alternative and no default is a crash, no alternative and
-- a default is that default. A struct worker is as wide as the widest constructor it returns, so the `case`
-- over its result has no use for an alternative with more fields: `structCase` leaves it out, and
-- `structSites` (`DualABI`, the pass that rewrites such a `case`) builds its case with it. `namedFold` is given the
-- shapes the inlining does not make: a name hidden by a lambda, a `let` or an alternative, and constants it
-- must not fold. `contextSites` (`ClosureCtx`) is given a wrapper, which no body reaching it has today: its
-- rewrite walks every child, so a self call under one must make the function ineligible. `CNames` tests the C
-- names of Idris names. Run by `run.sh`;
-- the output is compared with `unit.expected`.

import CNames
import Refs
import Compiler.RC2.Opts.ClosureCtx
import Compiler.RC2.Opts.CmpMerge
import Compiler.RC2.Opts.DualABI
import Compiler.RC2.ForeignDivert
import Compiler.RC2.Opts.NamedFold
import Compiler.RC2.RCExp
import Compiler.RC2.Opts.Sink
import Compiler.RC2.Util

import Core.CompileExpr
import Core.Core
import Core.TT

import Data.List
import Data.List1
import Data.Maybe
import Data.Nat
import Data.SortedMap
import Data.SortedSet
import Data.String
import Data.Vect

value : Int -> RCExp
value n = RPrimVal EmptyFC (I n)

local : Int -> RCLocal
local i = RCLoc (MkLocalId i)

-- An alternative of the constructor `name`, with `k` fields, whose body is the value `tag`.
alt : String -> Int -> Nat -> RConAlt
alt name tag k = MkRConAlt (UN (Basic name)) DATACON (Just tag) (Data.List.take k (map MkLocalId [1, 2, 3, 4, 5, 6, 7, 8])) (value tag)

-- The same, with the body `body` (field 1 is `local 1`).
altWith : String -> Int -> Nat -> RCExp -> RConAlt
altWith name tag k body = MkRConAlt (UN (Basic name)) DATACON (Just tag) (Data.List.take k (map MkLocalId [1, 2, 3, 4, 5, 6, 7, 8])) body

constAltWith : Int -> RCExp -> RConstAlt
constAltWith n body = MkRConstAlt (I n ::: []) body

constAlt : Int -> RConstAlt
constAlt n = MkRConstAlt (I n ::: []) (value n)

sc : RCLocal
sc = local 100

names : List RConAlt -> String
names alts = joinBy "," (map (\(MkRConAlt n _ _ _ _) => show n) alts)

hasDefault : Maybe a -> String
hasDefault d = if isJust d then "yes" else "no"

repName : Rep -> String
repName RBoxed = "boxed"
repName (RRet n _) = "struct" ++ show n
repName _ = "other"

describe : RCExp -> String
describe (RConCase _ _ alts def) = "case [" ++ names alts ++ "] default=" ++ maybe "no" describe def
describe (RConstCase _ _ alts def) = "constcase [" ++ joinBy "," (map (\(MkRConstAlt cs _) => joinBy "|" (map show (forget cs))) alts) ++ "] default=" ++ maybe "no" describe def
describe (RCrash _ msg) = "crash: " ++ msg
describe (RPrimVal _ (I n)) = "value " ++ show n
describe (RV _ (RCLoc (MkLocalId n))) = "local " ++ show n
describe (RLet _ _ rep _ body) = "let " ++ repName rep ++ ": " ++ describe body
describe _ = "other"

check : String -> RCExp -> IO ()
check name e = putStrLn (name ++ ": " ++ describe e)

noPlan : SortedMap Name (SortedMap Int ConShape)
noPlan = Data.SortedMap.empty

noReps : SortedMap LocalId Rep
noReps = Data.SortedMap.empty

-- `structSites` on `let x = g (); <body>`, with `g` a struct worker of the Rep `rep`, or not one.
site : String -> Maybe Rep -> RCExp -> IO ()
site name rep body =
    let g = UN (Basic "g")
        ws : SortedMap Name StructWorker
        ws = maybe Data.SortedMap.empty (\r => Data.SortedMap.fromList [(g, (UN (Basic "g_worker"), [], r))]) rep
        e = RLet EmptyFC (MkLocalId 100) RBoxed (RAppName EmptyFC Nothing g []) body
    in coreRun (do v <- newRef Compiler.RC2.Util.VarId 200
                   structSites {v} ws noPlan noReps e)
               (\_ => putStrLn (name ++ ": error"))
               (\r => check name r)

dupConst : String -> List Constant -> IO ()
dupConst name cs = putStrLn (name ++ ": " ++ maybe "none" show (duplicateConst cs))

main : IO ()
main = do
  checkRefs
  putStrLn "-- mkConCase"
  check "two alts and a default" (mkConCase EmptyFC sc [alt "A" 0 1, alt "B" 1 2] (Just (value 7)))
  check "an alt, no default" (mkConCase EmptyFC sc [alt "A" 0 1] Nothing)
  check "no alt, a default" (mkConCase EmptyFC sc [] (Just (value 7)))
  check "no alt, no default" (mkConCase EmptyFC sc [] Nothing)
  putStrLn "-- mkConstCase"
  check "two alts and a default" (mkConstCase EmptyFC sc [constAlt 0, constAlt 1] (Just (value 7)))
  check "an alt, no default" (mkConstCase EmptyFC sc [constAlt 0] Nothing)
  check "no alt, a default" (mkConstCase EmptyFC sc [] (Just (value 7)))
  check "no alt, no default" (mkConstCase EmptyFC sc [] Nothing)
  putStrLn "-- structCase"
  let a = alt "A" 0 1
  let b = alt "B" 1 2
  let c = alt "C" 2 3
  check "a 1-field struct drops the 2-field alt" (structCase (RRet 1 []) EmptyFC sc [a, b] Nothing)
  check "a 2-field struct keeps both" (structCase (RRet 2 []) EmptyFC sc [a, b] Nothing)
  check "a 3-field struct: the alt of the width stays, the next is wider" (structCase (RRet 3 []) EmptyFC sc [a, c, alt "D" 3 4] Nothing)
  check "the layouts do not matter" (structCase (RRet 1 [(0, [Nothing])]) EmptyFC sc [a, b] Nothing)
  check "nothing left, a default: the default" (structCase (RRet 1 []) EmptyFC sc [b] (Just (value 7)))
  check "nothing left, no default: a crash" (structCase (RRet 1 []) EmptyFC sc [b] Nothing)
  check "no alt, a default" (structCase (RRet 1 []) EmptyFC sc [] (Just (value 7)))
  check "a default stays beside the alts that fit" (structCase (RRet 1 []) EmptyFC sc [a, b] (Just (value 7)))
  check "not a struct: every alt stays" (structCase RBoxed EmptyFC sc [a, b] Nothing)
  putStrLn "-- structSites (the call site)"
  site "a 1-field worker: the 2-field alt is left out" (Just (RRet 1 [])) (RConCase EmptyFC sc [a, b] Nothing)
  site "a 2-field worker: both stay" (Just (RRet 2 [])) (RConCase EmptyFC sc [a, b] Nothing)
  site "nothing left, a default: the default" (Just (RRet 1 [])) (RConCase EmptyFC sc [b] (Just (value 7)))
  site "nothing left, no default: a crash" (Just (RRet 1 [])) (RConCase EmptyFC sc [b] Nothing)
  site "not a struct worker: the site is left alone" Nothing (RConCase EmptyFC sc [a, b] Nothing)
  putStrLn "-- mergeCmp: the alternatives of a case that do the same"
  let v1 = value 1
  let v2 = value 2
  let reads1 = RV EmptyFC (local 1)
  let merge = \name, e => check name (mergeCmp e)
  merge "default: an alt with its body goes" (RConCase EmptyFC sc [altWith "A" 0 0 v1, altWith "B" 1 0 v2] (Just v1))
  merge "default: every alt with its body goes: the default" (RConCase EmptyFC sc [altWith "A" 0 0 v1, altWith "B" 1 0 v1] (Just v1))
  merge "default: none with its body, nothing changes" (RConCase EmptyFC sc [altWith "A" 0 0 v1, altWith "B" 1 0 v2] (Just (value 3)))
  merge "default: an alt that reads its field stays" (RConCase EmptyFC sc [altWith "A" 0 1 reads1, altWith "B" 1 0 v2] (Just reads1))
  merge "no default: two alts with a body become the default" (RConCase EmptyFC sc [altWith "A" 0 0 v1, altWith "B" 1 0 v2, altWith "C" 2 0 v1] Nothing)
  merge "no default: all alts with a body: that body" (RConCase EmptyFC sc [altWith "A" 0 0 v1, altWith "B" 1 0 v1] Nothing)
  merge "no default: the most common body, the first of equals" (RConCase EmptyFC sc [altWith "A" 0 0 v1, altWith "B" 1 0 v2, altWith "C" 2 0 v2, altWith "D" 3 0 v1, altWith "E" 4 0 (value 3)] Nothing)
  merge "no default: every body different, nothing changes" (RConCase EmptyFC sc [altWith "A" 0 0 v1, altWith "B" 1 0 v2] Nothing)
  merge "no default: alts that read their field do not move" (RConCase EmptyFC sc [altWith "A" 0 1 reads1, altWith "B" 1 1 reads1, altWith "C" 2 0 v2] Nothing)
  merge "no default: one that reads its field, two that do not" (RConCase EmptyFC sc [altWith "A" 0 1 reads1, altWith "B" 1 0 v2, altWith "C" 2 0 v2] Nothing)
  merge "const, default: an alt with its body goes" (RConstCase EmptyFC sc [constAltWith 0 v1, constAltWith 1 v2] (Just v1))
  merge "const, no default: two alts with a body become the default" (RConstCase EmptyFC sc [constAltWith 0 v1, constAltWith 1 v2, constAltWith 2 v1] Nothing)
  merge "const, no default: every body different, nothing changes" (RConstCase EmptyFC sc [constAltWith 0 v1, constAltWith 1 v2] Nothing)
  merge "a case inside an alt is merged first" (RConCase EmptyFC sc [altWith "A" 0 0 (RConstCase EmptyFC sc [constAltWith 0 v1, constAltWith 1 v1] Nothing), altWith "B" 1 0 v1] Nothing)
  putStrLn "-- mergeCmp: constant alternatives with the same body become one"
  let v3 = value 3
  merge "or: two pairs, the default stays" (RConstCase EmptyFC sc [constAltWith 0 v1, constAltWith 1 v2, constAltWith 2 v1, constAltWith 3 v2] (Just v3))
  merge "or: no default, the most common body is the default, the rest are paired" (RConstCase EmptyFC sc [constAltWith 0 v1, constAltWith 1 v2, constAltWith 2 v1, constAltWith 3 v2, constAltWith 4 v1, constAltWith 5 v2, constAltWith 6 v3] Nothing)
  merge "or: a body equal to the default is dropped, the other pair is one alt" (RConstCase EmptyFC sc [constAltWith 0 v3, constAltWith 1 v1, constAltWith 2 v1] (Just v3))
  putStrLn "-- duplicateConst (the constants of one case are pairwise different)"
  dupConst "all different" [I 1, I 2, I 3]
  dupConst "one twice" [I 1, I 2, I 1]
  dupConst "a string twice" [Str "a", Str "b", Str "a"]
  dupConst "0.0 and -0.0 are one (as in C)" [Db 0.0, Db (-0.0)]
  dupConst "an Integer and an Int are two" [BI 1, I 1]
  dupConst "no constant" []
  putStrLn "-- namedFold (shapes no program of the test suite gives it)"
  let fc = EmptyFC
  let nx : Name := UN (Basic "x")
  let ny : Name := UN (Basic "y")
  let lx : NamedCExp := NmLocal fc nx
  let ly : NamedCExp := NmLocal fc ny
  let int : Int -> NamedCExp := \n => NmPrimVal fc (I n)
  let add : NamedCExp -> NamedCExp -> NamedCExp := \a, b => NmOp fc (Add IntType) [a, b]
  let just : NamedCExp -> NamedCExp := \a => NmCon fc (UN (Basic "Just")) DATACON (Just 1) [a]
  let altJust : Name -> NamedCExp -> NamedConAlt := \v, b => MkNConAlt (UN (Basic "Just")) DATACON (Just 1) [v] b
  let f : NamedCExp := NmRef fc (UN (Basic "f"))
  let fold : String -> NamedCExp -> IO () := \name, e => putStrLn (name ++ ": " ++ show (namedFold e))
  fold "an operation on literals" (add (int 1) (int 2))
  fold "a let of a literal" (NmLet fc nx (int 1) (add lx (int 2)))
  fold "a lambda hides the name" (NmLet fc nx (int 1) (NmLam fc nx (add lx (int 2))))
  fold "an inner let hides the name" (NmLet fc nx (int 1) (NmLet fc nx (NmApp fc f [ly]) (add lx (int 2))))
  fold "an alt hides its field" (NmLet fc nx (int 1) (NmConCase fc ly [altJust nx (add lx (int 2))] Nothing))
  fold "a case on a constructor of literals" (NmConCase fc (just (int 5)) [altJust nx (add lx (int 1))] Nothing)
  fold "a case on a let of one, the let goes" (NmLet fc ny (just (int 5)) (NmConCase fc ly [altJust nx (add lx (int 1))] Nothing))
  fold "a constructor of a local is not known" (NmConCase fc (just ly) [altJust nx (add lx (int 1))] Nothing)
  fold "an alternative of another number of fields stays" (NmConCase fc (just (int 5)) [MkNConAlt (UN (Basic "Just")) DATACON (Just 1) [nx, ny] (add lx ly)] (Just (int 0)))
  fold "a case on a literal" (NmConstCase fc (int 1) [MkNConstAlt (I 0) (int 10), MkNConstAlt (I 1) (int 11)] Nothing)
  fold "no alternative: the default" (NmConstCase fc (int 5) [MkNConstAlt (I 0) (int 10)] (Just (int 12)))
  fold "no alternative and no default stays" (NmConstCase fc (int 5) [MkNConstAlt (I 0) (int 10)] Nothing)
  fold "alternatives of another type stay" (NmConstCase fc (int 1) [MkNConstAlt (I32 1) (int 11)] (Just (int 12)))
  fold "an Int 0/1 on Bool alternatives" (NmConstCase fc (int 1) [MkNConstAlt (B8 0) (int 10), MkNConstAlt (B8 1) (int 11)] Nothing)
  fold "another Int on Bool alternatives stays" (NmConstCase fc (int 2) [MkNConstAlt (B8 1) (int 11)] (Just (int 12)))
  fold "the world is not substituted" (NmLet fc nx (NmPrimVal fc WorldVal) (NmApp fc f [lx]))
  fold "a string stays bound, an operation on it folds" (NmLet fc nx (NmPrimVal fc (Str "ab")) (NmApp fc f [lx, NmOp fc StrAppend [lx, lx]]))
  fold "a Double operation stays" (NmOp fc (Mul DoubleType) [NmPrimVal fc (Db 1.5), NmPrimVal fc (Db 2.0)])
  fold "past 2^256 stays" (NmOp fc (Mul IntegerType) [NmPrimVal fc (BI 1606938044258990275541962092341162602522202993782792835301376), NmPrimVal fc (BI 1606938044258990275541962092341162602522202993782792835301376)])
  fold "a shift past 256 bits stays" (NmOp fc (ShiftL IntegerType) [NmPrimVal fc (BI 1), NmPrimVal fc (BI 300)])

  putStrLn "-- contextSites: parameter 1 of f is the context"
  let f = UN (Basic "f")
      self = \x => RAppName EmptyFC Nothing f [local 0, local x]
      ctx : String -> RCExp -> IO ()
      ctx = \name, e => putStrLn (name ++ ": " ++ maybe "ineligible" (\s => "eligible, " ++ show (length (SortedMap.toList s)) ++ " site(s)") (contextSites f 1 (MkLocalId 1) empty e))
  ctx "a self call passing the context" (self 1)
  ctx "a self call passing another local" (self 2)
  ctx "a self call passing the context, under a drop" (RDrop EmptyFC [MkLocalId 3] (self 1))
  ctx "a self call passing another local, under a drop" (RDrop EmptyFC [MkLocalId 3] (self 2))

  putStrLn "-- input-line alias selection"
  let alias = UN (Basic "readAlias")
      spec = "C:idris2_getStr,libidris2_support,idris_support.h"
      selected : List String -> List CFType -> CFType -> String
      selected = \cs, args, ret => case divertForeign alias (MkRCForeign cs args ret) of
          MkRCForeign ["RC2:idris2rc2_getStrFixed"] _ _ => "diverted"
          _ => "original"
      ioString = CFIORes CFString
  putStrLn $ selected [spec] [CFWorld] ioString
  putStrLn $ selected ["RefC:idris2_getStr,libother"] [CFWorld] ioString
  putStrLn $ selected ["C__collect_safe:idris2_getStr,libidris2_support,other.h"] [CFWorld] ioString
  putStrLn $ selected ["C:idris2_getStr"] [CFWorld] ioString
  putStrLn $ selected [spec, "RefC:readOther,libidris2_support"] [CFWorld] ioString
  putStrLn $ selected [spec, "RC2:readOther"] [CFWorld] ioString
  putStrLn $ selected ["C:idris2_getStr,libother,idris_support.h"] [CFWorld] ioString
  putStrLn $ selected ["C:idris2_getStr,libidris2_support,other.h"] [CFWorld] ioString
  putStrLn $ selected [spec] [CFInt, CFWorld] ioString
  putStrLn $ selected [spec] [CFWorld] (CFIORes CFPtr)
  putStrLn $ selected [spec] [] CFString

  putStrLn "-- genuinelyUsedR: reads under the node kinds the walk used to skip"
  let v = local 7
      readV = RV EmptyFC v
      gUsed : String -> RCExp -> IO ()
      gUsed = \name, e => putStrLn (name ++ ": " ++ (if Data.SortedSet.contains v (genuinelyUsedR e) then "used" else "not used"))
  gUsed "a join's body reads it" (RJoin EmptyFC 0 [(MkLocalId 1, RBoxed)] (RV EmptyFC (local 1)) readV)
  gUsed "a jump argument reads it" (RJump EmptyFC 0 [v])
  gUsed "a retpack field reads it" (RRetPack EmptyFC (UN (Basic "C")) 0 [v])
  gUsed "a stackcon field reads it" (RStackCon EmptyFC (UN (Basic "C")) DATACON 0 [v])
  gUsed "an ffi inline argument reads it" (RAppFFIInline EmptyFC [] [] CFInt [] [v])
  gUsed "a memoize body stays skipped, as removeVarDrop does" (RMemoize EmptyFC (UN (Basic "m")) RBoxed readV)

  cNames
