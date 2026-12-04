module Main

-- Tests of the compiler package itself, on `RCExp` built by hand: the shapes of a `case` that no Idris
-- program produces. `RConCase`/`RConstCase` carry a proof that the case has an alternative, so
-- `mkConCase`/`mkConstCase` are how a case is built from a list of unknown length: no alternative and no
-- default is a crash, no alternative and a default is that default. `structCase` is the case over the
-- result of a struct worker (`DualABI.structSites`): the alternatives the struct is too narrow for are left
-- out (a worker is as wide as the widest constructor it returns). Run by `run.sh`; the output is
-- compared with `unit.expected`.

import Compiler.RC2.DualABI
import Compiler.RC2.RCExp

import Core.CompileExpr
import Core.TT

import Data.List
import Data.Maybe
import Data.Nat
import Data.Vect

value : Int -> RCExp
value n = RPrimVal EmptyFC (I n)

-- An alternative of a constructor with `k` fields, whose body is the value `n`.
alt : String -> Int -> Nat -> RConAlt
alt name tag k = MkRConAlt (UN (Basic name)) DATACON (Just tag) (Data.List.take k (map MkLocalId [1, 2, 3, 4, 5, 6, 7, 8])) (value tag)

constAlt : Int -> RConstAlt
constAlt n = MkRConstAlt (I n) (value n)

sc : RCLocal
sc = RCLoc (MkLocalId 100)

describe : RCExp -> String
describe (RConCase _ _ alts def) = "case alts=" ++ show (length alts) ++ " default=" ++ (if isJust def then "yes" else "no")
describe (RConstCase _ _ alts def) = "constcase alts=" ++ show (length alts) ++ " default=" ++ (if isJust def then "yes" else "no")
describe (RCrash _ msg) = "crash: " ++ msg
describe (RPrimVal _ (I n)) = "value " ++ show n
describe _ = "other"

check : String -> RCExp -> IO ()
check name e = putStrLn (name ++ ": " ++ describe e)

main : IO ()
main = do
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
  let one = RRet 1 []
  let two = RRet 2 []
  let a = alt "A" 0 1
  let b = alt "B" 1 2
  check "a 1-field struct drops the 2-field alt" (structCase one EmptyFC sc [a, b] Nothing)
  check "a 2-field struct keeps both" (structCase two EmptyFC sc [a, b] Nothing)
  check "nothing left, a default: the default" (structCase one EmptyFC sc [b] (Just (value 7)))
  check "nothing left, no default: a crash" (structCase one EmptyFC sc [b] Nothing)
  check "a default stays beside the alts that fit" (structCase one EmptyFC sc [a, b] (Just (value 7)))
  check "not a struct: every alt stays" (structCase RBoxed EmptyFC sc [a, b] Nothing)
