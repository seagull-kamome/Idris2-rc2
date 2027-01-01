module Lint

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Ownership-anomaly checker over `Language.RCExpr.AST`'s parsed
-- `.rcexpr` tree: flags a `Boxed` local read (or dropped) again after
-- its owned reference count already reached zero -- the exact bug
-- class `Compiler.RC2.Opts.Sink` had (three separate root causes, all
-- fixed in this session's own history), found there by hours of
-- manual dump-tracing. This module exists so that class of bug is
-- caught mechanically instead. Tool-specific logic (unlike
-- `Language.RCExpr.AST`/`Lexer`/`Parser`, which live in `rc2base`
-- itself as reusable library modules) -- lives alongside
-- `RcexprLint.idr`, not installed as a library.
--
-- Scope: this module is the use-after-free/double-drop check only (the
-- leak check is `Leak`, the borrow statistics `Borrow`) -- a bounded,
-- well-defined dataflow problem --
-- walks each `def`'s body maintaining a live-reference count per
-- `Boxed` local, starting from the def's own `args=[...]` (non-
-- `Boxed`/non-`RVar` locals are never tracked, they have no refcount
-- to drop). `dup`/`drop`/`free`/`releaseReuse`/every `postDrop=`
-- adjust a local's count; any other read of a `Boxed` local already
-- at zero is a use-after-free, any drop of one already at zero is a
-- double-drop. Branches (`cmp`/`case`) fork the count map into each
-- arm independently -- an anomaly inside one arm doesn't depend on
-- what the other arm did. What follows a branching `let` value sees
-- each local as the arms left it when they all agree on it
-- (`joinArms`), and as it was before the branch otherwise; full-path
-- merging is the leak check's (`Leak`).
--
-- Known imprecision: a `case`-alt's own bound variables (`RConAlt`'s
-- `args : List Int`) have no `Rep` in this dump at all (`Pretty.idr`
-- never prints one for them -- `Compiler.RC2.RCExp.RConAlt` itself
-- doesn't carry one either, the field's real type lives only in the
-- constructor's own type information, which isn't part of this
-- grammar). Treated as `Boxed`, borrowing its scrutinee's reference
-- (`Entry`) -- the common case for a normalized RC tree -- rather than
-- left untracked; an occasional false positive here (a field that's
-- actually native, read after its scrutinee is dropped) is easier to
-- notice and dismiss by hand than a silently-skipped real bug would be.

import Language.RCExpr.AST

import Data.List
import Data.Maybe
import Data.SortedMap
import Data.SortedSet
import Data.String

%default covering

||| What consumed an owned reference, as `Leak`'s walk sees it; the
||| borrow statistics (`Borrow`) are built from these.
public export
data Consumer
  = ByDrop
  | ByCall String Nat Bool
  | ByStore String
  | ByReturn
  | ByReuse
  | ByApply String
  | ByLoop Bool
  | ByAlias Int

public export
data AnomalyKind = UseAfterFree | DoubleDrop
                 | Leak | TokenLeak | OverConsume | LoopImbalance | BranchImbalance
                 | EmptyCase | RetWidth | NativeFieldDrop | NativeFieldDup | JoinEdge | DuplicateMemo
                 | Unknown String
                 -- `Leak`'s walk reports what it saw as well as what it found, for
                 -- `Borrow`: a reference spent (and how many the local still owns
                 -- afterwards, whether it is a `case` field, whether the walk is
                 -- inside a loop), or `dup`s taken. Never printed as a finding.
                 | Spent Consumer Int Bool Bool
                 | Duped Int Bool

public export
Show AnomalyKind where
  show UseAfterFree = "use-after-free"
  show DoubleDrop = "double-drop"
  show Leak = "leak"
  show TokenLeak = "reuse-token-leak"
  show OverConsume = "over-consume"
  show LoopImbalance = "loop-imbalance"
  show BranchImbalance = "branch-imbalance"
  show EmptyCase = "empty-case"
  show RetWidth = "ret-width"
  show NativeFieldDrop = "native-field-drop"
  show NativeFieldDup = "native-field-dup"
  show JoinEdge = "join-edge"
  show DuplicateMemo = "duplicate-memo"
  show (Unknown what) = "unknown " ++ what
  show (Spent _ _ _ _) = "spent"
  show (Duped _ _) = "duped"

public export
record Anomaly where
  constructor MkAnomaly
  defName : String
  kind    : AnomalyKind
  var     : Int
  context : String

public export
Show Anomaly where
  show (MkAnomaly dn DuplicateMemo _ ctx) = dn ++ ": duplicate-memo (" ++ ctx ++ ")"
  show a = a.defName ++ ": v" ++ show a.var ++ " " ++ show a.kind ++ " (" ++ a.context ++ ")"

||| One tracked (`Boxed`) local: the references it owns itself, and,
||| for a field bound by a `case` alt, the scrutinee it was taken from.
||| A field starts out owning nothing -- it borrows its scrutinee's own
||| reference, and stays readable only while that scrutinee (or,
||| transitively, *its* parent) is alive or it has been `dup`'d. This is
||| what rc2's own `annotate`/`Reuse` rely on: a field read after its
||| scrutinee is dropped needs a `dup` first.
record Entry where
  constructor MkEntry
  owned : Nat
  parent : Maybe Int

||| A local absent from this map is either never `Boxed` or out of
||| scope -- never checked either way (`checkRead`/`doDrop` both treat
||| "absent" as "not tracked", not as dead).
OwnState : Type
OwnState = SortedMap Int Entry

owning : Nat -> Entry
owning n = MkEntry n Nothing

||| Whether local `i` still has a reference to read through: its own, or
||| a live parent's. An untracked local always counts as alive.
alive : OwnState -> Int -> Bool
alive st i = case lookup i st of
    Nothing => True
    Just e => e.owned > 0 || maybe False (alive st) e.parent

isBoxedRep : RRep -> Bool
isBoxedRep Boxed = True
isBoxedRep (NativeRep _) = False

checkRead : String -> String -> OwnState -> RCLocal -> List Anomaly
checkRead defName ctx st (RVar i) =
    if alive st i then [] else [MkAnomaly defName UseAfterFree i ctx]
checkRead _ _ _ _ = []

||| A case with no alternative: a crash when it has no default either, and the default itself when it has
||| one. `RConCase`/`RConstCase` cannot be built so (`NonEmpty`), so one in a dump is a pass that left it
||| or a dump from an older rc2.
emptyCase : String -> RCLocal -> List a -> Maybe b -> List Anomaly
emptyCase dn sc [] Nothing = [MkAnomaly dn EmptyCase (case sc of RVar i => i; _ => 0) "case with no alternatives"]
emptyCase dn sc [] (Just _) = [MkAnomaly dn EmptyCase (case sc of RVar i => i; _ => 0) "case with a default and no alternative"]
emptyCase _ _ (_ :: _) _ = []

||| The width `N` of a by-value struct Rep, spelled `RetN` or `RetN:layout` (`Compiler.RC2.Pretty`).
retWidth : RRep -> Maybe Nat
retWidth (NativeRep s) = case unpack s of
    'R' :: 'e' :: 't' :: rest =>
        let (ds, after) = span isDigit rest
        in if null ds || not (null after || take 1 after == [':']) then Nothing
           else Just (cast (the Integer (cast (pack ds))))
    _ => Nothing
retWidth Boxed = Nothing

||| A `case` on a struct a worker returns (`Ret<N>`) has no alternative with more than `N` fields: the
||| struct has no room for them, so the C would name a member that does not exist (`DualABI.structSites`
||| leaves such an alt out, `fitsStruct`). `widths` is the struct locals in scope and their width.
retWidthWalk : String -> SortedMap Int Nat -> RCExp -> List Anomaly
retWidthWalk dn ws (RLetIn v rep value body) =
    retWidthWalk dn ws value
    ++ retWidthWalk dn (maybe ws (\n => insert v n ws) (retWidth rep)) body
retWidthWalk dn ws (RCmp _ _ _ t f) = retWidthWalk dn ws t ++ retWidthWalk dn ws f
retWidthWalk dn ws (RConCaseNode sc alts mDef) =
    let tooWide = case sc of
            RVar s => case lookup s ws of
                Just n => [MkAnomaly dn RetWidth s ("alt " ++ a.conName ++ " has " ++ show (length a.args)
                                                    ++ " fields, the struct is " ++ show n ++ " wide")
                          | a <- alts, length a.args > n]
                Nothing => []
            _ => []
    in tooWide ++ concatMap (\a => retWidthWalk dn ws a.altBody) alts ++ maybe [] (retWidthWalk dn ws) mDef
retWidthWalk dn ws (RConstCaseNode _ alts mDef) =
    concatMap (\a => retWidthWalk dn ws a.altBody) alts ++ maybe [] (retWidthWalk dn ws) mDef
retWidthWalk dn ws (RDupNode _ _ b) = retWidthWalk dn ws b
retWidthWalk dn ws (RDropNode _ b) = retWidthWalk dn ws b
retWidthWalk dn ws (RFreeNode _ b) = retWidthWalk dn ws b
retWidthWalk dn ws (RReleaseReuseNode _ b) = retWidthWalk dn ws b
retWidthWalk dn ws (RReuseOfferNode _ _ _ b) = retWidthWalk dn ws b
retWidthWalk dn ws (RLoopNode _ _ _ b) = retWidthWalk dn ws b
retWidthWalk dn ws (RJoinNode _ _ s b) = retWidthWalk dn ws s ++ retWidthWalk dn ws b
retWidthWalk dn ws (RMemoizeNode _ _ b) = retWidthWalk dn ws b
retWidthWalk _ _ _ = []

||| Every `jump` targets a `join` it sits in the scope of, and passes one argument per parameter, Boxed
||| for a Boxed one and native of the same type for a native one (`Compiler.RC2.Emit.emitJump` assigns
||| them pairwise). `reps` is the locals in scope whose `Rep` the dump gives (a case field has none),
||| `labels` the joins in scope.
joinEdgeWalk : String -> SortedMap Int RRep -> SortedMap String (List (Int, RRep)) -> RCExp -> List Anomaly
joinEdgeWalk dn reps labels (RLetIn v rep value body) =
    joinEdgeWalk dn reps labels value ++ joinEdgeWalk dn (insert v rep reps) labels body
joinEdgeWalk dn reps labels (RCmp _ _ _ t f) = joinEdgeWalk dn reps labels t ++ joinEdgeWalk dn reps labels f
joinEdgeWalk dn reps labels (RConCaseNode _ alts mDef) =
    concatMap (\a => joinEdgeWalk dn reps labels a.altBody) alts ++ maybe [] (joinEdgeWalk dn reps labels) mDef
joinEdgeWalk dn reps labels (RConstCaseNode _ alts mDef) =
    concatMap (\a => joinEdgeWalk dn reps labels a.altBody) alts ++ maybe [] (joinEdgeWalk dn reps labels) mDef
joinEdgeWalk dn reps labels (RDupNode _ _ b) = joinEdgeWalk dn reps labels b
joinEdgeWalk dn reps labels (RDropNode _ b) = joinEdgeWalk dn reps labels b
joinEdgeWalk dn reps labels (RFreeNode _ b) = joinEdgeWalk dn reps labels b
joinEdgeWalk dn reps labels (RReleaseReuseNode _ b) = joinEdgeWalk dn reps labels b
joinEdgeWalk dn reps labels (RReuseOfferNode _ _ _ b) = joinEdgeWalk dn reps labels b
joinEdgeWalk dn reps labels (RLoopNode ps _ _ b) = joinEdgeWalk dn (foldl (\m, (i, r) => insert i r m) reps ps) labels b
joinEdgeWalk dn reps labels (RMemoizeNode _ _ b) = joinEdgeWalk dn reps labels b
joinEdgeWalk dn reps labels (RJoinNode l ps s b) =
    let shadows = if isJust (lookup l labels) then [MkAnomaly dn JoinEdge 0 ("join " ++ l ++ " inside a join with the same label")] else []
    in shadows ++ joinEdgeWalk dn reps (insert l ps labels) s
       ++ joinEdgeWalk dn (foldl (\m, (i, r) => insert i r m) reps ps) labels b
joinEdgeWalk dn reps labels (RJumpNode l args) = case lookup l labels of
    Nothing => [MkAnomaly dn JoinEdge (firstVar args) ("jump to " ++ l ++ " outside its join")]
    Just ps =>
        if length args /= length ps
           then [MkAnomaly dn JoinEdge (firstVar args) ("jump " ++ l ++ " passes " ++ show (length args)
                                                        ++ " argument(s) for " ++ show (length ps) ++ " parameter(s)")]
           else concat (zipWith3 mismatch [1 .. length args] args ps)
  where
    firstVar : List RCLocal -> Int
    firstVar (RVar i :: _) = i
    firstVar (_ :: xs) = firstVar xs
    firstVar [] = 0

    -- A `let` may bind an `InlineNative` value that the jump reads as a native one.
    slot : RRep -> RRep
    slot (NativeRep r) = NativeRep (if isPrefixOf "Inline" r then substr 6 (length r) r else r)
    slot Boxed = Boxed

    sameSlot : RRep -> RRep -> Bool
    sameSlot Boxed Boxed = True
    sameSlot (NativeRep a) (NativeRep b) = a == b
    sameSlot _ _ = False

    mismatch : Nat -> RCLocal -> (Int, RRep) -> List Anomaly
    mismatch k (RVar i) (_, want) = case lookup i reps of
        Just got => if sameSlot (slot got) (slot want) then []
                    else [MkAnomaly dn JoinEdge i ("jump " ++ l ++ " argument " ++ show k ++ " is " ++ show got
                                                   ++ ", the parameter " ++ show want)]
        Nothing => []
    mismatch _ _ _ = []
joinEdgeWalk _ _ _ _ = []

checkReads : String -> String -> OwnState -> List RCLocal -> List Anomaly
checkReads defName ctx st = concatMap (checkRead defName ctx st)

||| A drop spends one of the local's own references. A field that owns
||| none cannot give one back even while its scrutinee is alive: that
||| would release a reference only the scrutinee holds.
doDrop : String -> String -> (OwnState, List Anomaly) -> RCLocal -> (OwnState, List Anomaly)
doDrop defName ctx (st, anomalies) (RVar i) = case lookup i st of
    Nothing => (st, anomalies)
    Just (MkEntry (S n) p) => (insert i (MkEntry n p) st, anomalies)
    Just (MkEntry Z _) => (st, anomalies ++ [MkAnomaly defName DoubleDrop i ctx])
doDrop _ _ acc _ = acc

doDrops : String -> String -> OwnState -> List RCLocal -> (OwnState, List Anomaly)
doDrops defName ctx st vars = foldl (doDrop defName ctx) (st, []) vars

||| `RDupNode`'s own `count` is already the *total* number of extra
||| references gained (`Pretty.idr`'s `dup v` -> 1, `dup v xN` -> N,
||| `Language.RCExpr.Parser.dupG`'s own reading of that). A dup reads
||| the local, so it has to be alive.
doDup : String -> OwnState -> RCLocal -> Int -> (OwnState, List Anomaly)
doDup defName st v@(RVar i) n = case lookup i st of
    Nothing => (st, [])
    Just e => ( insert i ({ owned $= (+ integerToNat (cast n)) } e) st
              , checkRead defName "dup" st v )
doDup _ st _ _ = (st, [])

||| Every alt constant of a `case` carries the dump's `u:` mark (an
||| always-unboxed constant type, `Compiler.RC2.Pretty.immediateMark`): the
||| scrutinee holds a tagged immediate (`Compiler.RC2.Types.typedConstScrutinees`).
export
typedImmediateAlts : List RConstAlt -> Bool
typedImmediateAlts [] = False
typedImmediateAlts alts = all (\a => isPrefixOf "u:" a.constVal) alts

||| The locals a `u:` case scrutinises (`typedImmediateAlts`), anywhere in
||| `e`.
export
uCaseLocals : SortedSet Int -> RCExp -> SortedSet Int
uCaseLocals acc (RLetIn _ _ value body) = uCaseLocals (uCaseLocals acc value) body
uCaseLocals acc (RCmp _ _ _ t f) = uCaseLocals (uCaseLocals acc t) f
uCaseLocals acc (RConCaseNode _ alts mDef) =
    let acc' = foldl (\s, a => uCaseLocals s a.altBody) acc alts
    in maybe acc' (uCaseLocals acc') mDef
uCaseLocals acc (RConstCaseNode sc alts mDef) =
    let acc0 = case sc of
                    RVar v => if typedImmediateAlts alts then insert v acc else acc
                    _ => acc
        acc' = foldl (\s, a => uCaseLocals s a.altBody) acc0 alts
    in maybe acc' (uCaseLocals acc') mDef
uCaseLocals acc (RDupNode _ _ b) = uCaseLocals acc b
uCaseLocals acc (RDropNode _ b) = uCaseLocals acc b
uCaseLocals acc (RFreeNode _ b) = uCaseLocals acc b
uCaseLocals acc (RReleaseReuseNode _ b) = uCaseLocals acc b
uCaseLocals acc (RReuseOfferNode _ _ _ b) = uCaseLocals acc b
uCaseLocals acc (RLoopNode _ _ _ b) = uCaseLocals acc b
uCaseLocals acc (RJoinNode _ _ s b) = uCaseLocals (uCaseLocals acc s) b
uCaseLocals acc (RMemoizeNode _ _ b) = uCaseLocals acc b
uCaseLocals acc _ = acc

||| Reference count seeded on a `u:`-case local: effectively unlimited, so
||| it is never dead (a field read after its scrutinee is dropped, an
||| immediate copied out of the cell at alt entry) and a drop or dup of it
||| in the dump (the `noboolfield` form keeps them) never underflows.
immediateRefs : Nat
immediateRefs = 1000000000

||| An op whose result is an immediate although it runs on the boxed path (rc2's
||| `Types.immediateResultOp`: a `Char` out of a string, a cast to a small type); a
||| `Boxed` local bound to one is seeded like a `u:`-case local. A cast is spelled as
||| `Show (PrimFn _)` prints it in the dump, `cast-<from>-<to>` (not the runtime's
||| `cast_<from>_to_<to>`).
export
immediateOp : String -> Bool
immediateOp op =
    op == "op_strindex" || op == "op_strhead"
    || (isPrefixOf "cast-" op && any (\t => isSuffixOf ("-" ++ t) op) ["Char", "Bits8", "Bits16", "Bits32", "Int8", "Int16", "Int32"])

immediateValue : RCExp -> Bool
immediateValue (ROpNode False op _ _) = immediateOp op
-- the op sits under the `let`s of its own operands (rc2's ANF)
immediateValue (RLetIn _ _ _ b) = immediateValue b
immediateValue (RDupNode _ _ b) = immediateValue b
immediateValue (RDropNode _ b) = immediateValue b
immediateValue _ = False

isImmediateEntry : Entry -> Bool
isImmediateEntry e = e.owned >= immediateRefs

||| The state a branching node continues with, which matters when it is a
||| `let`'s value: for each local tracked before it, the arms' own entry
||| when every arm that falls through ends with the same one, and the
||| entry before the branch otherwise (a call consuming an argument is
||| not modelled, so arms that pass different locals to calls disagree on
||| those). An arm ending in `crash` or a `jump` does not fall through.
joinArms : OwnState -> List (RCExp, OwnState) -> OwnState
joinArms st arms =
    case map snd (filter (fallsThrough . fst) arms) of
         [] => st
         ss => foldl (\acc, (i, e) => insert i (agreed i e ss) acc) empty (SortedMap.toList st)
  where
    same : Entry -> Entry -> Bool
    same a b = a.owned == b.owned && a.parent == b.parent

    agreed : Int -> Entry -> List OwnState -> Entry
    agreed i e ss =
        case map (lookup i) ss of
             Just a :: rest => if all (\m => maybe False (same a) m) rest then a else e
             _ => e

    fallsThrough : RCExp -> Bool
    fallsThrough (RCrashNode _) = False
    fallsThrough (RJumpNode _ _) = False
    fallsThrough (RLetIn _ _ _ b) = fallsThrough b
    fallsThrough (RDupNode _ _ b) = fallsThrough b
    fallsThrough (RDropNode _ b) = fallsThrough b
    fallsThrough _ = True

mutual
  walk : String -> OwnState -> RCExp -> (OwnState, List Anomaly)
  walk dn st (RV loc) = (st, checkRead dn "RV" st loc)
  walk dn st (RCall _ _ args) = (st, checkReads dn "call" st args)
  walk dn st (RCallRep _ _ postDrop args) =
      let readAs = checkReads dn "callRep args" st args
          (st', dropAs) = doDrops dn "callRep postDrop" st postDrop
      in (st', readAs ++ dropAs)
  walk dn st (RCallFFI _ postDrop args) =
      let readAs = checkReads dn "callFFIInline args" st args
          (st', dropAs) = doDrops dn "callFFIInline postDrop" st postDrop
      in (st', readAs ++ dropAs)
  walk dn st (RPartial _ _ args) = (st, checkReads dn "partial" st args)
  walk dn st (RDelayNode _ _ caps) = (st, checkReads dn "delay" st caps)
  walk dn st (RApply _ c args) =
      (st, checkRead dn "apply target" st c ++ checkReads dn "apply args" st args)
  walk dn st (RLetIn var rep value body) =
      let (stAfterValue, valueAs) = walk dn st value
          stWithVar = if isBoxedRep rep then insert var (owning (if immediateValue value then immediateRefs else 1)) stAfterValue else stAfterValue
          (stFinal, bodyAs) = walk dn stWithVar body
      in (stFinal, valueAs ++ bodyAs)
  walk dn st (RConstruct _ _ args reuseFrom) =
      (st, checkReads dn "con args" st args
             ++ maybe [] (checkRead dn "con reuse" st) reuseFrom)
  walk dn st (RRetPackNode _ _ fields) = (st, concatMap (checkRead dn "retpack field" st) fields)
  walk dn st (RStackConNode _ _ fields) = (st, concatMap (checkRead dn "stackcon field" st) fields)
  walk dn st (ROpNode _ _ args postDrop) =
      let readAs = checkReads dn "op args" st args
          (st', dropAs) = doDrops dn "op postDrop" st postDrop
      in (st', readAs ++ dropAs)
  walk dn st (RExtPrimNode _ _ args postDrop) =
      let readAs = checkReads dn "extprim args" st args
          (st', dropAs) = doDrops dn "extprim postDrop" st postDrop
      in (st', readAs ++ dropAs)
  walk dn st (RForceNode _ v postDrop) =
      let readAs = checkRead dn "force" st v
          (st', dropAs) = doDrops dn "force postDrop" st postDrop
      in (st', readAs ++ dropAs)
  walk dn st (RStructGetNode sv _ postDrop) =
      let readAs = checkRead dn "structGet" st sv
          (st', dropAs) = doDrops dn "structGet postDrop" st postDrop
      in (st', readAs ++ dropAs)
  walk dn st (RStructSetNode sv _ value postDrop) =
      let readAs = checkRead dn "structSet target" st sv ++ checkRead dn "structSet value" st value
          (st', dropAs) = doDrops dn "structSet postDrop" st postDrop
      in (st', readAs ++ dropAs)
  walk dn st (RHoleNode cell _) = (st, checkRead dn "hole" st cell)
  walk dn st (RFillNode hole value postDrop) =
      let readAs = checkRead dn "fill hole" st hole ++ checkRead dn "fill value" st value
          (st', dropAs) = doDrops dn "fill postDrop" st postDrop
      in (st', readAs ++ dropAs)
  walk dn st (RCmp _ args postDrop whenTrue whenFalse) =
      let readAs = checkReads dn "cmp args" st args
          (stAfterDrop, dropAs) = doDrops dn "cmp postDrop" st postDrop
          (stTrue, trueAs) = walk dn stAfterDrop whenTrue
          (stFalse, falseAs) = walk dn stAfterDrop whenFalse
      in (joinArms stAfterDrop [(whenTrue, stTrue), (whenFalse, stFalse)], readAs ++ dropAs ++ trueAs ++ falseAs)
  walk dn st (RConCaseNode sc alts mDef) =
      let readAs = checkRead dn "case scrutinee" st sc
                 ++ emptyCase dn sc alts mDef
          arms = map (\a => (a.altBody, walkConAlt dn st sc a)) alts
                   ++ maybe [] (\b => [(b, walk dn st b)]) mDef
      in (joinArms st (map (\(b, (s, _)) => (b, s)) arms), readAs ++ concatMap (snd . snd) arms)
  walk dn st (RConstCaseNode sc alts mDef) =
      let readAs = checkRead dn "case scrutinee" st sc
                 ++ emptyCase dn sc alts mDef
          arms = map (\b => (b, walk dn st b)) (map (.altBody) alts ++ toList mDef)
      in (joinArms st (map (\(b, (s, _)) => (b, s)) arms), readAs ++ concatMap (snd . snd) arms)
  walk dn st (RPrim _) = (st, [])
  walk dn st RErasedNode = (st, [])
  walk dn st (RCrashNode _) = (st, [])
  walk dn st (RDupNode var count body) =
      let (st', dupAs) = doDup dn st var count
          (stFinal, bodyAs) = walk dn st' body
      in (stFinal, dupAs ++ bodyAs)
  walk dn st (RDropNode vars body) =
      let (st', dropAs) = doDrops dn "drop" st vars
          (stFinal, bodyAs) = walk dn st' body
      in (stFinal, dropAs ++ bodyAs)
  walk dn st (RFreeNode var body) =
      let (st', dropAs) = doDrop dn "free" (st, []) var
          (stFinal, bodyAs) = walk dn st' body
      in (stFinal, dropAs ++ bodyAs)
  walk dn st (RReleaseReuseNode var body) =
      let (st', dropAs) = doDrop dn "releaseReuse" (st, []) var
          (stFinal, bodyAs) = walk dn st' body
      in (stFinal, dropAs ++ bodyAs)
  -- Either path leaves every `dupOnShared` field owning one reference
  -- (dup'd on the shared path, handed over from the reserved cell on
  -- the unique one), and every `dropOnUnique` field owning none
  -- (handed over and dropped at once on the unique path, never
  -- acquired on the shared one).
  walk dn st (RReuseOfferNode sc dupOnShared dropOnUnique body) =
      let readAs = checkRead dn "reuseOffer scrutinee" st sc
                     ++ checkReads dn "reuseOffer dupOnShared" st dupOnShared
                     ++ checkReads dn "reuseOffer dropOnUnique" st dropOnUnique
          st' = foldl (\s, v => fst (doDup dn s v 1)) st dupOnShared
          (stFinal, bodyAs) = walk dn st' body
      in (stFinal, readAs ++ bodyAs)
  walk dn st (RLoopNode params initial prologueDrop body) =
      let readAs = checkReads dn "loop initial" st initial
          (stAfterDrop, dropAs) = doDrops dn "loop prologueDrop" st prologueDrop
          -- Loop params (fresh `Boxed`-or-not locals rebound each
          -- iteration) get the same treatment as a con-alt's own
          -- bound vars -- see this module's own top-of-file note.
          stWithParams = foldl (\s, (i, r) => if isBoxedRep r then insert i (owning 1) s else s) stAfterDrop params
          (stFinal, bodyAs) = walk dn stWithParams body
      in (stFinal, readAs ++ dropAs ++ bodyAs)
  walk dn st (RLoopContinueNode args postDrop) =
      let readAs = checkReads dn "continue loop args" st args
          (st', dropAs) = doDrops dn "continue loop postDrop" st postDrop
      in (st', readAs ++ dropAs)
  -- The body is closed but for its params, and walked once although each
  -- jump hands them what its own arguments held (one reference, several, or
  -- a field's borrowed one): they are never dead here, and `Leak` follows
  -- each jump into the body (rc2's doc/join-points.md).
  walk dn st (RJoinNode _ params scope body) =
      let (stFinal, scopeAs) = walk dn st scope
          stBody = foldl (\s, (i, r) => if isBoxedRep r then insert i (owning immediateRefs) s else s) st params
          (_, bodyAs) = walk dn stBody body
      in (stFinal, scopeAs ++ bodyAs)
  walk dn st (RJumpNode _ args) = (st, checkReads dn "jump args" st args)
  walk dn st (RMemoizeNode _ _ body) = walk dn st body

  -- A field borrows from a tracked scrutinee (see `Entry`); from an
  -- untracked one (a constant, or a local this walk never saw bound)
  -- it is assumed to own its reference, as before.
  walkConAlt : String -> OwnState -> RCLocal -> RConAlt -> (OwnState, List Anomaly)
  walkConAlt dn st sc alt =
      let fieldEntry = case sc of
                            RVar s => if isJust (lookup s st) then MkEntry 0 (Just s) else owning 1
                            _ => owning 1
          -- A field of a `u:` case (seeded by `lintDef`) is a copied-out immediate.
          bind = \s, i => case lookup i s of
                               Just e => if isImmediateEntry e then s else insert i fieldEntry s
                               Nothing => insert i fieldEntry s
          stWithArgs = foldl bind st alt.args
      in walk dn stWithArgs alt.altBody

||| The params of every `join` and the args of every `jump` in `e`, by label.
joinsAndJumps : RCExp -> (List (String, List Int), List (String, List RCLocal))
                -> (List (String, List Int), List (String, List RCLocal))
joinsAndJumps (RLetIn _ _ value body) acc = joinsAndJumps body (joinsAndJumps value acc)
joinsAndJumps (RCmp _ _ _ t f) acc = joinsAndJumps f (joinsAndJumps t acc)
joinsAndJumps (RConCaseNode _ alts mDef) acc =
    let acc' = foldl (\a, alt => joinsAndJumps alt.altBody a) acc alts
    in maybe acc' (\d => joinsAndJumps d acc') mDef
joinsAndJumps (RConstCaseNode _ alts mDef) acc =
    let acc' = foldl (\a, alt => joinsAndJumps alt.altBody a) acc alts
    in maybe acc' (\d => joinsAndJumps d acc') mDef
joinsAndJumps (RDupNode _ _ b) acc = joinsAndJumps b acc
joinsAndJumps (RDropNode _ b) acc = joinsAndJumps b acc
joinsAndJumps (RFreeNode _ b) acc = joinsAndJumps b acc
joinsAndJumps (RReleaseReuseNode _ b) acc = joinsAndJumps b acc
joinsAndJumps (RReuseOfferNode _ _ _ b) acc = joinsAndJumps b acc
joinsAndJumps (RLoopNode _ _ _ b) acc = joinsAndJumps b acc
joinsAndJumps (RJoinNode l ps s b) acc =
    let (joins, jumps) = joinsAndJumps b (joinsAndJumps s acc)
    in ((l, map fst ps) :: joins, jumps)
joinsAndJumps (RJumpNode l args) (joins, jumps) = (joins, (l, args) :: jumps)
joinsAndJumps (RMemoizeNode _ _ b) acc = joinsAndJumps b acc
joinsAndJumps _ acc = acc

||| `u` and the locals a `jump` passes in the place of a `join` param in it:
||| the jump only copies the immediate, so it is one too even where nothing
||| but that param is ever scrutinised.
throughJumps : List (String, List Int) -> List (String, List RCLocal) -> SortedSet Int -> SortedSet Int
throughJumps joins jumps u =
    let u' = foldl add u jumps in if u' == u then u else throughJumps joins jumps u'
  where
    add : SortedSet Int -> (String, List RCLocal) -> SortedSet Int
    add s (l, args) = case lookup l joins of
        Nothing => s
        Just ps => foldl (\s', (p, a) => case a of
                                              RVar v => if contains p s' then insert v s' else s'
                                              _ => s') s (zip ps args)

seedImmediates : RCExp -> OwnState -> OwnState
seedImmediates body st =
    let (joins, jumps) = joinsAndJumps body ([], [])
        u = throughJumps joins jumps (uCaseLocals empty body)
    in foldl (\s, i => insert i (owning immediateRefs) s) st (Prelude.toList u)

||| One `def`'s own anomalies, starting from its own `args=[...]`
||| (`Boxed` args get an initial live count of 1; a `RCErrorDef`/
||| `RCCon`/`RCForeign` has no `args` to seed from -- an error def's
||| own free variables are simply never tracked, `RCCon`/`RCForeign`
||| have no body to walk at all).
export
lintDef : String -> RCDef -> List Anomaly
lintDef name (RCFun args _ _ body) =
    let initial = foldl (\s, (i, r) => if isBoxedRep r then insert i (owning 1) s else s) (the OwnState empty) args
        widths : SortedMap Int Nat := fromList (mapMaybe (\(i, r) => map (\n => (i, n)) (retWidth r)) args)
    in snd (walk name (seedImmediates body initial) body) ++ retWidthWalk name widths body
       ++ joinEdgeWalk name (fromList args) empty body
lintDef name (RCErrorDef body) = snd (walk name (seedImmediates body (the OwnState empty)) body) ++ retWidthWalk name empty body
                                 ++ joinEdgeWalk name empty empty body
lintDef _ (RCCon _ _ _) = []
lintDef _ (RCForeign _) = []

||| Every memoize site gets its own block-local static in C. The same CAF
||| must occur at most once in the entire dump, including within a single def.
memoNames : RCExp -> List String -> List String
memoNames (RMemoizeNode n _ b) acc = n :: memoNames b acc
memoNames (RLetIn _ _ v b) acc = memoNames v (memoNames b acc)
memoNames (RCmp _ _ _ t f) acc = memoNames t (memoNames f acc)
memoNames (RConCaseNode _ alts d) acc =
    foldr (\a, ns => memoNames a.altBody ns) (maybe acc (flip memoNames acc) d) alts
memoNames (RConstCaseNode _ alts d) acc =
    foldr (\a, ns => memoNames a.altBody ns) (maybe acc (flip memoNames acc) d) alts
memoNames (RDupNode _ _ b) acc = memoNames b acc
memoNames (RDropNode _ b) acc = memoNames b acc
memoNames (RFreeNode _ b) acc = memoNames b acc
memoNames (RReleaseReuseNode _ b) acc = memoNames b acc
memoNames (RReuseOfferNode _ _ _ b) acc = memoNames b acc
memoNames (RLoopNode _ _ _ b) acc = memoNames b acc
memoNames (RJoinNode _ _ s b) acc = memoNames s (memoNames b acc)
memoNames _ acc = acc

memoSites : RCDef -> List String
memoSites (RCFun _ _ _ body) = memoNames body []
memoSites (RCErrorDef body) = memoNames body []
memoSites _ = []

||| Every anomaly across a whole parsed program, in `def` order.
export
lintProgram : RCProgram -> List Anomaly
lintProgram = go empty
  where
    go : SortedMap String String -> RCProgram -> List Anomaly
    go seen [] = []
    go seen ((dn, def) :: rest) =
        let (seen', issues) = foldl (recordSite dn) (seen, []) (memoSites def)
        in lintDef dn def ++ reverse issues ++ go seen' rest
      where
        recordSite : String -> (SortedMap String String, List Anomaly) -> String -> (SortedMap String String, List Anomaly)
        recordSite owner (first, issues) n = case lookup n first of
            Nothing => (insert n owner first, issues)
            Just prev => (first, MkAnomaly owner DuplicateMemo 0 (n ++ " already memoized in " ++ prev) :: issues)
