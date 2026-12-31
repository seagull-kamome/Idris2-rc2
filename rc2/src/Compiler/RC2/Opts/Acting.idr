||| Whether evaluating an expression can have an effect: what must hold of the
||| code in front of a closure before that code may run later, with the closure.
|||
||| The world cannot say it. It is a parameter of any position, a field of a
||| result that came with a value, or gone (erased) once a call was inlined.
||| So this looks at what acts: a primitive with an effect, a foreign function
||| that gives an `IORes`, the application of an unknown closure, and a call of a
||| function that reaches one of these. A function that is not in the program at
||| hand (an import, in a build by modules) may do anything.
|||
||| Something acts only when it is handed the world. A constant that is not the
||| world, a machine number, and a local that is also compared, computed with or
||| branched on as a constant is not one, so a call with only such arguments
||| does not act, whatever it calls.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.Opts.Acting

import Compiler.RC2.Emit.Util
import Compiler.RC2.RCExp
import Compiler.RC2.Util

import Core.CompileExpr
import Core.Name
import Core.TT

import Data.List1
import Data.SortedMap
import Data.SortedSet
import Data.Vect

%default covering

||| `first` and all that call one of them, directly or not.
reaching : SortedMap Name (List Name) -> (first : List Name) -> SortedSet Name
reaching callers first = go (fromList first) first
  where
    go : SortedSet Name -> List Name -> SortedSet Name
    go seen [] = seen
    go seen (n :: ns) =
        let new = filter (\c => not (contains c seen)) (fromMaybe [] (lookup n callers))
        in go (foldl (flip insert) seen new) (new ++ ns)

||| The functions of a program that cannot act, from what each may do itself:
||| `Nothing` for an effect of its own, else the functions that it calls.
quietOf : List (Name, Maybe (List Name)) -> SortedSet Name
quietOf defs =
    let known : SortedSet Name := fromList (map fst defs)
        callers : SortedMap Name (List Name)
            := foldl (\acc, (n, cs) => foldl (\m, c => insertWith (++) c [n] m) acc (fromMaybe [] cs)) SortedMap.empty defs
        first = mapMaybe (\(n, cs) => case cs of
                                          Nothing => Just n
                                          Just ns => if all (\c => contains c known) ns then Nothing else Just n) defs
    in difference known (reaching callers first)

-------------------------------------------------------------------------------
-- After lowering

||| The locals of a body that cannot be the world: a native value, and one that
||| an operation computes with or a branch compares with constants.
plainLocals : List (LocalId, Rep) -> RCExp -> SortedSet LocalId
plainLocals args body = go (fromList (mapMaybe (\(x, r) => if isNativeRep r then Just x else Nothing) args)) body
  where
    add : SortedSet LocalId -> List RCLocal -> SortedSet LocalId
    add = foldl (\acc, l => case l of
                                 RCLoc x => insert x acc
                                 _ => acc)

    looksAt : PrimFn n -> Bool
    looksAt BelieveMe = False
    looksAt Crash = False
    looksAt _ = True

    go : SortedSet LocalId -> RCExp -> SortedSet LocalId
    go acc e =
        let here = case e of
                        ROp _ _ fn xs _ => if looksAt fn then add acc (toList xs) else acc
                        RCmpCase _ _ xs _ _ _ => add acc (toList xs)
                        RConstCase _ x _ _ => add acc [x]
                        RLet _ x rep _ _ => if isNativeRep rep then insert x acc else acc
                        _ => acc
        in foldl go here (children e)

||| The argument may be the world.
mayBeWorld : SortedSet LocalId -> RCLocal -> Bool
mayBeWorld plain (RCLoc x) = not (contains x plain)
mayBeWorld _ RCWorld = True
mayBeWorld _ RCErased = True
mayBeWorld _ RCNull = True
mayBeWorld _ _ = False

||| The functions that `e` hands something that may be the world, or `Nothing`
||| if `e` may have an effect of its own.
handsWorld : SortedSet LocalId -> RCExp -> Maybe (List Name)
handsWorld plain e = go [] e
  where
    go : List Name -> RCExp -> Maybe (List Name)
    all_ : List Name -> List RCExp -> Maybe (List Name)
    all_ acc [] = Just acc
    all_ acc (x :: xs) = go acc x >>= \acc' => all_ acc' xs

    go acc (RAppName _ Nothing n args) = Just (if any (mayBeWorld plain) args then n :: acc else acc)
    go acc (RAppName _ (Just _) _ _) = Just acc
    go acc (RApp _ _ _ args) = if any (mayBeWorld plain) (forget args) then Nothing else Just acc
    go acc (RV _ _) = Just acc
    go acc (RUnderApp {}) = Just acc
    go acc (RDelay {}) = Just acc
    go acc (RCon {}) = Just acc
    go acc (RPrimVal _ _) = Just acc
    go acc (RErased _) = Just acc
    go acc (RCrash _ _) = Just acc
    go acc (RForce {}) = Just acc
    go acc (ROp {}) = Just acc
    go acc e@(RLet {}) = all_ acc (children e)
    go acc e@(RCmpCase {}) = all_ acc (children e)
    go acc e@(RConCase {}) = all_ acc (children e)
    go acc e@(RConstCase {}) = all_ acc (children e)
    go _ _ = Nothing

||| The functions of a program that cannot act, whatever they are given.
export
quietFunctions : List (Name, RCDef) -> SortedSet Name
quietFunctions defs = quietOf (map (\(n, d) => (n, does d)) defs)
  where
    does : RCDef -> Maybe (List Name)
    does (MkRCFun args _ _ body) = handsWorld (plainLocals args body) body
    does (MkRCForeign _ _ (CFIORes _)) = Nothing
    does (MkRCError _) = Nothing
    does _ = Just []

||| Whether evaluating a part of a body may have an effect, given the functions
||| that cannot act and the parameters and the body of the function it is in.
export
mayAct : (quiet : SortedSet Name) -> List (LocalId, Rep) -> (body : RCExp) -> RCExp -> Bool
mayAct quiet args body =
    let plain = plainLocals args body
    in \e => maybe True (any (\n => not (contains n quiet))) (handsWorld plain e)

-------------------------------------------------------------------------------
-- Before lifting

||| As `handsWorld`, on the named case trees, whose arguments are expressions.
callsNamed : List Name -> NamedCExp -> Maybe (List Name)
callsNamed acc e = case e of
    NmExtPrim {} => Nothing
    NmApp _ (NmRef _ n) xs => foldlM callsNamed (n :: acc) xs
    NmApp {} => Nothing
    NmLam {} => Just acc
    NmDelay {} => Just acc
    _ => foldlM callsNamed acc (subs e)

||| The functions of a program that cannot act, whatever they are given.
export
quietNamed : List (Name, NamedDef) -> SortedSet Name
quietNamed defs = quietOf (map (\(n, d) => (n, does d)) defs)
  where
    does : NamedDef -> Maybe (List Name)
    does (MkNmFun _ body) = callsNamed [] body
    does (MkNmForeign _ _ (CFIORes _)) = Nothing
    does (MkNmError _) = Nothing
    does _ = Just []

||| Whether evaluating `e` may have an effect, given the functions that cannot.
export
mayActNamed : (quiet : SortedSet Name) -> NamedCExp -> Bool
mayActNamed quiet e = maybe True (any (\n => not (contains n quiet))) (callsNamed [] e)
