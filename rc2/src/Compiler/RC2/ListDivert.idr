||| Replaces the tail-recursive list functions that upstream's `%transform` rules put
||| in (`tailRecAppend`, `mapTR`, `filterTR`, `mapMaybeTR`: two passes and an
||| intermediate list each) by naive definitions of rc2's own, which `Compiler.RC2.Trmc`
||| turns into one loop. Off by default: `--directive listdivert` turns it on. With
||| `--directive listfuse` too, a `map`, `filter` or `mapMaybe` of the result of another, and
||| a `++` of such a call, become one loop with no list between them. See
||| `rc2/doc/list-divert.md`.
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Compiler.RC2.ListDivert

import Compiler.RC2.WorkerName

import Core.CompileExpr
import Core.Context
import Core.TT

import Data.List
import Data.SortedMap
import Data.SortedSet
import Data.String
import Data.Vect

%default covering

||| The functions rc2 defines in place of upstream's.
data Diverted = DAppend | DMap | DFilter | DMapMaybe | DZipWith

divertedName : Diverted -> Name
divertedName DAppend = MN "rc2_append" 0
divertedName DMap = MN "rc2_map" 0
divertedName DFilter = MN "rc2_filter" 0
divertedName DMapMaybe = MN "rc2_mapMaybe" 0
divertedName DZipWith = MN "rc2_zipWith" 0

divertedKey : Diverted -> String
divertedKey DAppend = "append"
divertedKey DMap = "map"
divertedKey DFilter = "filter"
divertedKey DMapMaybe = "mapMaybe"
divertedKey DZipWith = "zipWith"

||| One stage of a fused loop: what one of the three element-wise functions does to an element.
data Kind = KMap | KFilter | KMapMaybe

kindCode : Kind -> Char
kindCode KMap = 'm'
kindCode KFilter = 'f'
kindCode KMapMaybe = 'j'

kindOf : Char -> Maybe Kind
kindOf 'm' = Just KMap
kindOf 'f' = Just KFilter
kindOf 'j' = Just KMapMaybe
kindOf _ = Nothing

||| The most stages one fused loop has.
maxStages : Nat
maxStages = 6

fusedPrefix : String
fusedPrefix = "rc2_fuse_"

||| The fused loop of these stages, first applied first; `True`: it ends in a given list
||| (`xs ++ ys`) instead of `[]`.
fusedName : List Kind -> Bool -> Name
fusedName ks withTail = MN (fusedPrefix ++ pack (map kindCode ks) ++ (if withTail then "_t" else "")) 0

decodeFused : Name -> Maybe (List Kind, Bool)
decodeFused (MN s 0) =
    if isPrefixOf fusedPrefix s
       then let rest = unpack (substr (length fusedPrefix) (length s) s)
                (codes, suffix) = span (/= '_') rest
            in case the (Maybe (List Kind)) (traverse kindOf codes) of
                    Just ks => if null ks then Nothing else Just (ks, suffix == ['_', 't'])
                    Nothing => Nothing
       else Nothing
decodeFused _ = Nothing

||| A consumer of a list that a chain can feed without the list being built.
data Consumer = CFoldl | CFoldr | CLength | CFoldMap

consumerTag : Consumer -> String
consumerTag CFoldl = "foldl"
consumerTag CFoldr = "foldr"
consumerTag CLength = "length"
consumerTag CFoldMap = "foldMap"

||| The loop of a consumer over the chain of these stages, `rc2_foldl_mf`.
consumerName : Consumer -> List Kind -> Name
consumerName c ks = MN ("rc2_" ++ consumerTag c ++ "_" ++ pack (map kindCode ks)) 0

||| A function of the program that takes one of its parameters apart as a list and passes the rest
||| of it on only once, as the list of a walker (itself, or another one): `f ps = case p of [] =>
||| onNil; elem :: rest => onCons`, `p` the parameter at `pos` (doc/list-divert.md, "Walkers").
||| Whatever else it does, a chain can feed it.
record Walker where
  constructor MkWalker
  params : List Name
  pos : Nat
  onNil : NamedCExp
  elem : Name
  rest : Name
  onCons : NamedCExp
  ||| the walker the rest goes to (`f` itself, or another walker, as `intersperse`'s
  ||| `mergeReplicate`), its number of arguments, and the position of the rest among them
  next : Name
  nextArity : Nat
  nextPos : Nat

Walkers : Type
Walkers = SortedMap Name Walker

||| The copy of the walker `f` that a chain of these stages feeds.
thruName : Name -> List Kind -> Name
thruName f ks = MN ("rc2_thru_" ++ show f ++ "_" ++ pack (map kindCode ks)) 0

||| A definition the program needs.
data Wanted = WDiv Diverted | WFuse (List Kind) Bool | WConsume Consumer (List Kind)
           | WSeg Consumer (List (List Kind)) | WThru Name Walker (List Kind)

||| The consumer over a list made of segments, `xs ++ ys ++ ...`, each a chain of these stages
||| (none for a plain list): `rc2_foldl_seg_m-` is `foldl` over `map f xs ++ ys`.
segName : Consumer -> List (List Kind) -> Name
segName c kss = MN ("rc2_" ++ consumerTag c ++ "_seg_" ++ joinBy "-" (map (pack . map kindCode) kss)) 0

||| The most segments one consumer is split into.
maxSegments : Nat
maxSegments = 4

||| The definitions the rewritten calls name, by name.
Used : Type
Used = SortedMap String Wanted

noUsed : Used
noUsed = SortedMap.empty

unionUsed : Used -> Used -> Used
unionUsed = mergeLeft

allDiverted : List Diverted
allDiverted = [DAppend, DMap, DFilter, DMapMaybe, DZipWith]

||| `[]` (also `Lin`, the same constructor).
isNil : NamedCExp -> Bool
isNil (NmCon _ _ NIL _ []) = True
isNil _ = False

||| The call of a diverted function the upstream call `f args` is, if any:
||| `reverseOnto ys (reverseOnto [] xs)` is `tailRecAppend xs ys` inlined;
||| `mapAppend [] f xs` is `mapTR f xs`, and the same for `filter` and `mapMaybe`.
divert : FC -> Name -> List NamedCExp -> Maybe (Diverted, List NamedCExp)
divert fc f args = case args of
    -- `tailRecAppend xs ys`, or what the inliner leaves of it: `reverseOnto ys (reverseOnto [] xs)`
    -- or `reverseOnto ys (reverse xs)`. One alternative for every two-argument call: a `case`
    -- takes the first alternative that matches, so these cannot be three.
    [a, b] =>
        if isNamed "Prelude.Types.List.tailRecAppend" f then Just (DAppend, [a, b])
        else if isNamed "Prelude.Types.List.reverseOnto" f
           then case b of
                     NmApp _ (NmRef _ g) [z, xs] =>
                         if isNamed "Prelude.Types.List.reverseOnto" g && isNil z then Just (DAppend, [xs, a]) else Nothing
                     NmApp _ (NmRef _ g) [xs] =>
                         if isNamed "Prelude.Types.List.reverse" g then Just (DAppend, [xs, a]) else Nothing
                     _ => Nothing
           else Nothing
    [z, g, xs] =>
        -- upstream's zipWith is naive already, but tests `xs` then `ys` through defaults, so it is
        -- no walker; `rc2_zipWith` tests them in the same order as one `case` each
        if isNamed "Data.List.zipWith" f then Just (DZipWith, [z, g, xs])
        else if not (isNil z) then Nothing
        else if isNamed "Prelude.Types.List.mapAppend" f then Just (DMap, [g, xs])
        else if isNamed "Prelude.Types.List.filterAppend" f then Just (DFilter, [g, xs])
        else if isNamed "Prelude.Types.List.mapMaybeAppend" f then Just (DMapMaybe, [g, xs])
        else Nothing
    _ => Nothing

||| A call of the diverted functions, as the stages it applies to a list: innermost first.
record Chain where
  constructor MkChain
  stages : List (Kind, NamedCExp)
  list : NamedCExp
  ||| `xs ++ ys`: the list the result ends in
  end : Maybe NamedCExp

||| What `e` is as a chain: a call of `rc2_map`, `rc2_filter`, `rc2_mapMaybe`, of a fused
||| loop already made, or of `rc2_append` with such a call as its first argument.
parseChain : NamedCExp -> Maybe Chain
parseChain (NmApp _ (NmRef _ n) args) =
    case (args, stageOf n) of
         ([f, xs], Just k) => Just (MkChain (inner xs ++ [(k, f)]) (listOf xs) Nothing)
         ([a, ys], _) => if n == divertedName DAppend then appended a ys else fused n args
         _ => fused n args
  where
    stageOf : Name -> Maybe Kind
    stageOf m = if m == divertedName DMap then Just KMap
                else if m == divertedName DFilter then Just KFilter
                else if m == divertedName DMapMaybe then Just KMapMaybe
                else Nothing

    -- The first argument of a stage is its own chain, if it is one without an end.
    chainOf : NamedCExp -> Maybe Chain
    chainOf xs = case parseChain xs of
                      Just c => if isJust c.end then Nothing else Just c
                      Nothing => Nothing

    inner : NamedCExp -> List (Kind, NamedCExp)
    inner xs = maybe [] (.stages) (chainOf xs)

    listOf : NamedCExp -> NamedCExp
    listOf xs = maybe xs (.list) (chainOf xs)

    appended : NamedCExp -> NamedCExp -> Maybe Chain
    appended a ys = case chainOf a of
                         Just c => Just ({ end := Just ys } c)
                         Nothing => Nothing

    fused : Name -> List NamedCExp -> Maybe Chain
    fused m as = case decodeFused m of
                      Nothing => Nothing
                      Just (ks, withTail) =>
                          let (stageArgs, rest) = splitAt (length ks) as
                          in case (rest, withTail) of
                                  ([xs], False) => Just (MkChain (zip ks stageArgs) xs Nothing)
                                  ([xs, ys], True) => Just (MkChain (zip ks stageArgs) xs (Just ys))
                                  _ => Nothing
parseChain _ = Nothing

||| The segments of the list `e` is, `++` by `++`: a chain each, or a list that is not one (a chain
||| of no stages). One segment when `e` is no `++`.
segments : NamedCExp -> List Chain
segments e = case parseChain e of
    Just ch => case ch.end of
                    Just ys => { end := Nothing } ch :: segments ys
                    Nothing => [ch]
    Nothing => case e of
                    NmApp _ (NmRef _ n) [a, b] =>
                        if n == divertedName DAppend then segments a ++ segments b else [MkChain [] e Nothing]
                    _ => [MkChain [] e Nothing]

||| The call of one fused loop for `c`, when that saves a list: two stages or more, or one
||| and an end.
fuseChain : FC -> FC -> Chain -> Maybe (NamedCExp, Used)
fuseChain fc rfc c =
    let ks = map fst c.stages
        n = length ks
    in if n == 0 || n > maxStages || (n < 2 && isNothing c.end)
          then Nothing
          else let withTail = isJust c.end
                   name = fusedName ks withTail
               in Just (NmApp fc (NmRef rfc name) (map snd c.stages ++ [c.list] ++ maybe [] pure c.end),
                        SortedMap.singleton (show name) (WFuse ks withTail))

||| `foldl`, `foldr` or `length` of the list a chain makes, as a call of the loop that does both.
consume : FC -> FC -> Name -> List NamedCExp -> Maybe (NamedCExp, Used)
consume fc rfc f args = case args of
    [g, z, xs] =>
        if isNamed "Prelude.Types.foldl" f then go CFoldl [g, z] xs
        else if isNamed "Prelude.Types.foldr" f then go CFoldr [g, z] xs
        else if isNamed "Prelude.Types.foldMap" f then go CFoldMap [g, z] xs
        else Nothing
    [n, xs] => if isNamed "Prelude.Types.List.lengthPlus" f then go CLength [n] xs else Nothing
    _ => Nothing
  where
    -- the loop each segment is folded with: a foldMap is a foldl
    loopOf : Consumer -> Consumer
    loopOf CFoldMap = CFoldl
    loopOf c = c

    -- `xs ++ ys`: the consumer of `xs` goes on with what it made into `ys`, so the list `++` makes
    -- is never built (doc/list-divert.md, "Fusion")
    split : Consumer -> List NamedCExp -> List Chain -> Maybe (NamedCExp, Used)
    split c own segs =
        let kss = map (\ch => map fst ch.stages) segs
            name = segName c kss
        in if length segs < 2 || length segs > maxSegments || any (\ks => length ks > maxStages) kss
              then Nothing
              else Just (NmApp fc (NmRef rfc name) (concatMap (\ch => map snd ch.stages) segs ++ own ++ map (.list) segs),
                         foldl (\u, ks => unionUsed u (SortedMap.singleton (show (consumerName (loopOf c) ks)) (WConsume (loopOf c) ks)))
                               (SortedMap.singleton (show name) (WSeg c kss)) kss)

    single : Consumer -> List NamedCExp -> NamedCExp -> Maybe (NamedCExp, Used)
    single c own xs = case parseChain xs of
        Just ch =>
            let ks = map fst ch.stages
            in if isJust ch.end || null ks || length ks > maxStages
                  then Nothing
                  else Just (NmApp fc (NmRef rfc (consumerName c ks)) (map snd ch.stages ++ own ++ [ch.list]),
                             unionUsed (SortedMap.singleton (show (consumerName c ks)) (WConsume c ks))
                                       (case c of
                                             CFoldMap => SortedMap.singleton (show (consumerName CFoldl ks)) (WConsume CFoldl ks)
                                             _ => noUsed))
        Nothing => Nothing

    go : Consumer -> List NamedCExp -> NamedCExp -> Maybe (NamedCExp, Used)
    go c own xs = maybe (single c own xs) Just (split c own (segments xs))

||| The direct subexpressions of `e`.
subs : NamedCExp -> List NamedCExp
subs (NmLet _ _ v b) = [v, b]
subs (NmApp _ f as) = f :: as
subs (NmLam _ _ b) = [b]
subs (NmCon _ _ _ _ as) = as
subs (NmOp _ _ as) = toList as
subs (NmExtPrim _ _ as) = as
subs (NmForce _ _ t) = [t]
subs (NmDelay _ _ t) = [t]
subs (NmConCase _ sc alts def) = sc :: map (\(MkNConAlt _ _ _ _ b) => b) alts ++ maybe [] pure def
subs (NmConstCase _ sc alts def) = sc :: map (\(MkNConstAlt _ b) => b) alts ++ maybe [] pure def
subs _ = []

||| Whether the local `x` is read anywhere in `e`.
mentions : Name -> NamedCExp -> Bool
mentions x (NmLocal _ y) = x == y
mentions x e = any (mentions x) (subs e)

||| `e` with `g` applied to each of its direct subexpressions.
mapSubs : (NamedCExp -> NamedCExp) -> NamedCExp -> NamedCExp
mapSubs g (NmLet fc x v b) = NmLet fc x (g v) (g b)
mapSubs g (NmApp fc f as) = NmApp fc (g f) (map g as)
mapSubs g (NmLam fc x b) = NmLam fc x (g b)
mapSubs g (NmCon fc n ci t as) = NmCon fc n ci t (map g as)
mapSubs g (NmOp fc op as) = NmOp fc op (map g as)
mapSubs g (NmExtPrim fc p as) = NmExtPrim fc p (map g as)
mapSubs g (NmForce fc lr t) = NmForce fc lr (g t)
mapSubs g (NmDelay fc lr t) = NmDelay fc lr (g t)
mapSubs g (NmConCase fc sc alts def) =
    NmConCase fc (g sc) (map (\(MkNConAlt n ci t as b) => MkNConAlt n ci t as (g b)) alts) (map g def)
mapSubs g (NmConstCase fc sc alts def) =
    NmConstCase fc (g sc) (map (\(MkNConstAlt c b) => MkNConstAlt c (g b)) alts) (map g def)
mapSubs _ e = e

||| How many times the local `x` is read in `e`.
readsOf : Name -> NamedCExp -> Nat
readsOf x (NmLocal _ y) = if x == y then 1 else 0
readsOf x e = sum (map (readsOf x) (subs e))

||| `xs` with its element at `i` replaced.
replaceAt : Nat -> a -> List a -> List a
replaceAt _ _ [] = []
replaceAt Z v (_ :: rest) = v :: rest
replaceAt (S i) v (x :: rest) = x :: replaceAt i v rest

||| Whether `e` is a call of `f` with `n` arguments, the one at `pos` the local `rest`.
isRestCall : Name -> Nat -> Nat -> Name -> NamedCExp -> Bool
isRestCall f n pos rest (NmApp _ (NmRef _ g) as) =
    g == f && length as == n && (case drop pos as of
                                      (NmLocal _ y :: _) => y == rest
                                      _ => False)
isRestCall _ _ _ _ _ = False


||| The one call in `e` that has the local `rest` as an argument: the callee, its number of
||| arguments and the position of `rest`.
restCallIn : Name -> NamedCExp -> Maybe (Name, Nat, Nat)
restCallIn rest e =
    case e of
         NmApp _ (NmRef _ g) as =>
             case findIndex isRest as of
                  Just i => Just (g, length as, finToNat i)
                  Nothing => below
         _ => below
  where
    isRest : NamedCExp -> Bool
    isRest (NmLocal _ y) = y == rest
    isRest _ = False

    below : Maybe (Name, Nat, Nat)
    below = case mapMaybe (restCallIn rest) (subs e) of
                 (r :: _) => Just r
                 [] => Nothing

||| What `f`, with this definition, is as a walker, if the function its rest goes to is one too
||| (`walkersOf` decides that). Not one of the definitions this pass adds, which it already knows.
walkerOf : Name -> NamedDef -> Maybe Walker
walkerOf f (MkNmFun args (NmConCase _ (NmLocal _ p) [a1, a2] Nothing)) =
    if isRc2Synthesised f && f /= divertedName DZipWith then Nothing else
    case (findIndex (== p) args, listAlts a1 a2) of
         (Just k, Just (nilB, x, rest, consB)) =>
             let pos = finToNat k
             in if not (mentions p nilB) && not (mentions p consB) && readsOf rest consB == 1
                   then case restCallIn rest consB of
                             Just (g, ga, gpos) => Just (MkWalker args pos nilB x rest consB g ga gpos)
                             Nothing => Nothing
                   else Nothing
         _ => Nothing
  where
    listAlts : NamedConAlt -> NamedConAlt -> Maybe (NamedCExp, Name, Name, NamedCExp)
    listAlts (MkNConAlt _ NIL _ [] nb) (MkNConAlt _ CONS _ [x, r] cb) = Just (nb, x, r, cb)
    listAlts (MkNConAlt _ CONS _ [x, r] cb) (MkNConAlt _ NIL _ [] nb) = Just (nb, x, r, cb)
    listAlts _ _ = Nothing
walkerOf _ _ = Nothing

||| The walkers of `defs`: the functions of that shape whose rest goes to a walker, at its list,
||| with as many arguments as it takes; the least set closed under that (a function whose rest
||| goes to one that is not a walker is not one either).
walkersOf : List (Name, FC, NamedDef) -> Walkers
walkersOf defs = fix (SortedMap.fromList (mapMaybe (\(n, _, d) => map (\w => (n, w)) (walkerOf n d)) defs))
  where
    ok : Walkers -> Walker -> Bool
    ok ws w = case lookup w.next ws of
                   Just w' => w'.pos == w.nextPos && length w'.params == w.nextArity
                   Nothing => False

    fix : Walkers -> Walkers
    fix ws = let ws' = SortedMap.fromList (filter (\(_, w) => ok ws w) (SortedMap.toList ws))
             in if length (SortedMap.toList ws') == length (SortedMap.toList ws) then ws else fix ws'

||| `f` and every walker its rest reaches, each once.
reached : Walkers -> Name -> List (Name, Walker)
reached ws f = go [] f
  where
    go : List Name -> Name -> List (Name, Walker)
    go seen g = if elem g seen then [] else
                case lookup g ws of
                     Just w => (g, w) :: go (g :: seen) w.next
                     Nothing => []

||| The call of the walker `f` whose list is a chain, as a call of its copy that the chain feeds.
walkerCall : Walkers -> FC -> FC -> Name -> List NamedCExp -> Maybe (NamedCExp, Used)
walkerCall ws fc rfc f args = do
    w <- lookup f ws
    guard (length args == length w.params)
    a <- head' (drop w.pos args)
    ch <- parseChain a
    let ks = map fst ch.stages
    guard (isNothing ch.end && not (null ks) && length ks <= maxStages)
    let name = thruName f ks
    pure (NmApp fc (NmRef rfc name) (map snd ch.stages ++ replaceAt w.pos ch.list args),
          SortedMap.fromList [ (show (thruName g ks), WThru g w' ks) | (g, w') <- reached ws f ])

||| What the call `f args` (the arguments already rewritten) becomes: a diverted upstream call, a
||| fused loop for a chain of rc2's own, or a consumer's loop; `Nothing` when it stays as it is.
tryCall : (fuse : Bool) -> Walkers -> FC -> FC -> Name -> List NamedCExp -> Maybe (NamedCExp, Used)
tryCall fuse ws fc rfc f args =
    case divert fc f args of
         Just (d, dargs) =>
             let call' = NmApp fc (NmRef rfc (divertedName d)) dargs
                 s' = SortedMap.singleton (divertedKey d) (WDiv d)
                 fused = the (Maybe (NamedCExp, Used)) $
                             if not fuse then Nothing
                             else maybe (walkerCall ws fc rfc (divertedName d) dargs) Just (parseChain call' >>= fuseChain fc rfc)
             in case fused of
                     Just (e', u) => Just (e', unionUsed s' u)
                     Nothing => Just (call', s')
         Nothing =>
             if not fuse then Nothing
             else case the (Maybe (NamedCExp, Used)) (parseChain (NmApp fc (NmRef rfc f) args) >>= fuseChain fc rfc) of
                       Just r => Just r
                       Nothing => maybe (walkerCall ws fc rfc f args) Just (consume fc rfc f args)

||| `let x = e in call [.., x, ..]` where nothing else reads `x`: the call with `e` for that argument,
||| when that is a call to rewrite. The call may sit under further lets that do not read `x`
||| (inlining binds each argument in its own let).
letCall : (fuse : Bool) -> Walkers -> Name -> NamedCExp -> NamedCExp -> Maybe (NamedCExp, Used)
letCall fuse ws x v (NmLet fc y w b) =
    if y == x || mentions x w then Nothing
    else map (\(b', u) => (NmLet fc y w b', u)) (letCall fuse ws x v b)
letCall fuse ws x v (NmApp fc (NmRef rfc f) args) =
    if not fuse then Nothing else
    let numbered : List (Nat, NamedCExp) = zip (natsFrom 0 args) args
        at : List Nat = map (\(i, _) => i) (filter (\(_, a) => isX a) numbered)
    in case at of
            [i] => if all (\(j, a) => j == i || not (mentions x a)) numbered
                      then tryCall fuse ws fc rfc f (replaceAt i v args) else Nothing
            _ => Nothing
  where
    isX : NamedCExp -> Bool
    isX (NmLocal _ y) = y == x
    isX _ = False

    natsFrom : Nat -> List NamedCExp -> List Nat
    natsFrom _ [] = []
    natsFrom i (_ :: rest) = i :: natsFrom (S i) rest
letCall _ _ _ _ _ = Nothing

||| `e` with every upstream call made a call of the diverted function, and the set
||| of those used.
divertCalls : (fuse : Bool) -> Walkers -> NamedCExp -> (NamedCExp, Used)
divertCalls fuse ws = go
  where
   mutual
    goList : List NamedCExp -> (List NamedCExp, Used)
    goList es = foldr (\e, (acc, s) => let (e', s') = go e in (e' :: acc, unionUsed s s')) (the (List NamedCExp) [], noUsed) es

    go : NamedCExp -> (NamedCExp, Used)
    go (NmApp fc (NmRef rfc f) args) =
        let (args', s) = goList args
        in case tryCall fuse ws fc rfc f args' of
                Just (e', u) => (e', unionUsed s u)
                Nothing => (NmApp fc (NmRef rfc f) args', s)
    go (NmApp fc g args) = let (g', s1) = go g; (args', s2) = goList args in (NmApp fc g' args', unionUsed s1 s2)
    go (NmLam fc x b) = let (b', s) = go b in (NmLam fc x b', s)
    go (NmLet fc x v b) =
        let (v', s1) = go v
            (b', s2) = go b
        in case letCall fuse ws x v' b' of
                Just (fused, u) => (fused, unionUsed (unionUsed s1 s2) u)
                Nothing => (NmLet fc x v' b', unionUsed s1 s2)
    go (NmCon fc n ci t args) = let (args', s) = goList args in (NmCon fc n ci t args', s)
    go (NmOp fc op args) =
        let (args', s) = goList (toList args)
        in (maybe (NmOp fc op args) (NmOp fc op) (toVectExact args'), s)
    go (NmExtPrim fc p args) = let (args', s) = goList args in (NmExtPrim fc p args', s)
    go (NmForce fc lr t) = let (t', s) = go t in (NmForce fc lr t', s)
    go (NmDelay fc lr t) = let (t', s) = go t in (NmDelay fc lr t', s)
    go (NmConCase fc sc alts def) =
        let (sc', s0) = go sc
            (alts', s1) = foldr (\(MkNConAlt n ci t as b), (acc, s) => let (b', s') = go b in (MkNConAlt n ci t as b' :: acc, unionUsed s s')) (the (List NamedConAlt) [], s0) alts
            (def', s2) = the (Maybe NamedCExp, Used) $ case def of
                              Just d => let (d', s') = go d in (Just d', unionUsed s1 s')
                              Nothing => (Nothing, s1)
        in (NmConCase fc sc' alts' def', s2)
    go (NmConstCase fc sc alts def) =
        let (sc', s0) = go sc
            (alts', s1) = foldr (\(MkNConstAlt c b), (acc, s) => let (b', s') = go b in (MkNConstAlt c b' :: acc, unionUsed s s')) (the (List NamedConstAlt) [], s0) alts
            (def', s2) = the (Maybe NamedCExp, Used) $ case def of
                              Just d => let (d', s') = go d in (Just d', unionUsed s1 s')
                              Nothing => (Nothing, s1)
        in (NmConstCase fc sc' alts' def', s2)
    go e = (e, noUsed)

    toVectExact : {n : Nat} -> List NamedCExp -> Maybe (Vect n NamedCExp)
    toVectExact {n} xs = toVect n xs

-- The naive definitions, in the shape `Compiler.RC2.Trmc` turns into a loop: the
-- recursive call is the last field of the `::` it builds.
builtin : String -> Name
builtin s = NS (mkNamespace "_builtin") (UN (Basic s))

local : String -> Name
local s = MN s 0

var : String -> NamedCExp
var s = NmLocal emptyFC (local s)

nil : NamedCExp
nil = NmCon emptyFC (builtin "NIL") NIL (Just 0) []

cons : NamedCExp -> NamedCExp -> NamedCExp
cons x xs = NmCon emptyFC (builtin "CONS") CONS (Just 1) [x, xs]

call : Name -> List NamedCExp -> NamedCExp
call n args = NmApp emptyFC (NmRef emptyFC n) args

||| `case xs of [] => onNil; x :: rest => onCons`, `x` and `rest` the locals named.
listCase : NamedCExp -> NamedCExp -> NamedCExp -> NamedCExp
listCase xs onNil onCons =
    NmConCase emptyFC xs
        [ MkNConAlt (builtin "NIL") NIL (Just 0) [] onNil
        , MkNConAlt (builtin "CONS") CONS (Just 1) [local "x", local "rest"] onCons ]
        Nothing

definition : Diverted -> NamedDef
definition DAppend =
    MkNmFun [local "xs", local "ys"] $
        listCase (var "xs") (var "ys") (cons (var "x") (call (divertedName DAppend) [var "rest", var "ys"]))
definition DMap =
    MkNmFun [local "f", local "xs"] $
        listCase (var "xs") nil (cons (NmApp emptyFC (var "f") [var "x"]) (call (divertedName DMap) [var "f", var "rest"]))
definition DFilter =
    MkNmFun [local "p", local "xs"] $
        listCase (var "xs") nil $
            NmConstCase emptyFC (NmApp emptyFC (var "p") [var "x"])
                -- a Bool is a `B8` constant (upstream's `Compiler.Opts.Constructor.enumTag`)
                [ MkNConstAlt (B8 1) (cons (var "x") (call (divertedName DFilter) [var "p", var "rest"]))
                , MkNConstAlt (B8 0) (call (divertedName DFilter) [var "p", var "rest"]) ]
                Nothing
definition DZipWith =
    MkNmFun [local "f", local "xs", local "ys"] $
        listCase (var "xs") nil $
            NmConCase emptyFC (var "ys")
                [ MkNConAlt (builtin "NIL") NIL (Just 0) [] nil
                , MkNConAlt (builtin "CONS") CONS (Just 1) [local "y", local "rest2"]
                      (cons (NmApp emptyFC (NmApp emptyFC (var "f") [var "x"]) [var "y"])
                            (call (divertedName DZipWith) [var "f", var "rest", var "rest2"])) ]
                Nothing
definition DMapMaybe =
    MkNmFun [local "f", local "xs"] $
        listCase (var "xs") nil $
            NmConCase emptyFC (NmApp emptyFC (var "f") [var "x"])
                [ MkNConAlt (builtin "JUST") JUST (Just 1) [local "v"] (cons (var "v") (call (divertedName DMapMaybe) [var "f", var "rest"]))
                , MkNConAlt (builtin "NOTHING") NOTHING (Just 0) [] (call (divertedName DMapMaybe) [var "f", var "rest"]) ]
                Nothing

||| `[0, 1, ...]`, as many as `ks`.
indices : List Kind -> List Nat
indices ks = go 0 ks
  where
    go : Nat -> List Kind -> List Nat
    go _ [] = []
    go i (_ :: rest) = i :: go (S i) rest

stageName : Nat -> String
stageName i = "f" ++ show i

||| The element `v` through the stages from the `i`th on: a stage that drops it gives `skip`, the
||| last one's result gives `emit` of it.
buildStages : Nat -> List Kind -> NamedCExp -> (emit : NamedCExp -> NamedCExp) -> (skip : NamedCExp) -> NamedCExp
buildStages _ [] v emit _ = emit v
buildStages i (KMap :: more) v emit skip =
    NmLet emptyFC (local ("v" ++ show i)) (NmApp emptyFC (var (stageName i)) [v])
          (buildStages (S i) more (var ("v" ++ show i)) emit skip)
buildStages i (KFilter :: more) v emit skip =
    NmConstCase emptyFC (NmApp emptyFC (var (stageName i)) [v])
        -- a Bool is a `B8` constant (upstream's `Compiler.Opts.Constructor.enumTag`)
        [ MkNConstAlt (B8 1) (buildStages (S i) more v emit skip)
        , MkNConstAlt (B8 0) skip ]
        Nothing
buildStages i (KMapMaybe :: more) v emit skip =
    NmConCase emptyFC (NmApp emptyFC (var (stageName i)) [v])
        [ MkNConAlt (builtin "JUST") JUST (Just 1) [local ("w" ++ show i)] (buildStages (S i) more (var ("w" ++ show i)) emit skip)
        , MkNConAlt (builtin "NOTHING") NOTHING (Just 0) [] skip ]
        Nothing

||| The loop over a chain: `name`, with the stage functions, `extra` parameters, and the list
||| `xs`. One element goes through the stages in turn; a stage that drops it, or the list
||| ending, leaves the rest to `skip` (the call for the rest of the list), and one that
||| emits it makes `emit v`. For a `++` the recursive call is the last field of the `::` that
||| `Compiler.RC2.Trmc` needs.
loopDefinition : List Kind -> (extra : List String) -> (onNil : NamedCExp) -> (emit : NamedCExp -> NamedCExp) -> (skip : NamedCExp) -> NamedDef
loopDefinition ks extra onNil emit skip =
    MkNmFun (map (local . stageName) (indices ks) ++ map local extra ++ [local "xs"]) $
        listCase (var "xs") onNil (buildStages 0 ks (var "x") emit skip)

||| The loop of a fused chain: the stage functions, the list, and for `xs ++ ys` that list too.
fusedDefinition : List Kind -> Bool -> NamedDef
fusedDefinition ks withTail =
    let name = fusedName ks withTail
        fs = map (var . stageName) (indices ks)
        end = if withTail then [var "ys"] else []
        recur = call name (fs ++ [var "rest"] ++ end)
    in case loopDefinition ks [] (if withTail then var "ys" else nil) (\v => cons v recur) recur of
            MkNmFun args body => MkNmFun (if withTail then args ++ [local "ys"] else args) body
            other => other

||| `case m of (e1, e2) => k`: the monoid `m` of a `foldMap`, a record of `(<+>)` and `neutral`.
monoidCase : NamedCExp -> NamedCExp
monoidCase k = NmConCase emptyFC (var "m") [ MkNConAlt (builtin "CONS") CONS (Just 1) [local "e1", local "e2"] k ] Nothing

||| upstream's `foldMap`: `foldl (\acc, elem => (<+>) acc (f elem)) neutral` (its body, as the named IR
||| shows it); this is the function it folds with, of the locals `m` and `f`.
foldMapStep : NamedCExp
foldMapStep = NmLam emptyFC (local "acc") $ NmLam emptyFC (local "elem") $
                  monoidCase (NmApp emptyFC (NmApp emptyFC (var "e1") [var "acc"]) [NmApp emptyFC (var "f") [var "elem"]])

||| The loop of a consumer over a chain.
consumerDefinition : Consumer -> List Kind -> NamedDef
consumerDefinition c ks =
    let name = consumerName c ks
        fs = map (var . stageName) (indices ks)
        recur = \own => call name (fs ++ own ++ [var "rest"])
    in case c of
            CFoldl => loopDefinition ks ["g", "acc"] (var "acc")
                          (\v => recur [var "g", NmApp emptyFC (NmApp emptyFC (var "g") [var "acc"]) [v]])
                          (recur [var "g", var "acc"])
            CFoldr => loopDefinition ks ["g", "z"] (var "z")
                          (\v => NmApp emptyFC (NmApp emptyFC (var "g") [v]) [recur [var "g", var "z"]])
                          (recur [var "g", var "z"])
            -- upstream's `foldMap`: `foldl (\acc, elem => (<+>) acc (f elem)) neutral`, the monoid a record
            -- of those two (its `foldMap` body, as the named IR shows it)
            CFoldMap =>
                MkNmFun (map (local . stageName) (indices ks) ++ [local "m", local "f", local "xs"])
                        (call (consumerName CFoldl ks) (fs ++ [foldMapStep, monoidCase (var "e2"), var "xs"]))
            CLength => loopDefinition ks ["n"] (var "n")
                          (\v => recur [NmOp emptyFC (Add IntegerType) [var "n", NmPrimVal emptyFC (BI 1)]])
                          (recur [var "n"])

||| The consumer over segments: each segment folded by its own loop, the result of one the start of
||| the next (`foldr` the other way round, so its function still runs on the last element first).
segDefinition : Consumer -> List (List Kind) -> NamedDef
segDefinition c kss =
    MkNmFun (map local (concatMap stageParams numbered ++ own ++ map listName numbered)) $
        case c of
             CFoldl => foldl (\acc, sg => seg sg (\a => [var "g", a]) acc) (var "acc") numbered
             CFoldr => foldr (\sg, acc => seg sg (\a => [var "g", a]) acc) (var "z") numbered
             CLength => foldl (\acc, sg => seg sg (\a => [a]) acc) (var "n") numbered
             CFoldMap => NmLet emptyFC (local "step") foldMapStep $
                             foldl (\acc, sg => seg sg (\a => [var "step", a]) acc) (monoidCase (var "e2")) numbered
  where
    numberedFrom : Nat -> List (List Kind) -> List (Nat, List Kind)
    numberedFrom _ [] = []
    numberedFrom i (ks :: rest) = (i, ks) :: numberedFrom (S i) rest

    numbered : List (Nat, List Kind)
    numbered = numberedFrom 0 kss

    stageParams : (Nat, List Kind) -> List String
    stageParams (i, ks) = map (\j => "s" ++ show i ++ "f" ++ show j) (indices ks)

    listName : (Nat, List Kind) -> String
    listName (i, _) = "l" ++ show i

    own : List String
    own = case c of
               CFoldl => ["g", "acc"]
               CFoldr => ["g", "z"]
               CLength => ["n"]
               CFoldMap => ["m", "f"]

    loopC : Consumer
    loopC = case c of
                 CFoldMap => CFoldl
                 other => other

    -- the loop of one segment, `own'` its own arguments around the accumulator
    seg : (Nat, List Kind) -> (NamedCExp -> List NamedCExp) -> NamedCExp -> NamedCExp
    seg sg own' acc = call (consumerName loopC (snd sg)) (map var (stageParams sg) ++ own' acc ++ [var (listName sg)])

||| The walker `f` with a chain of these stages for its list: its own definition, each element first
||| through the stages. One a stage drops goes on to the rest with every other argument as it was;
||| a kept one is the walker's element, and its one call on the rest (of itself or of the walker the
||| rest goes to) a call of that walker's copy for the same stages.
thruDefinition : Name -> Walker -> List Kind -> NamedDef
thruDefinition f w ks =
    MkNmFun (map (local . stageName) (indices ks) ++ w.params) $
        NmConCase emptyFC (NmLocal emptyFC listParam)
            [ MkNConAlt (builtin "NIL") NIL (Just 0) [] w.onNil
            , MkNConAlt (builtin "CONS") CONS (Just 1) [xin, w.rest]
                  (buildStages 0 ks (NmLocal emptyFC xin) (\v => NmLet emptyFC w.elem v onCons') skip) ]
            Nothing
  where
    name : Name
    name = thruName f ks

    fs : List NamedCExp
    fs = map (var . stageName) (indices ks)

    xin : Name
    xin = local "rc2_x"

    listParam : Name
    listParam = fromMaybe xin (head' (drop w.pos w.params))

    skip : NamedCExp
    skip = call name (fs ++ replaceAt w.pos (NmLocal emptyFC w.rest) (map (NmLocal emptyFC) w.params))

    retarget : NamedCExp -> NamedCExp
    retarget e = if isRestCall w.next w.nextArity w.nextPos w.rest e
                    then (case e of
                               NmApp fc _ as => NmApp fc (NmRef fc (thruName w.next ks)) (fs ++ as)
                               other => other)
                    else mapSubs retarget e

    onCons' : NamedCExp
    onCons' = retarget w.onCons

wantedName : Wanted -> Name
wantedName (WDiv d) = divertedName d
wantedName (WFuse ks t) = fusedName ks t
wantedName (WConsume c ks) = consumerName c ks
wantedName (WSeg c kss) = segName c kss
wantedName (WThru f _ ks) = thruName f ks

wantedDefinition : Wanted -> NamedDef
wantedDefinition (WDiv d) = definition d
wantedDefinition (WFuse ks t) = fusedDefinition ks t
wantedDefinition (WConsume c ks) = consumerDefinition c ks
wantedDefinition (WSeg c kss) = segDefinition c kss
wantedDefinition (WThru f w ks) = thruDefinition f w ks

||| Every program definition rewritten, and the diverted functions that are called
||| added (each calls itself, so its own body needs no rewriting).
export
applyListDivert : (fuse : Bool) -> Maybe NamedCExp -> List (Name, FC, NamedDef) -> (Maybe NamedCExp, List (Name, FC, NamedDef))
applyListDivert fuse main defs =
    let (main', s0) = the (Maybe NamedCExp, Used) $ case main of
                           Just m => let (m', s) = divertCalls fuse ws m in (Just m', s)
                           Nothing => (Nothing, noUsed)
        (defs', used) = foldr (\(n, fc, d), (acc, s) => let (d', s') = rewriteDef d in ((n, fc, d') :: acc, unionUsed s s')) (the (List (Name, FC, NamedDef)) [], s0) defs
        have = SortedSet.fromList (map (\(n, _, _) => n) defs)
        -- a second run (after inlining) finds the definitions of the first
        added = [ (wantedName w, emptyFC, wantedDefinition w) | (_, w) <- SortedMap.toList used, not (contains (wantedName w) have) ]
    in (main', defs' ++ added)
  where
    ws : Walkers
    ws = if fuse then walkersOf (defs ++ [(divertedName DZipWith, emptyFC, definition DZipWith)]) else SortedMap.empty

    rewriteDef : NamedDef -> (NamedDef, Used)
    rewriteDef (MkNmFun args b) = let (b', s) = divertCalls fuse ws b in (MkNmFun args b', s)
    rewriteDef (MkNmError b) = let (b', s) = divertCalls fuse ws b in (MkNmError b', s)
    rewriteDef d = (d, noUsed)
