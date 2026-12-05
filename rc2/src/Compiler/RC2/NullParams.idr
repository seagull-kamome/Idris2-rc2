||| Which parameters hold the world token or an erased value, and so are
||| always C NULL. See `rc2/doc/null-params.md`.
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Compiler.RC2.NullParams

import Compiler.RC2.RCExp
import Compiler.RC2.Types
import Compiler.RC2.Util
import Compiler.RC2.WorkerName

import Core.CompileExpr
import Core.TT

import Data.List
import Data.Maybe
import Data.SortedMap
import Data.SortedSet

%default covering

||| Each element with its position.
export
withIndex : List a -> List (Nat, a)
withIndex = go 0
  where
    go : Nat -> List a -> List (Nat, a)
    go _ [] = []
    go k (x :: xs) = (k, x) :: go (S k) xs

||| `[0 .. n-1]`.
indicesTo : Nat -> List Nat
indicesTo n = map fst (withIndex (replicate n ()))

||| What one `RCExp` says about a function name.
data Fact : Type where
     ||| `RAppName n args`.
     FCall : Name -> List RCLocal -> Fact
     ||| `RUnderApp n _ args`: the first `length args` parameters of `n`.
     FUnder : Name -> List RCLocal -> Fact
     ||| Any `RUnderApp`/`RDelay` of `n` (`FUnder` counts the `RUnderApp`s).
     FMention : Name -> Fact
     ||| A reference that supplies no known arguments: a constant closure, or
     ||| a dual-ABI worker call.
     FEscape : Name -> Fact

factsOf : RCExp -> List Fact
factsOf = foldRCNamesR $ { onAppName       := \n, args => [FCall n args]
                         , onAppNameRep    := \n => [FEscape n]
                         , onUnderApp      := \n => [FMention n]
                         , onUnderAppArgs  := \n, args => [FUnder n args]
                         , onConstClosure  := \n => [FEscape n]
                         } noRCNames

||| Each name of the program numbered once: comparing `Name`s is what the
||| fixpoints below would otherwise spend their time on.
numberNames : List Name -> SortedMap Name Int
numberNames = snd . foldl (\(k, m), n => (k + 1, insert n k m)) (the Int 0, empty)

||| One function: its number, parameter ids and what its body says.
record Fn where
  constructor MkFn
  ident : Int
  name : Name
  params : List LocalId
  body : RCExp
  facts : List Fact
  ||| A boxed `let x = p` with `p` a parameter (or such an `x`), as `x -> p`.
  aliases : SortedMap LocalId LocalId

||| A loop slot can receive a different value on every continue. A join
||| parameter receives a value at each jump. An earlier let with the same id
||| establishes no whole-function alias for either binder.
reboundSlots : SortedSet LocalId -> RCExp -> SortedSet LocalId
reboundSlots found e =
    let slots = case e of
                     RLoop _ ps _ _ _ => map fst ps
                     RJoin _ _ ps _ _ => map fst ps
                     _ => []
    in foldl reboundSlots (foldl (flip insert) found slots) (children e)

||| The boxed `let`s of `body` that only rename a parameter of `params`, or a
||| local that does, mapped to that parameter: the local is passed on in
||| the parameter's place, so a site that passes it passes the parameter.
||| The value may `dup` or drop first (`let x = (dup p; p)`, before
||| `DupMerge` moves the `dup` out): the value is still `p`.
paramAliases : List LocalId -> RCExp -> SortedMap LocalId LocalId
paramAliases params body =
    let rebound = reboundSlots empty body
        fixed = filter (\p => not (contains p rebound)) params
    in go rebound (fromList (map (\p => (p, p)) fixed)) body
  where
    renamed : RCExp -> Maybe LocalId
    renamed (RDup _ _ _ e) = renamed e
    renamed (RDrop _ _ e) = renamed e
    renamed (RV _ (RCLoc y)) = Just y
    renamed _ = Nothing

    go : SortedSet LocalId -> SortedMap LocalId LocalId -> RCExp -> SortedMap LocalId LocalId
    go rebound acc e@(RLet _ x RBoxed value body) =
        case renamed value >>= \y => lookup y acc of
             Just p => go rebound (if contains x rebound then acc else insert x p acc) body
             Nothing => foldl (go rebound) acc (children e)
    go rebound acc e = foldl (go rebound) acc (children e)

||| The functions some reference to which is not a call or a partial
||| application built from a known argument list: such a function can be
||| entered with arguments this pass never sees.
escaping : SortedMap Name Int -> List Name -> List Fn -> SortedSet Int
escaping ids roots fns =
    let (balance, escapes) = foldl tally (empty, SortedSet.fromList (mapMaybe (\r => lookup r ids) roots))
                                   (foldr (\g, acc => g.facts ++ acc) [] fns)
    in foldl (\acc, (n, k) => if k > 0 then insert n acc else acc) escapes (SortedMap.toList balance)
  where
    count : Int -> Name -> SortedMap Int Int -> SortedMap Int Int
    count d n b = maybe b (\i => insert i (fromMaybe 0 (lookup i b) + d) b) (lookup n ids)

    tally : (SortedMap Int Int, SortedSet Int) -> Fact -> (SortedMap Int Int, SortedSet Int)
    tally (b, es) = \case
        FMention n => (count 1 n b, es)
        FUnder n _ => (count (-1) n b, es)
        FEscape n => (b, maybe es (\i => insert i es) (lookup n ids))
        FCall _ _ => (b, es)

||| What one argument of a call is, as far as this pass cares.
data Arg = AWorld | AErased | AParam Nat | AOther

||| A call or partial application inside `caller`, its arguments classified
||| once (the fixpoints below visit every site many times).
record Site where
  constructor MkSite
  caller : Int
  callee : Int
  under : Bool
  args : List Arg

sitesOf : SortedMap Name Int -> Fn -> List Site
sitesOf ids g =
    let paramIx : SortedMap LocalId Nat := fromList [ (p, k) | (k, p) <- withIndex g.params ]
        arg : RCLocal -> Arg := \case
            RCWorld => AWorld
            RCErased => AErased
            RCLoc v => maybe AOther AParam (lookup v g.aliases >>= \p => lookup p paramIx)
            _ => AOther
        site : Bool -> Name -> List RCLocal -> Maybe Site :=
            \under, n, args => map (\c => MkSite g.ident c under (map arg args)) (lookup n ids)
    in mapMaybe (\case
                     FCall n args => site False n args
                     FUnder n args => site True n args
                     _ => Nothing) g.facts

||| The state of one parameter in the forward analysis: nothing known yet
||| (the optimistic start), always the given `NativeTy`, or not provable.
data St = Top | Is NativeTy | Bot

Eq St where
    Top == Top = True
    Bot == Bot = True
    Is a == Is b = a == b
    _ == _ = False

||| Two sources agree on a type, or fall back to `TErased` (both are NULL).
meet : St -> St -> St
meet Top x = x
meet x Top = x
meet Bot _ = Bot
meet _ Bot = Bot
meet (Is a) (Is b) = if a == b then Is a else Is TErased

||| Evidence about an entry argument must hold for every invocation, including
||| closure entries. A stuck dependent type can denote different representations
||| on different arms. Keep their alternatives until callee facts are known.
data WorldUse = NoUse | Call Int (List (Nat, Nat)) | Both WorldUse WorldUse

total
bothUses : WorldUse -> WorldUse -> WorldUse
bothUses NoUse _ = NoUse
bothUses _ NoUse = NoUse
bothUses x y = Both x y

||| Which stable entry parameters are passed at the first eager call on each
||| path. Only cross a let value known to return immediately; an arbitrary
||| effect, crash or loop before the continuation can prevent the later call.
total
worldUse : SortedMap Name Int -> Fn -> WorldUse
worldUse ids g = go (fromList [ (p, k) | (k, p) <- withIndex g.params ]) g.body
  where
    argPos : SortedMap LocalId Nat -> (Nat, RCLocal) -> Maybe (Nat, Nat)
    argPos paramIx (k, RCLoc v) = map (k,) (lookup v g.aliases >>= (\p => lookup p paramIx))
    argPos _ _ = Nothing

    immediate : RCExp -> Bool
    immediate (RV _ _) = True
    immediate (RPrimVal _ _) = True
    immediate (RErased _) = True
    immediate (RDup _ _ _ e) = immediate e
    immediate _ = False

    mutual
        -- `paramIx`: each parameter's position, built once by `worldUse` and passed down.
        go : SortedMap LocalId Nat -> RCExp -> WorldUse
        go paramIx (RAppName _ Nothing n args) =
            case (lookup n ids, mapMaybe (argPos paramIx) (withIndex args)) of
                 (Just i, ps@(_ :: _)) => Call i ps
                 _ => NoUse
        go paramIx (RLet _ _ _ value body) = if immediate value then go paramIx body else go paramIx value
        go paramIx (RDup _ _ _ body) = go paramIx body
        go paramIx (RCmpCase _ _ _ [] left right) = bothUses (go paramIx left) (go paramIx right)
        go paramIx (RConCase _ _ alts (Just def)) = conUses paramIx (go paramIx def) alts
        go paramIx (RConstCase _ _ alts (Just def)) = constUses paramIx (go paramIx def) alts
        go paramIx (RLoop _ _ _ [] body) = go paramIx body  -- g.aliases excludes its rebound slots
        go _ _ = NoUse

        conUses : SortedMap LocalId Nat -> WorldUse -> List RConAlt -> WorldUse
        conUses _ def [] = def
        conUses paramIx def (MkRConAlt _ _ _ _ body :: rest) = bothUses (go paramIx body) (conUses paramIx def rest)

        constUses : SortedMap LocalId Nat -> WorldUse -> List RConstAlt -> WorldUse
        constUses _ def [] = def
        constUses paramIx def (MkRConstAlt _ body :: rest) = bothUses (go paramIx body) (constUses paramIx def rest)

||| A call demands its callee's world positions. A branch demands only their
||| intersection. A delay, partial application or path without a call demands none.
total
worldArgs : SortedMap Int (SortedSet Nat) -> WorldUse -> SortedSet Nat
worldArgs _ NoUse = empty
worldArgs typed (Call callee args) =
    case lookup callee typed of
         Nothing => empty
         Just ks => SortedSet.fromList [ j | (k, j) <- args, contains k ks ]
worldArgs typed (Both left right) = intersection (worldArgs typed left) (worldArgs typed right)

||| Start at foreign world slots. Propagate only unconditional entry demands,
||| so a world read guarded by a dependent case never reaches a caller.
total
worldPositions : SortedMap Name Int -> List (Name, RCDef) -> List Fn ->
                 SortedMap LocalId (List NativeTy) -> List Site -> SortedMap Int (SortedSet Nat)
worldPositions ids defs fns declared sites =
    let seeds : SortedMap Int (SortedSet Nat) := foldl (\acc => \case
            (n, MkRCForeign _ fargs _) =>
                case (lookup n ids, mapMaybe (\case
                                                 (k, CFWorld) => Just k
                                                 _ => Nothing) (withIndex fargs)) of
                     (Just i, ks@(_ :: _)) => insert i (SortedSet.fromList ks) acc
                     _ => acc
            _ => acc) SortedMap.empty defs
        links = mapMaybe (\g => case (if null g.params then NoUse else worldUse ids g) of
                                     NoUse => Nothing
                                     use => Just (g.ident, use)) fns
        -- For a formal independently declared to be the world, a conditional
        -- or deferred use can nominate an optimization. Its declaration is
        -- the entry evidence. Keep the existing scope: only follow positions
        -- that lead to a foreign world slot.
        shown : SortedMap Int (SortedSet Nat) := fromList (mapMaybe (\g =>
            case mapMaybe (\(j, p) => if maybe False (elem worldTy) (lookup p declared) then Just j else Nothing) (withIndex g.params) of
                 [] => Nothing
                 js => Just (g.ident, SortedSet.fromList js)) fns)
        declaredLinks = mapMaybe (\s => do
            js <- lookup s.caller shown
            let ps = mapMaybe (\case
                                 (k, AParam j) => toMaybe (contains j js) (k, j)
                                 _ => Nothing) (withIndex s.args)
            if null ps then Nothing else Just (s.caller, Call s.callee ps)) sites
        -- Each nonstationary round adds at least one of these formal positions.
        fuel = sum (map (length . params) fns)
    in grow fuel (declaredLinks ++ links) seeds
  where
    step : SortedMap Int (SortedSet Nat) -> SortedMap Int (SortedSet Nat) -> (Int, WorldUse) -> SortedMap Int (SortedSet Nat)
    step typed acc (caller, use) =
        let ks = worldArgs typed use
        in if null ks then acc else insertWith union caller ks acc

    grow : Nat -> List (Int, WorldUse) -> SortedMap Int (SortedSet Nat) -> SortedMap Int (SortedSet Nat)
    grow Z _ typed = typed
    grow (S fuel) links typed =
        let next = foldl (step typed) typed links
        in if next == typed then typed else grow fuel links next

||| For a function never entered with arguments this pass does not see: the
||| type of each parameter that every call and partial application passes
||| as the world or an erased value, or as a parameter that itself is.
||| Starts from "everything is" and removes what a site contradicts, so a
||| parameter handed round a recursion and never anything else stays unknown
||| (`Top`) and is not reported.
forwardStates : SortedMap Int Nat -> SortedMap Int (SortedSet Nat) -> SortedMap Int (List Site) -> SortedMap Int (List St)
forwardStates arityOf typed sites =
    grow (fromList [ (n, replicate (arity n) Top) | (n, _) <- SortedMap.toList sites ])
  where
    arity : Int -> Nat
    arity n = fromMaybe 0 (lookup n arityOf)

    atSite : SortedMap Int (List St) -> Nat -> Site -> St
    atSite states i s =
        if s.under && i >= length s.args
           then Bot
           else maybe Bot (the (Arg -> St) $ \case
                               AWorld => Is worldTy
                               AErased => Is TErased
                               AParam j => if maybe False (contains j) (lookup s.caller typed)
                                              then Is worldTy
                                              else fromMaybe Bot (lookup s.caller states >>= getAt j)
                               AOther => Bot) (getAt i s.args)

    grow : SortedMap Int (List St) -> SortedMap Int (List St)
    grow states =
        let next := fromList [ (n, [ foldl (\acc, s => meet acc (atSite states i s)) Top ss | i <- indicesTo (arity n) ])
                             | (n, ss) <- SortedMap.toList sites ]
        in if next == states then states else grow next

||| The parameters of each function that hold NULL, by parameter id: the
||| world (by type, or because every caller passes it) or an erased value
||| (every caller passes it). `roots` are the names called from outside.
export
nullParamTableFor : SortedMap LocalId (List NativeTy) -> (roots : List Name) -> List (Name, RCDef) -> SortedMap Name (SortedMap LocalId NativeTy)
nullParamTableFor declared roots defs =
    let ids : SortedMap Name Int := numberNames (map fst defs)
        fns : List Fn := mapMaybe (\case
                                       (n, MkRCFun args _ _ body) =>
                                           -- A merged loop has heterogeneous input slots. Its callees
                                           -- still receive real calls and escaping closures from its body.
                                           let ps = if isMutualLoopMerged n then [] else map fst args
                                               aliases = if null ps then empty else paramAliases ps body
                                           in map (\i => MkFn i n ps body (factsOf body) aliases) (lookup n ids)
                                       (n, MkRCError body) =>
                                           map (\i => MkFn i n [] body (factsOf body) empty) (lookup n ids)
                                       _ => Nothing) defs
        sites : List Site := foldr (\g, acc => sitesOf ids g ++ acc) [] fns
        typed : SortedMap Int (SortedSet Nat) := worldPositions ids defs fns declared sites
        closed : SortedSet Int := SortedSet.fromList (map (.ident) fns) `difference` escaping ids roots fns
        closedSites : SortedMap Int (List Site) :=
            foldl (\acc, s => if contains s.callee closed
                                 then insert s.callee (s :: fromMaybe [] (lookup s.callee acc)) acc
                                 else acc) SortedMap.empty sites
        states : SortedMap Int (List St) :=
            forwardStates (fromList (map (\g => (g.ident, length g.params)) fns)) typed closedSites
    in fromList (mapMaybe (entry typed states) fns)
  where
    entry : SortedMap Int (SortedSet Nat) -> SortedMap Int (List St) -> Fn -> Maybe (Name, SortedMap LocalId NativeTy)
    entry typed states g =
        case mapMaybe (\(j, p) => map (p,) (typeAt j)) (withIndex g.params) of
             [] => Nothing
             found => Just (g.name, fromList found)
      where
        typeAt : Nat -> Maybe NativeTy
        typeAt j = if maybe False (contains j) (lookup g.ident typed)
                      then Just worldTy
                      else case lookup g.ident states >>= getAt j of
                                Just (Is ty) => Just ty
                                _ => Nothing

||| Analyse a program with no independently known parameter declarations.
export
nullParamTable : (roots : List Name) -> List (Name, RCDef) -> SortedMap Name (SortedMap LocalId NativeTy)
nullParamTable = nullParamTableFor empty
