||| Pipeline orchestration, in broad strokes (`toRCDefs` and
||| `compileExprWhole` have the exact order and the stages each
||| `--directive noXXX` turns off):
||| 1. On the case trees, before lifting: `Delay` CAFs (`LazyCaf`),
|||    inlining (`InlineCExp`), dead arguments (`DeadArgs`), world arity
|||    raising (`ArityRaiseCExp`)
||| 2. Lambda lifting + normalization into RCExp (`Compiler.RC2.RC`)
||| 3. Constant folding (`ConstFold`), case into tails (`PushCon`),
|||    closure/constant-constructor specialization (`SpecClosure`),
|||    folds that return a function (`FoldrLoop`), early inline (`LateInline`)
||| 4. Nested comparison merge (`CmpMerge`), single-force lazy values
|||    (`LazyFold`), world arity raising again
|||    (`ArityRaise`), TRMC (`Trmc`, `TrmcWrap`), difference lists (`ClosureCtx`),
|||    CAF memoization (`insertMemoize`)
||| 5. RC annotation, constructor reuse, native shadow caching (`RC`,
|||    `Reuse`, `ConAltNative`)
||| 6. Loop/tail call conversion (`MutualLoop`, `Loop`)
||| 7. Late inline (`LateInline`), applied-closure folding (`ArityRaise`),
|||    post-RC case into tails (`PushCon`)
||| 8. Branch-local sinking (`Sink`), dual ABI, null parameters and struct
|||    return (`DualABI`, `NullParams`), reuse re-check (`Reuse`)
||| 9. Forwarder aliases (`FwdAlias`), dead-code elimination (`DeadCode`),
|||    dup/drop push-down (`PushDown`),
|||    dup/drop cancellation, leaf tail calls (`LeafTail`), borrowed
|||    parameters (`BorrowParams`), dead variable erasure (`DeadVars`),
|||    cancellation and merging (`DupMerge`), function dedup (`FunDedup`, whole program only)
||| 10. C generation (`Emit`) and C compiler invocation (`CC`)
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.RC2

import Compiler.RC2.Opts.Acting
import Compiler.RC2.Opts.ArityRaise
import Compiler.RC2.Opts.ArityRaiseCExp
import Compiler.RC2.Opts.ClosureCtx
import Compiler.RC2.Opts.DeadArgs
import Compiler.RC2.Opts.IncCse
import Compiler.RC2.Opts.Trmc
import Compiler.RC2.Opts.TrmcWrap
import Compiler.RC2.CC
import Compiler.RC2.Opts.BorrowParams
import Compiler.RC2.Opts.CmpMerge
import Compiler.RC2.Opts.ConAltNative
import Compiler.RC2.Opts.ConstFields
import Compiler.RC2.Opts.ConstFold
import Compiler.RC2.Opts.DeadCode
import Compiler.RC2.Opts.DualABI
import Compiler.RC2.Opts.DropNullParams
import Compiler.RC2.Opts.DeadVars
import Compiler.RC2.Opts.DupMerge
import Compiler.RC2.Opts.FoldrLoop
import Compiler.RC2.Opts.LeafTail
import Compiler.RC2.LibraryFiles
import Compiler.RC2.Opts.ListDivert
import Compiler.RC2.Opts.DeadFields
import Compiler.RC2.Opts.Pending
import Compiler.RC2.Opts.KnownPartial
import Compiler.RC2.Opts.Powers
import Compiler.RC2.Opts.PushApply
import Compiler.RC2.Opts.FunDedup
import Compiler.RC2.Opts.FwdAlias
import Compiler.RC2.Opts.StackCon
import Compiler.RC2.Opts.PushDown
import Compiler.RC2.Emit
import Compiler.RC2.Emit.Util
import Compiler.RC2.Opts.InlineCExp
import Compiler.RC2.Pretty
import Compiler.RC2.Opts.PushCon
import Compiler.RC2.RC
import Compiler.RC2.RCExp
import Compiler.RC2.Opts.Reuse
import Compiler.RC2.Opts.SpecClosure
import Compiler.RC2.Opts.LateInline
import Compiler.RC2.Opts.LazyCaf
import Compiler.RC2.Opts.LazyFold
import Compiler.RC2.Opts.MutualLoop
import Compiler.RC2.Opts.NullParams
import Compiler.RC2.Opts.CalleeTable
import Compiler.RC2.Opts.Loop
import Compiler.RC2.Opts.Sink
import Compiler.RC2.Opts.NativeUse
import Compiler.RC2.Stage
import Compiler.RC2.Opts.StrictNative
import Compiler.RC2.Opts.StaticEval
import Compiler.RC2.Opts.TargetOs
import Compiler.RC2.Types
import Compiler.RC2.Util
import Compiler.RC2.Opts.ShareSubtrees
import Compiler.RC2.Opts.JoinPoints

import Compiler.Common

import Core.CompileExpr
import Core.Directory
import Core.Env
import Core.Value

import Data.DPair
import Data.IORef
import Data.SortedMap
import Data.SortedSet
import Data.String as String

import Idris.Syntax

import System
import System.Directory
import System.File

import Libraries.Utils.Path

%default covering

||| The locals `Types.typedConstScrutinees` finds, when the field rule
||| (`--directive noboolfield`) is on: `Reuse` and `ConAltNative` then leave a
||| constructor field in that set out of their own dup/drop/offer lists.
immOf : Bool -> RCExp -> SortedSet RCLocal
immOf on body = if on then typedConstScrutinees body else empty

||| Compiler.RC2.Opts.Reuse's pass runs after Compiler.RC2.RC's normalize+
||| annotate are both fully done (it relies on `annotate`'s own RDrop
||| lists -- see its own module note), on each definition's body
||| independently -- reuse offers never cross a function boundary.
applyReuse : (nested : Bool) -> (unpack : Bool) -> (fieldCase : Bool) -> RCDef -> RCDef
applyReuse nested unpack fc (MkRCFun args retRep isWorker body) = MkRCFun args retRep isWorker (resolveReuse nested unpack (immOf fc body) body)
applyReuse nested unpack fc (MkRCError body) = MkRCError (resolveReuse nested unpack (immOf fc body) body)
applyReuse _ _ _ d@(MkRCCon _ _ _) = d
applyReuse _ _ _ d@(MkRCForeign _ _ _) = d

||| Callees of at most this many `RCExp` nodes are spliced at every call site
||| in the early inline (`--directive notinyinline` turns it off).
tinyCalleeSize : Nat
tinyCalleeSize = 8

||| Node count of one definition.
defSize : RCDef -> Nat
defSize (MkRCFun _ _ _ b) = nodeCount b
defSize (MkRCError b) = nodeCount b
defSize _ = 1

||| Among the names `wanted`, those whose definition has a different size in
||| `after` than in `before` (same names, same order): what a fold changed.
changedNames : (wanted : Name -> Bool) -> List (Name, RCDef) -> List (Name, RCDef) -> SortedSet Name
changedNames wanted before after = SortedSet.fromList (catMaybes (zipWith diff before after))
  where
    diff : (Name, RCDef) -> (Name, RCDef) -> Maybe Name
    diff (n, d) (_, d') = if wanted n && defSize d /= defSize d' then Just n else Nothing

||| Cap on the early inline's rounds after the first. Only a guard: it stops by
||| itself once a round splices nothing.
maxEarlyInlineRounds : Nat
maxEarlyInlineRounds = 8

||| Iteration cap for `foldConstProgram`'s fixpoint loop. Hitting it only
||| leaves some CAFs un-inlined (a missed optimisation), never an incorrect
||| fold. Why 8 and not 4: rc2/doc/const-caf-fold.md, "CAF boundary crossing".
maxConstFoldIterations : Nat
maxConstFoldIterations = 8

||| Nanosecond threshold for `toRCDefs`'s own per-definition
||| `logTimeOver` diagnostic around `Compiler.RC2.Opts.Loop.applyLoop` (500ms)
||| -- see that call site's own comment.
slowApplyLoopThresholdNs : Integer
slowApplyLoopThresholdNs = 500000000

||| Runs `Compiler.RC2.Opts.ConstFold.foldConstDef` over every definition in
||| `defs0` (Phase 1 output from `Compiler.RC2.RC.normalizeProgram`),
||| rebuilding `CafTable` after each pass and looping while its key count
||| still grows, up to `maxConstFoldIterations`; see
||| rc2/doc/const-caf-fold.md. Each round is `logTime`d at level 3 as
||| `round n/m` (`n` reaching `m` means the cap bound it). Per-round times
||| are only indicative (laziness; cf. `Compiler.RC2.Opts.LateInline.applyLateInline`),
||| the round count is exact.
|||
||| `knownCons`: `False` under `--directive noknowncon`, turning off
||| `ConstFold`'s known-constructor fold here (the clones
||| `Compiler.RC2.Opts.SpecClosure` folds itself keep it).
foldConstProgram : {auto c : Ref Ctxt Defs} -> (knownCons : Bool) -> List (Name, RCDef) -> Core (List (Name, RCDef))
foldConstProgram knownCons defs0 = go 1 maxConstFoldIterations empty 0 defs0
  where
    -- Threads the table's own key count alongside it instead of
    -- re-deriving it via `length (SortedMap.toList table)` (O(n log n))
    -- on every one of up to `maxConstFoldIterations` rounds -- a key
    -- only ever contributes to this count the first time it's seen,
    -- since re-inserting an already-present key overwrites its value
    -- without growing the table.
    rebuildTable : List (Name, RCDef) -> (CafTable, Nat)
    rebuildTable = foldl step (empty, 0)
      where
        step : (CafTable, Nat) -> (Name, RCDef) -> (CafTable, Nat)
        step (tbl, cnt) (n, d) =
            case cafValueOf d of
                 Nothing => (tbl, cnt)
                 Just v => case lookup n tbl of
                                Just _  => (insert n v tbl, cnt)
                                Nothing => (insert n v tbl, cnt + 1)

    go : Nat -> Nat -> CafTable -> Nat -> List (Name, RCDef) -> Core (List (Name, RCDef))
    go _ Z _ _ defs = pure defs
    go round (S fuel) table count defs = do
        (folded, table', count') <-
            logTime 3 "rc2: ConstFold (round \{show round}/\{show maxConstFoldIterations}, \{show count} CAFs in)" $
              -- Only round 1 folds known constructors: later rounds
              -- differ only by CAF substitution, which seldom leaves a
              -- constructor newly non-escaping -- not worth a use walk
              -- per round (rc2/doc/constructor-escape-analysis.md).
              -- `pure $ let ...`, not `let` statements in a `do`: those run
              -- before `logTime` starts its clock (code-style-Idris2.md).
              pure $ let folded = map (\(n, d) => (n, foldConstDef (knownCons && round == 1) table d)) defs
                         (table', count') = rebuildTable folded
                     in (folded, table', count')
        if count' == count
           then pure folded
           else go (S round) fuel table' count' folded

||| A top-level value is shared even if evaluating it allocates an IORef.
||| A function that loses its last parameter is still a computation per call.
||| Share such a result only when evaluation has no effect (doc/caf-memoization.md).
insertMemoize : (cafs, thunks : SortedSet Name) -> (beforeTrmc : List (Name, RCDef)) ->
                List (Name, RCDef) -> List (Name, RCDef)
insertMemoize cafs thunks beforeTrmc defs =
    -- Check before TRMC introduces holes and fills into pure constructors.
    let table = SortedMap.fromList beforeTrmc in map (wrap table) defs
  where
    wrap : SortedMap Name RCDef -> (Name, RCDef) -> (Name, RCDef)
    wrap table nd@(n, d@(MkRCFun [] retRep isWorker body)) =
        -- A Delay's lazy cell already memoizes its thunk per cell.
        if contains n thunks || isJust (cafValueOf d) then nd
        else if contains n cafs || effectFree table [n]
                then (n, MkRCFun [] retRep isWorker (RMemoize EmptyFC n retRep body))
                else nd
    wrap _ nd = nd

||| The values to share even if evaluating them has an effect: the definitions
||| without arguments before DeadArgs removes parameters and specialization makes
||| new functions, except what CSE made of the rest of an action.
originalCafs : List (Name, FC, NamedDef) -> SortedSet Name
originalCafs defs =
    difference (SortedSet.fromList (MN "__mainExpression" 0 :: mapMaybe caf defs))
               (actingShares (map (\(n, _, d) => (n, d)) defs))
  where
    caf : (Name, FC, NamedDef) -> Maybe Name
    caf (n, _, MkNmFun [] _) = Just n
    caf _ = Nothing

isDelay : LiftOrigin -> Bool
isDelay (FromDelay _) = True
isDelay FromLambda = False

||| Arity raising before lifting (doc/world-arity-raising.md).
raiseNamed : {auto c : Ref Ctxt Defs} -> List String -> Maybe NamedCExp -> List (Name, FC, NamedDef) -> Core (Maybe NamedCExp, List (Name, FC, NamedDef))
raiseNamed disabled main defs =
    if stageOff NoArityRaise disabled then pure (main, defs)
    else logTime 2 "rc2: Arity raise" $ applyArityRaiseCExp main defs

||| Functions that map over their own result at every step, in one walk, while `map` still has its name.
powersNamed : {auto c : Ref Ctxt Defs} -> List String -> List (Name, FC, NamedDef) -> Core (List (Name, FC, NamedDef))
powersNamed disabled defs =
    if stageOff NoPowers disabled then pure defs
    else logTime 2 "rc2: Powers of a function" $ applyPowers defs

||| rc2's inlining (`noinline` turns it off with the case-of-case
||| collapse), before lifting.
inlineNamed : {auto c : Ref Ctxt Defs} -> List String -> Maybe (SortedSet Name) -> Maybe NamedCExp -> List (Name, FC, NamedDef) -> Core (Maybe NamedCExp, List (Name, FC, NamedDef))
inlineNamed disabled keep main defs =
    if stageOff NoInline disabled then pure (main, defs)
    else logTime 2 "rc2: Inline (before lifting)" $ inlineCExp (if stageOff NoInlineCalls disabled then 0 else inlineCallsThreshold) (not (stageOff NoConstFold disabled)) keep main defs

||| The "Early inline" stage of `toRCDefs`: `LateInline`'s single-caller
||| splicing, run before RC annotation, with the folds it makes possible.
||| `--directive notinyinline` sets the tiny-callee size to 0; `strict`,
||| `directives` and `roots` are `toRCDefs`'s own, `defs0` the definitions
||| `SpecClosure`/`SpecConstCon` left.
|||
||| One splice, then what it exposes: partials the bind left applied, the
||| refold, the push into tails. The first round always runs to the end;
||| another follows while the last one changed something (at most
||| `maxEarlyInlineRounds` more), since each can expose a tiny callee the one
||| before could not see. `carry` is what the previous round changed
||| (`Nothing`, the first round: everything), `resume` the analysis state to
||| continue from. rc2/doc/inlining.md, "Rounds are incremental".
earlyInlineRounds : {auto c : Ref Ctxt Defs} -> {auto v : Ref VarId Int} -> Maybe Strict -> List String -> (roots : List Name)
                 -> List (Name, RCDef) -> Core (List (Name, RCDef))
earlyInlineRounds strict directives roots defs0 = do
    let tiny : Nat = if stageOff NoTinyInline directives then 0 else tinyCalleeSize
    let foldOne : RCDef -> Core RCDef
        foldOne d = do
            d1 <- if stageOff NoPushApply directives then pure d else pushApplyDef d
            d2 <- case foldSingleForceDef d1 of
                       MkRCFun a r w b => (\b' => MkRCFun a r w b') <$> foldKnownPartials b
                       other => pure other
            pure (foldConstDef True empty d2)
        round : Maybe (SortedSet Name) -> Maybe (Carried, SortedSet Name) -> List (Name, RCDef)
             -> Core (Bool, Maybe (SortedSet Name), Maybe (Carried, SortedSet Name), List (Name, RCDef))
        round carry resume ds = do
            (spliced, state, ds0) <- applyLateInlineWith strict tiny "Early inline" True roots (map snd resume) resume ds
            let wanted : Name -> Bool
                wanted n = case carry of
                                Nothing => True
                                Just cs => contains n cs || contains n spliced
            folded <- logTime 3 "rc2: Early inline (folds)" $
                        traverse (\(n, d) => if wanted n then (\d' => (n, d')) <$> foldOne d else pure (n, d)) ds0
            let foldChanged = changedNames wanted ds0 folded
            (pushed, pushNames) <- if stageOff NoPushCon directives then pure (folded, SortedSet.empty)
                                      else logTime 3 "rc2: Early inline (PushCon)" $ applyPushConNames folded
            -- The next round re-folds what this one changed or spliced into, and
            -- resumes the analysis from this one's state, told that every
            -- definition folded or pushed into here has changed whether or not
            -- its size did.
            let touched = SortedSet.union pushNames spliced
            let rewritten = map (SortedSet.union touched) carry
            pure ( not (null touched) || not (null foldChanged)
                 , Just (SortedSet.union foldChanged touched)
                 , (,) <$> state <*> rewritten   -- only once a round has a `carry`
                 , pushed )
        rounds : Nat -> Maybe (SortedSet Name) -> Maybe (Carried, SortedSet Name) -> List (Name, RCDef) -> Core (List (Name, RCDef))
        rounds Z _ _ ds = pure ds
        rounds (S k) carry resume ds = do
            (changed, carry', resume', ds') <- round carry resume ds
            if changed then rounds k carry' resume' ds' else pure ds'
    (changed, carry, resume, first) <- round Nothing Nothing defs0
    if changed then rounds maxEarlyInlineRounds carry resume first else pure first

||| Optional pipeline-stage disabling via `--directive no<stagename>`,
||| for A/B regression isolation without editing `toRCDefs` itself and
||| rebuilding `idris2-rc2`. See `rc2/doc/directives.md` for the full
||| stage list, why `noreuse` isn't (and can't safely be) among them,
||| and why `nomain` is a real directive but not a stage disable.
|||
||| `roots`: names `Compiler.RC2.Opts.DeadCode.pruneDeadDefs` must never drop
||| regardless of reachability -- `main`'s own well-known entry name
||| (`MN "__mainExpression" 0`, `Compiler.Common`) plus the `%export`ed
||| names (rc2/doc/export-support.md), both supplied by `compileExpr`'s
||| own call site. An incremental compile (`incCompile`) passes
||| `DeadArgs.moduleRoots`.
|||
||| `incremental`: the module is compiled on its own (rc2/doc/incremental-
||| compile.md). Unread constant fields and shared subtrees are
||| whole-program passes. (The one definition kind that cannot be
||| compiled on its own, a `getField`/`setField` whose struct and field
||| names are not literals, is dropped earlier, by `normalizeProgram`.)
toRCDefs : {auto c : Ref Ctxt Defs} -> {auto v : Ref VarId Int} -> Maybe Strict -> List String -> (incremental : Bool) -> (roots : List Name)
        -> (cafs, thunks : SortedSet Name) -> List (Name, RCDef) -> Core (List (Name, RCDef))
toRCDefs strict0 directives incremental roots cafs thunks preFolded = do
    folded <- unlessOff [NoConstFold] directives preFolded $
        logTime 2 "rc2: ConstFold (whole-program fixpoint)" $ foldConstProgram (not (stageOff NoKnownCon directives)) preFolded
    -- doc/constructor-escape-analysis.md's "Rewrite B": after ConstFold,
    -- whose known-constructor fold it relies on to finish each push, and
    -- before the specialization passes, so their clones start pushed.
    pushed <- unlessOff [NoPushCon, NoConstFold] directives folded $
        logTime 2 "rc2: Push case into tails" $ applyPushCon folded
    -- doc/speculative-closure-specialization.md: strictly after
    -- ConstFold (so RUnderApp targets it already resolved are visible)
    -- and strictly before insertMemoize/Phase 2 below -- a kept clone
    -- is just one more plain MkRCFun by the time either of those see
    -- it, needing no special-casing of its own from either.
    -- doc/constant-constructor-specialization.md: the same pipeline
    -- position and the same three steps as the closure case above, for
    -- the argument shape it cannot see -- a dictionary that gets
    -- destructured rather than applied. It consumes the pass above's
    -- own clones (a clone is an ordinary MkRCFun by now) and its own
    -- clones are likewise ordinary by the time insertMemoize/Phase 2
    -- see them.
    dictSpecialized <- if (stageOff NoSpecClosure directives) && (stageOff NoSpecConstCon directives)
                          then pure pushed
                          else logTime 2 "rc2: Speculative specialization (closure + constant-constructor rounds)" $
                                 applySpecRounds (not (stageOff NoSpecClosure directives)) (not (stageOff NoSpecConstCon directives)) pushed
    -- rc2/doc/foldr-loop.md: after the dictionaries are resolved, before the
    -- early inline, which makes a loop of what this leaves.
    (foldrLoops, foldrLooped) <- unlessOff [NoFoldrLoop] directives (empty, dictSpecialized) $
        logTime 2 "rc2: Foldr loops" $ applyFoldrLoop pushed dictSpecialized
    -- doc/constructor-escape-analysis.md's "The shapes `LateInline`
    -- creates": LateInline's single-caller splicing, run early here (rounds
    -- in `earlyInlineRounds`), before RC annotation, so ConstFold's folds
    -- and PushCon see what it exposes. No callee in a call cycle (it may
    -- still need Loop conversion) and no CAF (not memoized yet) qualifies
    -- this early. The splices are refolded and re-pushed here; the later
    -- LateInline stage handles whatever is left.
    earlyInlined <- unlessOff [NoEarlyInline, NoLateInline, NoConstFold] directives foldrLooped $
        logTime 2 "rc2: Early inline" $ tailCallsOfLoops foldrLoops <$> earlyInlineRounds strict0 directives roots foldrLooped
    -- doc/caf-memoization.md: after ConstFold and specialization,
    -- strictly before Phase 2 (toRCDefPostFold's own
    -- annotateDef needs to see RMemoize already in place -- see RC.idr's
    -- own `annotate` case for it).
    -- Once more: the passes since expose sites the first run could not
    -- see (an inlined `bind`, say), and a function raised then is a
    -- bare wrapper, whose sites call its raised version directly.
    -- A local lazy value forced once becomes a call, once inlining has
    -- brought delays and forces together (doc/lazy-memoization.md).
    cmpMerged <- unlessOff [NoCmpMerge] directives earlyInlined $
        logTime 2 "rc2: Merge nested comparisons" $ pure $ map (\(n, d) => (n, mergeCmpDef d)) earlyInlined
    lazyFolded <- logTime 2 "rc2: Lazy fold" $ pure $ map (\(n, d) => (n, foldSingleForceDef d)) cmpMerged
    -- Count forces before splitting a delay across mutually exclusive arms.
    builtLate <- unlessOff [NoSink] directives lazyFolded $
        logTime 2 "rc2: Sink cells" $ pure $ map (\(n, d) => (n, sinkBuiltDef d)) lazyFolded
    reraised <- unlessOff [NoArityRaise] directives builtLate $
        logTime 2 "rc2: Arity raise (after early inline)" $ applyArityRaise builtLate
    (trmced, trmcHoles) <- unlessOff [NoTrmc] directives (reraised, []) $ logTime 2 "rc2: TRMC" $ applyTrmc reraised
    (wrapped, wrapHoles) <- unlessOff [NoTrmc, NoTrmcWrap] directives (trmced, []) $ logTime 2 "rc2: TRMC through wrappers" $ applyTrmcWrap trmced
    (ctxed, ctxHoles) <- unlessOff [NoCtx] directives (wrapped, []) $ logTime 2 "rc2: Closure contexts" $ applyClosureCtx wrapped
    let strict = showNatives (TPrim IntType) (trmcHoles ++ wrapHoles ++ ctxHoles) strict0
    memoized0 <- logTime 2 "rc2: CAF memoization" $ pure (insertMemoize cafs thunks reraised ctxed)
    -- doc/shared-subtrees.md: FunDedup's merge first, unless it is off.
    memoized <- if stageOff NoShareSubtrees directives || incremental then pure memoized0
                  else logTime 2 "rc2: Shared subtrees" $
                         pure (applyShareSubtrees (if stageOff NoFunDedup directives then memoized0 else dedupFuns roots memoized0))
    reused <- logTime 2 "rc2: RC annotate + Reuse + ConAltNative" $
                traverse (\(n, d) => do
                  d1 <- toRCDefPostFold (not (stageOff NoBoolCase directives)) d
                  let fieldCase = not (stageOff NoBoolCase directives) && not (stageOff NoBoolField directives) && not (maybe False closed strict)
                  let d2 = applyReuse (not (stageOff NoReuseNested directives)) (not (stageOff NoDropSpec directives)) fieldCase d1
                  d3 <- if stageOff NoConAltNative directives then pure d2 else applyConAltNative strict fieldCase d2
                  pure (n, d3)) memoized
    (merged, noPromotes, strictML) <- if stageOff NoMutualLoop directives then pure (reused, SortedMap.empty, strict) else logTime 2 "rc2: Mutual loop" $ applyMutualLoop strict reused
    looped <- unlessOff [NoLoop] directives merged $ logTime 2 "rc2: Loop conversion" $ do
                        calleeTable <- logTime 3 "rc2: Loop conversion (build callee table)" $ pure (buildCalleeTable strictML merged)
                        -- `logTimeOver` (unconditional, not gated behind
                        -- `--timing`) rather than one `logTime` call per
                        -- definition -- this stage's own cost turned out
                        -- to concentrate in a handful of pathologically
                        -- large individual bodies rather than being
                        -- spread evenly (see `rc2/doc/loop-conversion.md`'s
                        -- "Bugs found and fixed" #7), so a per-definition
                        -- threshold naming *which* one is slow is more
                        -- useful here than one more aggregate number.
                        logTime 3 "rc2: Loop conversion (apply)" $
                          traverse (\(n, d) =>
                                      logTimeOver slowApplyLoopThresholdNs
                                           (pure ("rc2: Loop conversion (apply) slow definition: " ++ show n))
                                           (do d' <- applyLoop strictML calleeTable (fromMaybe SortedSet.empty (lookup n noPromotes)) n d; pure (n, d'))) merged
    -- rc2/doc/inlining.md's "Criterion B, revisited": strictly after
    -- Loop/MutualLoop conversion, so a self- or mutually-tail-recursive
    -- candidate's own recursion has already collapsed into RLoop/
    -- RLoopContinue -- not a further RAppName call this pass would
    -- otherwise have to refuse to inline. Strictly before DualABI, so
    -- this pass only ever sees a callee's own original (always RBoxed)
    -- top-level params, never a dual-ABI worker/wrapper split.
    inlined <- unlessOff [NoLateInline] directives looped $
        logTime 2 "rc2: Late inline" $ applyLateInline strictML "Late inline" False roots looped
    -- doc/world-arity-raising.md's "Post-RC fold": a closure LateInline
    -- left built and applied at once becomes a call.
    applyFolded <- unlessOff [NoApplyFold] directives inlined $
        logTime 2 "rc2: Fold applied closures" $ pure (applyFoldApplied inlined)
    -- doc/constructor-escape-analysis.md's "What is left after Early
    -- inline, and the RC-aware fold": PushCon's push again, for what
    -- LateInline has created, with each known tail folded by hand
    -- as ownership is explicit. Before Sink and DualABI, so both
    -- still see the result.
    -- Off by default (`--directive latepushcon` turns it on): on
    -- idris2-lsp it folds 243 tails yet leaves the static constructor
    -- count unchanged (constructor-escape-analysis.md).
    latePushed <- if not (optInOn LatePushCon directives) || (stageOff NoPushCon directives)
                     then pure applyFolded
                     else logTime 2 "rc2: Push case into tails (post-RC)" $ applyPushConRC applyFolded
    sunkOnly <- unlessOff [NoSink] directives latePushed $
        logTime 2 "rc2: Sink" $ pure (applySink latePushed)
    -- doc/branch-sinking.md, "Closures": a closure sunk next to its `apply`.
    sunk <- unlessOff [NoSink, NoApplyFold] directives sunkOnly $
        logTime 2 "rc2: Fold applied closures (after Sink)" $ pure (applyFoldApplied sunkOnly)
    dualABId <- unlessOff [NoDualABI] directives sunk $ logTime 2 "rc2: DualABI" $ do
           let declaredParams := maybe SortedMap.empty (\s => (the Strict s).params) strictML
           let nullParams := if stageOff NoNullParams directives then SortedMap.empty
                                else nullParamTableFor declaredParams roots sunk
           -- doc/dual-abi.md, "Bool return": a function may return a local that
           -- each arm of a branch gives a native value. The rewrite below makes
           -- such a local native, but the workers are planned before it.
           typed <- unlessOff [NoBoolRet] directives sunk $
               logTime 3 "rc2: DualABI (typed branches)" $ pure $ applyCallSiteRewrite False empty sunk
           withNative <- logTime 3 "rc2: DualABI (workers)" $ applyDualABI strictML (not (stageOff NoBoolRet directives)) nullParams typed
           -- doc/struct-return.md
           withWorkers <- unlessOff [NoStructReturn] directives withNative $
               logTime 3 "rc2: DualABI (struct return)" $ applyStructReturn (not (stageOff NoMutualStruct directives)) withNative
           (ffiWorkers, ffiInlineMap) <- logTime 3 "rc2: DualABI (FFI worker table)" $ ffiWorkerTable sunk
           rewritten0 <- logTime 3 "rc2: DualABI (call-site rewrite)" $ pure $ applyCallSiteRewrite (not (stageOff NoBoolCase directives)) ffiWorkers withWorkers
           -- doc/dual-abi.md, "Bool return"
           rewritten <- unlessOff [NoBoolRet] directives rewritten0 $
               logTime 3 "rc2: DualABI (Bool return tail calls)" $ pure $ applyBoolReturnTails rewritten0
           inlined <- logTime 3 "rc2: DualABI (FFI inline)" $ pure $ inlineFFIWorkers ffiInlineMap rewritten
           -- doc/null-params.md, "Out of the worker's signature": last, once
           -- every worker and every call to one is in place.
           unlessOff [NoDropNullParams] directives inlined $
               logTime 3 "rc2: DualABI (drop NULL parameters)" $ pure $ applyDropNullParams roots inlined
    -- doc/reuse-analysis.md, "Re-checking dead offers after DualABI": before
    -- Dead code, PushDown, DupMerge and DeadVars, which then still see the result.
    rechecked <- unlessOff [NoReuseRecheck] directives dualABId $ logTime 2 "rc2: Reuse re-check" $
                           pure (map (\(n, d) => (n, recheckReuseDef (not (stageOff NoReuseNested directives)) d)) dualABId)
    -- rc2/doc/fwd-alias.md: before Dead code, which then drops the aliases.
    aliased <- unlessOff [NoFwdAlias] directives rechecked $
        logTime 2 "rc2: Forwarder aliases" $ pure (applyFwdAlias rechecked)
    pruned <- unlessOff [NoDeadCode] directives aliased $
        logTime 2 "rc2: Dead code elimination" $ pure (pruneDeadDefs roots aliased)
    -- rc2/doc/pushdown.md: a dup/drop run in front of a case moves into the arms.
    pushedDown <- unlessOff [NoPushDown] directives pruned $
        logTime 2 "rc2: Dup/drop push-down" $ pure (map (\(n, d) => (n, applyPushDown d)) pruned)
    -- Keep individual dups next to calls until BorrowParams has added
    -- their postDrops. Cancel adjacent pairs before LeafTail as before.
    earlyCancelled <- unlessOff [NoDupMerge] directives pushedDown $
        logTime 2 "rc2: Dup/drop cancel" $ pure (map (\(n, d) => (n, applyCancelDupDrop d)) pushedDown)
    -- rc2/doc/leaf-tail-calls.md: before Dead variable erasure, which reserves id 0.
    leafTailed <- unlessOff [NoLeafTail] directives earlyCancelled $
        logTime 2 "rc2: Leaf tail calls" $ applyLeafTail earlyCancelled
    -- rc2/doc/borrow-params.md: after every pass that decides a reuse or adds a
    -- direct call, and before the cancellation sweep below, which removes the
    -- `dup` of a caller that keeps what it lends.
    borrowed <- unlessOff [NoBorrowParams] directives leafTailed $
        logTime 2 "rc2: Borrowed parameters" $ pure (applyBorrowParams leafTailed)
    erased <- unlessOff [NoDeadVars] directives borrowed $
        logTime 2 "rc2: Dead variable erasure" $ pure (map (\(n, d) => (n, applyDeadVars (not (stageOff NoConstAlias directives)) d)) borrowed)
    -- Cancel drops exposed by BorrowParams and DeadVars before merging
    -- the remaining dups. Normalize runs for batching in Emit.
    cancelled <- unlessOff [NoDupMerge] directives erased $
        logTime 2 "rc2: Dup merge" $
                           pure (map (\(n, d) => (n, applyNormalizeRuns (applyDupMerge d))) erased)
    -- rc2/doc/dead-fields.md, "Constant constructors": only a whole
    -- program sees every reader of a field.
    unreadDropped <- if (stageOff NoConstFields directives) || incremental
                        then pure cancelled
                        else logTime 2 "rc2: Unread constant fields" $
                               pure (pruneDeadDefs roots (applyConstFields cancelled))
    -- In a module, moduleRoots protects names needed by other modules.
    deduped <- if stageOff NoFunDedup directives
                  then pure unreadDropped
                  else logTime 2 "rc2: Function dedup" $ pure (dedupFuns roots unreadDropped)
    stacked <- if stageOff NoStackCon directives
                  then pure deduped
                  else logTime 2 "rc2: Stack constructors" $ pure (applyStackCon deduped)
    if stageOff NoJoinPoints directives
       then pure stacked
       else logTime 2 "rc2: Join points" $ pure (map (\(n, d) => (n, applyJoinPoints d)) stacked)

||| `%cg rc2 inlineRuntime=<code>` companion to upstream's own
||| file-path-based `Compiler.Common.getExtraRuntime` -- splices the
||| value as literal C text directly instead of reading it from a file.
||| MUST stay on one line and MUST NOT end with a literal `}` -- see
||| `rc2/doc/directives.md` for why (both landmines are inherent to
||| Idris2's own `%cg` lexer/parser, not this function).
getInlineRuntime : List String -> String
getInlineRuntime directives = concat $ intersperse "\n" $ nub $ mapMaybe getArg $ reverse directives
  where
    getArg : String -> Maybe String
    getArg directive =
      let (k, v) = String.break (== '=') directive
      in if trim k == "inlineRuntime"
            then Just $ trim $ substr 1 (length v) v
            else Nothing

||| `%cg rc2 externStruct=<name>`, repeatable -- names of `Struct`
||| types `Emit.idr`'s `header` must not emit its own `typedef struct`
||| for, because `name` is already `typedef`'d by some included system/
||| library header instead. See `rc2/doc/directives.md` for the design
||| (in particular why the Idris-side field list stays purely nominal
||| for a name in this set) and `rc2/doc/c-struct-support.md`.
getExternStructs : List String -> SortedSet String
getExternStructs directives = SortedSet.fromList $ mapMaybe getArg directives
  where
    getArg : String -> Maybe String
    getArg directive =
      let (k, v) = String.break (== '=') directive
      in if trim k == "externStruct"
            then Just $ trim $ substr 1 (length v) v
            else Nothing

||| The C runtime text and the extern-struct set the active directives ask
||| `Emit.idr`'s `generateCSourceFile` to inject -- computed together because
||| both `compileExprWhole` and `incCompile` need this same pair.
||| `extraRuntime=<path>` / `inlineRuntime=<code>` splice C straight into the
||| generated output -- see rc2/doc/directives.md for the mechanism, the
||| `inlineRuntime` landmines, and the natural `%foreign "C:funcName"`
||| pairing. `externStruct=<name>` suppresses `header`'s own `typedef struct`
||| for a name already `typedef`'d by an included header.
runtimeInjection : List String -> Core (String, SortedSet String)
runtimeInjection directiveList = do
    extraRuntimeFiles <- getExtraRuntime directiveList
    let inlineRuntime = getInlineRuntime directiveList
    let injectedRuntime = extraRuntimeFiles ++ (if inlineRuntime == "" then "" else "\n" ++ inlineRuntime)
    let externStructs = getExternStructs directiveList
    pure (injectedRuntime, externStructs)

||| Names of top-level definitions whose upstream CExp body is exactly
||| `Delay e` (`MkNmFun [] (NmDelay _ _ _)`) -- the same shape
||| `Compiler.Scheme.Common`'s own `schDef` special-cases for a
||| memoized top-level lazy definition on the Chez backend (see
||| doc/lazy-memoization.md). rc2 memoizes such a definition too, once
||| `Compiler.RC2.Opts.LazyCaf` takes its `Delay` off (`RMemoize`); the
||| detection here only marks it in the dump, and is free: `CompileData.namedDefs` is populated unconditionally
||| by `getCompileDataWith` regardless of the requested `UsePhase`, so
||| no extra compilation pass is needed to build this set purely for
||| `dumprcexpr`'s own benefit (`Compiler.RC2.Pretty.prettyDef`'s
||| `lazyCAFs` parameter).
collectLazyCAFs : List (Name, FC, NamedDef) -> SortedSet Name
collectLazyCAFs = SortedSet.fromList . mapMaybe isLazyCAF
  where
    isLazyCAF : (Name, FC, NamedDef) -> Maybe Name
    isLazyCAF (n, _, MkNmFun [] (NmDelay _ _ _)) = Just n
    isLazyCAF _ = Nothing

||| Recognizes every CFType %export's own scope supports -- scalars,
||| Ptr/AnyPtr, GCPtr/GCAnyPtr (argument-position only; validateExport
||| itself rejects a GCPtr return, see its own doc comment), Integer,
||| String, and any Struct (by pointer, same marshalling as Ptr --
||| Emit/Util.idr's own cTypeOfCFType/extractValue/packCFType CFStruct cases
||| already alias CFPtr's verbatim) -- plus the PrimIO IO/IORes wrapper
||| (peeled to CFIORes so Compiler.RC2.Util's own peelIORes applies
||| uniformly afterward). Still nothing for Buffer/ForeignObj/CFUser/
||| CFFun -- deliberately out of %export's own scope (Buffer is a
||| known, separately-tracked gap; ForeignObj/CFUser/CFFun have no
||| %export-side marshalling story at all). Unlike %foreign's own
||| Compiler.CompileExpr.nfToCFType/getCFTypes (not reused here, since
||| those also accept CFFun/CFUser/CFBuffer/CFForeignObj), Ptr/GCPtr/
||| Struct are recognized by bare type-constructor name only (ignoring
||| namespace), mirroring upstream's own `getNArgs` precedent
||| (Compiler.CompileExpr) rather than requiring a specific namespace
||| the way the PrimIO IO/IORes case below still does.
exportNfToCFType : {auto c : Ref Ctxt Defs} -> Defs -> NF [] -> Core (Maybe CFType)
exportNfToCFType defs (NPrimVal _ (PrT ty)) = pure $ case ty of
    IntType => Just CFInt;  Int8Type => Just CFInt8;  Int16Type => Just CFInt16
    Int32Type => Just CFInt32; Int64Type => Just CFInt64
    Bits8Type => Just CFUnsigned8; Bits16Type => Just CFUnsigned16
    Bits32Type => Just CFUnsigned32; Bits64Type => Just CFUnsigned64
    DoubleType => Just CFDouble; CharType => Just CFChar
    IntegerType => Just CFInteger; StringType => Just CFString
    WorldType => Just CFWorld
-- `IO`/`IORes` are `data` types (`libs/prelude/PrimIO.idr`), so their `NTCon`
-- name is their declaration site's full name: `PrimIO.IO`, `PrimIO.IORes`.
exportNfToCFType defs (NTCon _ n _ args) = do
    fn <- toFullNames n
    case fn of
         NS ns (UN (Basic nm)) => case (nm, map snd args) of
             ("IO", [arg]) =>
                 if ns == mkNamespace "PrimIO"
                    then ioResult arg
                    else pure Nothing
             ("IORes", [arg]) =>
                 if ns == mkNamespace "PrimIO"
                    then ioResult arg
                    else pure Nothing
             ("Ptr", [_])     => pure $ Just CFPtr
             ("AnyPtr", [])   => pure $ Just CFPtr
             ("GCPtr", [_])   => pure $ Just CFGCPtr
             ("GCAnyPtr", []) => pure $ Just CFGCPtr
             -- The field list (the Struct type's second argument) is left
             -- empty on purpose: it only feeds the C typedef emitted for a
             -- getField/setField site (`Emit/Util.idr`'s `collectStructDefs`,
             -- from %foreign defs). %export marshals a struct as a `CFPtr`.
             ("Struct", [nArg, _]) => do
                 NPrimVal _ (Str sname) <- evalClosure defs nArg
                     | _ => pure Nothing
                 pure $ Just (CFStruct sname [])
             _ => pure Nothing
         _ => pure Nothing
  where
    ioResult : Closure [] -> Core (Maybe CFType)
    ioResult arg = do
      ty <- evalClosure defs arg
      let usual = map CFIORes <$> exportNfToCFType defs ty
      case ty of
        NTCon _ name _ [] => do
          full <- toFullNames name
          if full == NS (mkNamespace "Builtin") (UN (Basic "Unit"))
             then pure (Just (CFIORes CFUnit))
             else usual
        _ => usual
exportNfToCFType _ _ = pure Nothing

||| Peels every leading `Pi` off a normalized closed type, `Nothing` at
||| each position `exportNfToCFType` doesn't recognize -- mirrors
||| upstream's own `Compiler.CompileExpr.getCFTypes`, narrowed to
||| %export's own scalar-only vocabulary.
exportCFSignature : {auto c : Ref Ctxt Defs} -> NF [] -> Core (List (Maybe CFType), Maybe CFType)
exportCFSignature (NBind fc _ (Pi _ _ _ ty) sc) = do
    defs <- get Ctxt
    aty <- exportNfToCFType defs !(evalClosure defs ty)
    sc' <- sc defs (toClosure defaultOpts Env.empty (Erased fc Placeholder))
    (rest, ret) <- exportCFSignature sc'
    pure (aty :: rest, ret)
exportCFSignature t = do
    defs <- get Ctxt
    pure ([], !(exportNfToCFType defs t))

isCFWorld : CFType -> Bool
isCFWorld CFWorld = True
isCFWorld _ = False

||| %export's own allowlist -- distinct from `Compiler.RC2.Types`'s
||| `cfTypeNative` (a much narrower, purely-scalar predicate several
||| other codegen stages share for native/boxed Rep selection, and not
||| widened here to avoid changing any of their behaviour): Ptr, GCPtr,
||| Integer, String, and any Struct all have a real, already-working
||| %export marshalling path (`Emit/Util.idr`'s `packCFType`/`extractValue`)
||| that has nothing to do with Rep selection.
isExportableCFType : CFType -> Bool
isExportableCFType CFPtr          = True
isExportableCFType CFGCPtr        = True
isExportableCFType CFInteger      = True
isExportableCFType CFString       = True
isExportableCFType (CFStruct _ _) = True
isExportableCFType ty = case cfTypeNative ty of
    Just _  => True
    Nothing => False

exportSupportedTypesDesc : String
exportSupportedTypesDesc =
    "scalar (Int/Int8/Int16/Int32/Int64/Bits8/Bits16/Bits32/Bits64/Double/Char), Ptr, GCPtr, Integer, String, or struct (Struct)"

||| The `--directive`/`%cg rc2` directives with `target-os` settled
||| (`Compiler.RC2.Opts.TargetOs.withTargetOs`).
rc2Directives : {auto c : Ref Ctxt Defs} -> Core (List String)
rc2Directives = do
    ds <- getDirectives (Other "rc2")
    Right settled <- coreLift (withTargetOs ds)
        | Left msg => throw (UserError ("[rc2] " ++ msg))
    pure settled

||| The named case trees with `prim__codegen` and `prim__os` folded
||| (`Compiler.RC2.Opts.TargetOs.foldTargetPrims`), unless `noconstfold`.
targetPrimsFolded : List String -> Maybe NamedCExp -> List (Name, FC, NamedDef) -> (Maybe NamedCExp, List (Name, FC, NamedDef))
targetPrimsFolded ds main defs = if stageOff NoConstFold ds then (main, defs) else foldTargetPrimsProgram (targetOsOf ds) main defs

||| `Compiler.RC2.Opts.StaticEval` over the named case trees: the CAFs unless
||| `nocafeval` or `noconstfold`, and the calls too with `staticeval`.
staticEvalStage : {auto c : Ref Ctxt Defs} -> (round : String) -> List String -> Maybe NamedCExp -> List (Name, FC, NamedDef)
               -> Core (Maybe NamedCExp, List (Name, FC, NamedDef))
staticEvalStage round ds main defs =
    let calls = optInOn StaticEval ds in
    if calls || not (stageOff NoCafEval ds || stageOff NoConstFold ds)
       then do (m, defs', f) <- logTime 2 "rc2: Static evaluation \{round}" $ pure (applyStaticEval calls main defs)
               when ("timing" `elem` ds) $
                   coreLift $ putStrLn "TIMING rc2: StaticEval \{round}: \{show f.cafs} CAFs, \{show f.calls} calls folded"
               pure (m, defs')
       else pure (main, defs)

||| Phase 1 (lambda lifting and normalisation, `Compiler.RC2.RC`) and
||| every later stage, under one `VarId` counter for the whole compile
||| (`Compiler.RC2.Util`'s `VarId`; it starts at 1 because
||| `Compiler.RC2.Opts.DeadVars` reserves 0), with the struct table the
||| program's `%foreign` signatures declare.
lowerProgram : {auto c : Ref Ctxt Defs} -> List String -> (incremental : Bool) -> (roots : List Name) -> (cafs : SortedSet Name) -> Maybe (Bool, Declarations) ->
               Maybe NamedCExp -> List (Name, FC, NamedDef) -> Core (List (Name, RCDef), SortedMap Name LiftInfo)
lowerProgram disabled incremental roots cafs declared main defs = do
    _ <- newRef VarId 1
    structs <- logTime 3 "rc2: struct table" $ pure $
           foldl (\acc, (_, _, d) => case d of
                                        MkNmForeign _ fargs ret => foldl (flip collectStructDefs) (collectStructDefs ret acc) fargs
                                        _ => acc)
                 SortedMap.empty defs
    _ <- newRef StructTable structs
    (preFolded, infos) <- logTime 2 "rc2: Lambda lift + RC normalize" $ normalizeProgram incremental main defs
    -- `Delay` thunks, which their lazy cells memoize (`insertMemoize`).
    let thunks = SortedSet.fromList [n | (n, i) <- SortedMap.toList infos, isDelay i.origin]
    rc <- toRCDefs (map (\(closed, t) => strictOf closed t preFolded) declared) disabled incremental roots cafs thunks preFolded
    pure (rc, infos)

||| Validates one %export'ed name against its own real elaborated
||| type, deriving the native CFType signature the wrapper needs.
||| Throws a clear, attributable GenericMsg for any unsupported shape
||| (an argument/return type outside `isExportableCFType`'s own
||| allowlist, a GCPtr return specifically, arity mismatch from an
||| implicit/auto-implicit argument) -- same philosophy as the CFFun-
||| %foreign-return-type fix (`checkForeignReturn`, Compiler.RC2.RC):
||| fail immediately and attributably at the one point that still has
||| the declaration's own Name, not via a downstream mystery.
|||
||| `exported cdata`'s own Name is `Resolved` (Compiler.Common's
||| `getExports` calls `resolved`, not `toFullNames`), while
||| the definitions' keys are already full names -- `getFullName`
||| bridges the two so the `SortedMap Name NamedDef` lookup below
||| actually finds the def instead of silently missing it.
validateExport : {auto c : Ref Ctxt Defs} -> SortedMap Name NamedDef -> (Name, String) -> Core (Name, String, List CFType, CFType)
validateExport byName (n, exportedName) = do
    defs <- get Ctxt
    n' <- getFullName n
    Just ty <- lookupTyExact n (gamma defs)
        | Nothing => throw $ InternalError "[rc2] %export \{exportedName}: no type for \{show n'}"
    (argsRaw, retRaw) <- exportCFSignature !(nf defs [] ty)
    let badPositions = mapMaybe (\(i, mt) => if isNothing mt then Just i else Nothing) (zip [0 .. length argsRaw] argsRaw)
    when (not (isNil badPositions)) $
        throw $ GenericMsg EmptyFC
            "[rc2] %export declaration \{exportedName} (\{show n'})'s own argument(s) \{show badPositions} own type isn't a type %export supports -- %export supports \{exportSupportedTypesDesc} arguments"
    ret <- case retRaw of
        Just r => pure r
        Nothing => throw $ GenericMsg EmptyFC
            "[rc2] %export declaration \{exportedName} (\{show n'})'s own return type isn't a type %export supports -- %export supports \{exportSupportedTypesDesc} (or IO-wrapped, or IO ()) return types"
    let args = mapMaybe id argsRaw
    let realArgs = filter (not . isCFWorld) args
    let retPeeled = peelIORes ret
    case retPeeled of
         CFUnit => pure ()
         -- Unlike every other exportable type, a GCPtr can carry a
         -- finalizer (`Compiler.RC2.Emit.Util`'s own `packCFType
         -- CFGCPtr` note) -- `emitExportWrapper`'s own unconditional
         -- drop-after-return step (rc2/doc/export-support.md's
         -- "Memory" section) could invoke it before the C caller ever
         -- reads the returned pointer, a use-after-free the argument
         -- position never risks (its own GCPtr is never dropped by the
         -- wrapper at all). Same fail-fast-and-attributable philosophy
         -- as `Compiler.RC2.RC`'s own `checkForeignReturn`.
         CFGCPtr => throw $ GenericMsg EmptyFC
             "[rc2] %export declaration \{exportedName} (\{show n'})'s own return type is a GC-managed pointer (GCPtr/GCAnyPtr) -- returning one via %export isn't supported: the wrapper's own drop-after-return step could invoke the pointer's finalizer (if one is attached) before the C caller ever sees the value"
         _ => if isExportableCFType retPeeled
                 then pure ()
                 else throw $ GenericMsg EmptyFC "[rc2] %export declaration \{exportedName} (\{show n'})'s own return type \{show retPeeled} isn't a type %export supports -- %export supports \{exportSupportedTypesDesc} return types"
    for_ (zip [0 .. length realArgs] realArgs) $ \(i, a) =>
        if isExportableCFType a
           then pure ()
           else throw $ GenericMsg EmptyFC "[rc2] %export declaration \{exportedName} (\{show n'})'s own argument \{show i} (\{show a}) isn't a type %export supports -- %export supports \{exportSupportedTypesDesc} arguments"
    when (length realArgs > 20) $
        throw $ GenericMsg EmptyFC
            "[rc2] %export declaration \{exportedName} (\{show n'}) declares \{show (length realArgs)} argument(s) -- %export doesn't support more than 20"
    let Just ld = lookup n' byName
        | Nothing => throw $ InternalError "[rc2] %export \{exportedName}: \{show n'} has no definition"
    ldArgs <- the (Core (List Name)) $ case ld of
                   MkNmFun largs _ => pure largs
                   _ => throw $ GenericMsg EmptyFC "[rc2] %export declaration \{exportedName} (\{show n'}) isn't an ordinary function (foreign/constructor?)"
    -- An `IO`/`IORes`-returning declaration's own compiled arity is one
    -- more than its own source-level argument count: unlike `main`
    -- (whose `%MkWorld` token is already applied at the very top of the
    -- whole program, before lambda lifting, giving `__mainExpression`
    -- its own well-known arity-0 shape), an ordinary `%export`ed
    -- function still carries a real, un-erased trailing World
    -- parameter (quantity 1, not 0) all the way through Lifted -- see
    -- `rc2/doc/export-support.md`'s own "World argument" note, found by
    -- empirically probing this exact shape (a naive `length realArgs
    -- == length ldArgs` comparison throws a spurious arity-mismatch
    -- error on every IO-returning export otherwise). `emitExportWrapper`
    -- supplies this same slot as a boxed NULL constant when calling in,
    -- mirroring `packCFType`/`extractValue`'s own existing `CFWorld`
    -- convention.
    let retIsIO = case ret of CFIORes _ => True; _ => False
    let expectedArity = length realArgs + (if retIsIO then 1 else 0)
    when (expectedArity /= Prelude.List.length ldArgs) $
        throw $ GenericMsg EmptyFC
            "[rc2] %export declaration \{exportedName} (\{show n'}) declares \{show (length realArgs)} scalar argument(s) but its compiled definition has arity \{show (Prelude.List.length ldArgs)} -- likely an implicit/auto-implicit argument in its own type signature, which %export doesn't support"
    pure (n', exportedName, realArgs, ret)

||| A requested dump is a compiler output. Report its path on failure.
writeDump : String -> String -> Core ()
writeDump path contents = do
    Right () <- coreLift $ writeFile path contents
        | Left err => throw (FileErr path err)
    pure ()

||| Use the same evidence for native parameters in both pipelines.
||| Only the whole-program driver has an output path for `dumpstrict`.
nativeTable : {auto c : Ref Ctxt Defs} -> List String -> Maybe String -> List (Name, FC, NamedDef) ->
              Core (Maybe (Bool, Declarations))
nativeTable directives dumpPath defs = do
    let strictOn = optInOn StrictNative directives
    let loose = elem "loosenative" directives && not strictOn
    if loose && isNothing dumpPath then pure Nothing else do
        table <- logTime 2 "rc2: Declared types" (declarations defs)
        maybe (pure ()) (\path => writeDump path (dumpDeclared table defs)) dumpPath
        pure (if loose then Nothing else Just (strictOn, table))

||| Whole-program compilation -- generates C for every reachable
||| definition in the program (found from `tm`, the real `main`
||| `ClosedTerm`) and links it into a single executable in one shot.
||| `compileExpr` (below) dispatches here whenever incremental mode
||| isn't active, and also falls back here from `compileExprInc` when
||| some import lacks incremental compile data for `rc2` -- see
||| rc2/doc/incremental-compile.md.
compileExprWhole : Ref Ctxt Defs
           -> Ref Syn SyntaxInfo
           -> (tmpDir : String)
           -> (outputDir : String)
           -> ClosedTerm
           -> (outfile : String)
           -> Core (Maybe String)
compileExprWhole c s _ outputDir tm outfile =
  do let outn = outputDir </> outfile ++ ".c"
     let outobj = outputDir </> outfile ++ ".o"
     let outexec = outputDir </> outfile

     coreLift_ $ mkdirAll outputDir

     -- All directives share this one `directiveList` (CLI `--directive`
     -- union `%cg rc2 <directive>` source pragmas) -- see
     -- rc2/doc/directives.md for the mechanism and full directive list.
     -- Fetched once, up front, since `toRCDefs`'s own stage disabling
     -- needs it before `toRCDefs` runs.
     directiveList <- rc2Directives
     let disabledStages = filter (`elem` directiveList) stageDirectiveNames
     -- `nomain`: not a stage disable, only controls whether `Emit.idr`'s
     -- `footer` emits a C `main()` -- see rc2/doc/directives.md and
     -- rc2/doc/export-support.md's "Linking as a library" section.
     -- `staticlib`/`sharedlib`: a library of the `%export`ed functions, so no `main()` either.
     let staticLib = "staticlib" `elem` directiveList
     let sharedLib = "sharedlib" `elem` directiveList
     when (staticLib && sharedLib) $
         throw $ GenericMsg EmptyFC "[rc2] --directive staticlib and --directive sharedlib cannot be used together"
     let irOnly = "ironly" `elem` directiveList
     when (irOnly && (staticLib || sharedLib || ("writecc" `elem` directiveList))) $
         throw $ GenericMsg EmptyFC "[rc2] ironly cannot produce a library or writecc commands"
     let library = staticLib || sharedLib
     let noMain = ("nomain" `elem` directiveList) || library
     cdata <- getCompileDataWith ["RC2", "RefC", "C"] False Cases tm
     exportNames <- traverse (\(n, _) => getFullName n) (exported cdata)
     -- rc2/doc/directives.md, section 9: first, so every later pass sees the literals.
     let (mainT, namedT) = targetPrimsFolded directiveList (Just (forget (mainExpr cdata))) (namedDefs cdata)
     -- Top-level `Delay` definitions onto CAF memoization; whole program
     -- only, since another module's references are out of sight
     -- (doc/lazy-memoization.md).
     let (mainLz0, namedLz0) = applyLazyCaf mainT namedT
     -- rc2/doc/list-divert.md: upstream's tail-recursive list functions, replaced by naive ones
     -- that TRMC makes one loop. Opt-in (`listdivert`), whole program only.
     let (mainLz, namedLz) = if optInOn ListDivert directiveList || optInOn ListFuse directiveList then applyListDivert (optInOn ListFuse directiveList) mainLz0 namedLz0 else (mainLz0, namedLz0)
     -- rc2/doc/static-eval.md: CAFs and calls with constant arguments evaluated, before the
     -- inlining copies their values. Opt-in (`staticeval`), whole program only.
     (mainSe, namedSe) <- staticEvalStage "1" directiveList mainLz namedLz
     namedPw <- powersNamed disabledStages namedSe
     (mainInl00, namedInl00) <- inlineNamed disabledStages (Just (SortedSet.fromList exportNames)) mainSe namedPw
     -- Once more, for the calls the inlining gave constant arguments.
     (mainInl0, namedInl0) <- staticEvalStage "2" directiveList mainInl00 namedInl00
     -- Again after inlining, with `listfuse`: it passes a list to a loop through a `let`, which only
     -- inlining makes (`length (filter p xs)`).
     let (mainInl1, namedInl1) = if optInOn ListFuse directiveList then applyListDivert True mainInl0 namedInl0 else (mainInl0, namedInl0)
     -- rc2/doc/dead-fields.md: a result taken apart at once, some fields unread, from a copy that
     -- does not make them. Opt-in (`deadfields`); whole program only: the copies are of any module's functions.
     let (mainInl, namedInl) = if optInOn DeadFields directiveList then applyDeadFields mainInl1 namedInl1 else (mainInl1, namedInl1)
     (mainIn, namedIn) <- if stageOff NoDeadArgs disabledStages
                             then pure (mainInl, namedInl)
                             else logTime 2 "rc2: Dead arguments" $
                                    applyDeadArgs (MN "__mainExpression" 0 :: exportNames) mainInl namedInl
     (mainR, namedR) <- raiseNamed disabledStages mainIn namedIn
     -- `dumpnamed`: the named case trees lowerProgram is about to lift
     -- (after every pre-lifting stage) -- see rc2/doc/directives.md.
     when ("dumpnamed" `elem` directiveList) $
         writeDump (outputDir </> outfile ++ ".named")
             ("-- " ++ directiveText directiveList ++ "\n" ++
              concatMap (\(n, _, d) => show n ++ " = " ++ namedDef d ++ "\n") namedR ++
              maybe "" (\m => "__mainExpression = " ++ dumpNamedExp m ++ "\n") mainR)
     -- Build the index once for all exports. Inside the callback it is
     -- rebuilt for each exported function.
     exportedSigs <- case exported cdata of
          [] => pure (the (List (Name, String, List CFType, CFType)) [])
          entries => do
              let byName = SortedMap.fromList (map (\(n, _, d) => (n, d)) namedR)
              traverse (validateExport byName) entries
     -- `exported cdata`'s own Name is `Resolved` (Compiler.Common's
     -- `getExports` calls `resolved`, not `toFullNames`), but every
     -- entry in `defs`/`lifted` is keyed by full name --
     -- `Compiler.RC2.Opts.DeadCode.pruneDeadDefs`'s own reachability is a
     -- structural `Name` set-membership check, so a root given as a
     -- `Resolved` name would silently never match anything and get
     -- pruned as unreachable regardless of this list's own intent.
     -- `exportedSigs`'s own first component (`validateExport`'s
     -- `getFullName`-resolved `n'`) is reused here rather than
     -- re-deriving it a second time from `exported cdata` directly.
     let roots = MN "__mainExpression" 0 :: map (\(n, _, _, _) => n) exportedSigs
     let dumpPath = if "dumpstrict" `elem` directiveList then Just (outputDir </> outfile ++ ".strict") else Nothing
     table <- nativeTable directiveList dumpPath namedR
     (defs, liftInfos) <- lowerProgram disabledStages False roots (originalCafs namedInl) table mainR namedR

     -- `dumprcexpr`: dump the final RCExp to a `.rcexpr` file -- see
     -- rc2/doc/reading-the-ir.md for the format, rc2/doc/directives.md
     -- for the directive. `directiveText`, wrapped in a `-- ` line
     -- (`Language.RCExpr.Parser`'s own comment convention), records
     -- the exact directive set active for this compile, so a dump
     -- found later says which optimization stages ran without
     -- re-running the build to find out.
     let irFile = outputDir </> outfile ++ ".rcexpr"
     when (irOnly || ("dumprcexpr" `elem` directiveList)) $
         writeDump irFile
             ("-- " ++ directiveText directiveList ++ "\n" ++
              prettyProgram (collectLazyCAFs (namedDefs cdata)) defs)
     when ("dumppending" `elem` directiveList) $
         writeDump (outputDir </> outfile ++ ".pending") (pendingReport defs)

     -- `dumpdualabi`: dump Stage 2's own eligibility analysis -- see
     -- rc2/doc/dual-abi.md, rc2/doc/directives.md.
     when ("dumpdualabi" `elem` directiveList) $
         writeDump (outputDir </> outfile ++ ".dualabi") (dumpDualABI defs)

     -- `dumplifts`: where each lifted definition came from -- see
     -- rc2/doc/lambda-lifting.md.
     when ("dumplifts" `elem` directiveList) $
         writeDump (outputDir </> outfile ++ ".lifts") (dumpLifts liftInfos)

     -- The lint self-check needs the final IR, before any work for C.
     False <- pure irOnly
       | True => pure (Just irFile)

     -- `dumpcc`: print the C compile/link command(s) to stdout; `writecc`:
     -- write them to a `.cmd` file next to the `.c`; `nocc`: run neither
     -- (rc2/doc/directives.md).
     let dumpCC = "dumpcc" `elem` directiveList
     let writeCC = "writecc" `elem` directiveList
     let noCC = "nocc" `elem` directiveList

     (injectedRuntime, externStructs) <- runtimeInjection directiveList

     foreignLibs <- logTime 2 "rc2: C generation" $ generateCSourceFile defs exportedSigs noMain Nothing False injectedRuntime externStructs directiveList library outn
     let libFile = outputDir </> (if isPrefixOf "lib" outfile then outfile else "lib" ++ outfile) ++ (if sharedLib then ".so" else ".a")
     -- A shared library's code is position independent, and reads the runtime's thread-local
     -- heap through the initial-exec model (the runtime is loaded with the host,
     -- rc2/doc/library-output.md).
     compileCmd <- compileCommand outn outobj (if sharedLib then ["-fPIC", "-ftls-model=initial-exec"] else [])
     finalCmd <- if staticLib then archiveCommand [outobj] libFile
                 else if sharedLib then sharedLibraryCommand [outobj] libFile
                 else linkCommand [outobj] outexec foreignLibs ("sharedruntime" `elem` directiveList)
     when writeCC $ do
         Just cwd <- coreLift currentDir
           | Nothing => throw (InternalError "[rc2] writecc: cannot read the current directory")
         let cmdFile = outputDir </> outfile ++ ".cmd"
         Right () <- coreLift $ writeFile cmdFile
                       ("cwd " ++ cwd ++ "\nobject " ++ outobj ++ "\ncompile " ++ compileCmd ++ "\nfinal " ++ finalCmd ++ "\n")
           | Left err => throw (FileErr cmdFile err)
         pure ()
     -- A library's `.h` and `.link` follow a successful build, or the `.c` under `nocc`.
     let libraryFiles = do
           Right () <- coreLift $ writeFile (outputDir </> outfile ++ ".h") (libraryHeader outfile exportedSigs)
             | Left err => throw (FileErr (outputDir </> outfile ++ ".h") err)
           flags <- linkTail (("sharedruntime" `elem` directiveList) || sharedLib) foreignLibs
           Right () <- coreLift $ writeFile (outputDir </> outfile ++ ".link") (unwords flags ++ "\n")
             | Left err => throw (FileErr (outputDir </> outfile ++ ".link") err)
           pure ()
     if noCC then do when library libraryFiles; pure (Just outn) else do
       True <- logTime 2 "rc2: C compile" $ runCommand dumpCC compileCmd
         | False => pure Nothing
       True <- logTime 2 (if library then "rc2: library" else "rc2: C link") $ runCommand dumpCC finalCmd
         | False => pure Nothing
       when library libraryFiles
       pure (Just (if library then libFile else outexec))

||| Resolves a per-module incremental object filename -- as returned by
||| `incCompile` below and accumulated into `allIncData` (always a
||| relative name, since it may belong to a different, already-
||| installed package rather than this project's own build directory)
||| -- to a real path: try this project's own ttc build directory
||| first, then every dependency package's own installed directory.
||| Mirrors `Compiler.Scheme.Chez.loadSO`'s identical search order for
||| the exact same purpose (there, a per-module `.so`; here, `.o`).
||| The `""` case mirrors `loadSO appdir ""`'s own short-circuit --
||| `incCompile`'s own "this module compiled to no code at all" result
||| (`rc2/doc/incremental-compile.md`).
resolveIncObj : {auto c : Ref Ctxt Defs} -> String -> Core String
resolveIncObj "" = pure ""
resolveIncObj mod = do
    bdir <- ttcBuildDirectory
    extraDirs <- extraSearchDirectories
    let candidates = map (</> mod) (bdir :: extraDirs)
    Just fname <- firstAvailable candidates
        | Nothing => throw (InternalError "[rc2] incremental compile: missing object file \{mod}")
    pure fname

||| The `main` function a package build hands over: `compileMain` wraps it as
||| `unsafePerformIO _ main`. Any other term has no entry function, and the
||| link takes the whole-program path.
entryOf : {auto c : Ref Ctxt Defs} -> ClosedTerm -> Core (Maybe Name)
entryOf (App _ (App _ (Ref _ _ run) _) (Ref _ _ entry)) = do
    run' <- getFullName run
    entry' <- getFullName entry
    pure $ case (run', entry') of
                (NS _ (UN (Basic "unsafePerformIO")), NS _ (UN (Basic "main"))) => Just entry'
                _ => Nothing
entryOf _ = pure Nothing

||| The C file of an incremental link: the `main()` that runs the entry
||| function of the module defining `main`.
entrySource : (multithreaded : Bool) -> (helper : String) -> String
entrySource multithreaded helper = """
    #include <idris2rc2_runtime.h>
    #include <idris_support.h>

    IDRIS2RC2_Value *\{helper}(void);

    int main(int argc, char *argv[])
    {
        idris2rc2_rtInit();
        \{ifThenElse multithreaded "idris2rc2_enableMultiThreading();" ""}
        idris2_setArgs(argc, argv);
        IDRIS2RC2_Value *mainExprVal = \{helper}();
        idris2rc2_trampoline(mainExprVal);
        idris2rc2_rtFinish();
        return 0;
    }
    """

||| Final incremental-mode link (`rc2/doc/incremental-compile.md`): no
||| C codegen for the modules here -- every module's own `incCompile` call
||| already produced its own `.o`, and a module defining `main` has the
||| function that runs it -- so this writes the small `main()` that calls
||| the one the root term names, then resolves and links it with every
||| accumulated per-module object plus their combined `%foreign` library
||| list.
||| Falls back to `compileExprWhole` (same as Chez's own
||| `compileExprInc`) if the root term is not a package's `main` (`entryOf`),
||| or if `allIncData` has no entry for `rc2` -- some
||| import lacks incremental compile data for this codegen, most likely
||| because `prelude`/`base`/`contrib`/`network` haven't themselves
||| been rebuilt with `--inc rc2` yet (see the doc's own "practical
||| prerequisite" section).
compileExprInc : Ref Ctxt Defs
              -> Ref Syn SyntaxInfo
              -> (tmpDir : String)
              -> (outputDir : String)
              -> ClosedTerm
              -> (outfile : String)
              -> Core (Maybe String)
compileExprInc c s tmpDir outputDir tm outfile = do
    defs <- get Ctxt
    let Just (mods, libs) = lookup (Other "rc2") (allIncData defs)
        | Nothing => do
            coreLift $ putStrLn "Missing incremental compile data, reverting to whole program compilation"
            compileExprWhole c s tmpDir outputDir tm outfile
    Just entry <- entryOf tm
      | Nothing => compileExprWhole c s tmpDir outputDir tm outfile
    directiveList <- getDirectives (Other "rc2")
    let dumpCC = "dumpcc" `elem` directiveList
    objs <- traverse resolveIncObj (nub mods)
    let outexec = outputDir </> outfile
    coreLift_ $ mkdirAll outputDir
    -- Archived, not linked directly (`archiveObjectFiles`'s own doc
    -- comment, `CC.idr`) -- a module whose own code is never reached
    -- from `main` (including one that only exists to dangle a
    -- reference to something incremental mode deliberately dropped,
    -- e.g. `Prelude.IO`'s own `threadWait`) must not be linked in at
    -- all, which a bare `.o` on the command line can't express but an
    -- unreferenced archive member naturally is.
    let outar = outputDir </> outfile ++ ".a"
    Just _ <- logTime 2 "rc2: incremental archive" $
        archiveObjectFiles (filter (/= "") objs) outar dumpCC
      | Nothing => pure Nothing
    let mainC = outputDir </> outfile ++ "_main.c"
    let mainO = outputDir </> outfile ++ "_main.o"
    mainObjs <- if "nomain" `elem` directiveList
                   then pure (Just (the (List String) []))
                   else do
                     Right () <- coreLift $ writeFile mainC (entrySource ("multithreaded" `elem` directiveList) (entryHelperName entry))
                       | Left err => throw (FileErr mainC err)
                     map (\_ => [mainO]) <$> logTime 2 "rc2: incremental main" (compileCObjectFile mainC mainO [] dumpCC)
    let Just mainObjs' = mainObjs
        | Nothing => pure Nothing
    logTime 2 "rc2: incremental link" $
        compileCFile (mainObjs' ++ [outar]) outexec (nub libs) ("sharedruntime" `elem` directiveList) dumpCC

||| Set on a code generation failure. The driver drops `compileExp`'s result
||| (upstream's `Idris.SetOptions.postOptions`), and an error it throws ends
||| in exit status 0 too, so each `main` turns this flag into the status.
export
%noinline
compileFailed : IORef Bool
compileFailed = unsafePerformIO (newIORef False)

-- A module compiled with --check never reaches compileExpr.
recordFailure : Core a -> Core a
recordFailure action = catch action (\err => do
    coreLift (writeIORef compileFailed True)
    throw err)

export
compileExpr : Ref Ctxt Defs
           -> Ref Syn SyntaxInfo
           -> (tmpDir : String)
           -> (outputDir : String)
           -> ClosedTerm
           -> (outfile : String)
           -> Core (Maybe String)
compileExpr c s tmpDir outputDir tm outfile = do
    res <- recordFailure compile
    when (isNothing res) $ coreLift (writeIORef compileFailed True)
    pure res
  where
    compile : Core (Maybe String)
    compile = do
        sesh <- getSession
        -- A library is built from the whole program: its symbols are made `static` in one file.
        directiveList <- rc2Directives
        let library = ("staticlib" `elem` directiveList) || ("sharedlib" `elem` directiveList)
        if not library && not (wholeProgram sesh) && ((Other "rc2") `elem` incrementalCGs sesh)
           then if "ironly" `elem` directiveList
                   then throw $ GenericMsg EmptyFC "[rc2] ironly requires a whole-program build"
                   else compileExprInc c s tmpDir outputDir tm outfile
           else compileExprWhole c s tmpDir outputDir tm outfile

||| `Compiler.Common.Codegen`'s own `incCompileFile` hook -- called
||| once per module by `Idris.ProcessIdr.process`, right after that
||| module finishes elaborating, with exactly the definitions that
||| module itself introduced (`getIncCompileData`'s own `toIR` scope).
||| See rc2/doc/incremental-compile.md for the full design: why
||| ConstFold/MutualLoop/Loop/DualABI need no change to run correctly
||| against this narrower def list, how `moduleRoots` protects
||| names needed by importers when a pass prunes definitions, and
||| how a module defining `main` gets the
||| function that runs it instead of a C `main()`.
incCompile : Ref Ctxt Defs -> Ref Syn SyntaxInfo ->
             (sourceFile : String) -> Core (Maybe (String, List String))
incCompile c s sourceFile = recordFailure $ do
    cdata <- getIncCompileData False Cases
    ds <- rc2Directives
    when ("ironly" `elem` ds) $
        throw $ GenericMsg EmptyFC "[rc2] ironly requires a whole-program build"
    -- CSE reads the bodies from the context. Fold its returned trees, including new helpers.
    shared <- incrementalCse !(currentNS <$> get Ctxt) (map (\(n, _, _) => n) (namedDefs cdata))
    let ndefs = snd (targetPrimsFolded ds Nothing shared)
    if isNil ndefs
       then pure (Just ("", []))
            -- No code to generate, but still record that the module
            -- was incrementally compiled (mirrors Chez's own
            -- `incCompile` -- `missingIncremental`'s later check needs
            -- *some* entry to exist, not necessarily a nonempty one).
       else do
         coreDefs <- get Ctxt
         directiveList <- rc2Directives
         let disabledStages = nub (stageDirective NoDeadCode :: filter (`elem` directiveList) stageDirectiveNames)
         namedPw <- powersNamed disabledStages ndefs
         (_, namedInl) <- inlineNamed disabledStages Nothing Nothing namedPw
         exportNames <- traverse (\(n, _) => getFullName n) (exported cdata)
         roots <- moduleRoots exportNames (namedDefs cdata)
         (_, namedDead) <- if stageOff NoDeadArgs disabledStages
                              then pure (Nothing, namedInl)
                              else logTime 2 "rc2: Dead arguments" $ applyDeadArgs roots Nothing namedInl
         (_, namedIn) <- raiseNamed disabledStages Nothing namedDead
         table <- nativeTable directiveList Nothing namedIn
         (defs, _) <- lowerProgram disabledStages True roots (originalCafs namedInl) table Nothing namedIn
         let ownMain = NS (currentNS coreDefs) (UN (Basic "main"))
         let entryCall : RCDef -> Maybe String
             entryCall (MkRCFun [] _ _ _) = Just "idris2rc2_applyClosure(\{cName ownMain}(), NULL)"
             entryCall (MkRCFun _ _ _ _) = Just "\{cName ownMain}(NULL)"
             entryCall _ = Nothing
         let entryHelper : Maybe (String, String)
             entryHelper = (\call => (entryHelperName ownMain, call)) <$> (lookup ownMain defs >>= entryCall)
         when ("dumprcexpr" `elem` directiveList) $ do
             rcexprFile <- getTTCFileName sourceFile "rcexpr"
             writeDump rcexprFile
                 ("-- " ++ directiveText directiveList ++ "\n" ++
                  prettyProgram (collectLazyCAFs ndefs) defs)
         (injectedRuntime, externStructs) <- runtimeInjection directiveList
         outC <- getTTCFileName sourceFile "c"
         outO <- getTTCFileName sourceFile "o"
         objRel <- getObjFileName sourceFile "o"
         foreignLibs <- logTime 2 "rc2: incremental C generation" $
             generateCSourceFile defs [] True entryHelper True injectedRuntime externStructs directiveList False outC
         Just _ <- logTime 2 "rc2: incremental C compile" $
             compileCObjectFile outC outO [] ("dumpcc" `elem` directiveList)
           | Nothing => pure Nothing
         pure (Just (objRel, foreignLibs))

export
executeExpr : Ref Ctxt Defs -> Ref Syn SyntaxInfo ->
              (execDir : String) -> ClosedTerm -> Core ()
executeExpr c s tmpDir tm = recordFailure $ do
  do let outfile = "_tmp_rc2"
     ds <- rc2Directives
     when ("ironly" `elem` ds) $
         throw $ GenericMsg EmptyFC "[rc2] ironly cannot execute a program"
     Just _ <- compileExpr c s tmpDir tmpDir tm outfile
       | Nothing => do coreLift_ $ putStrLn "Error: failed to compile"
     coreLift_ $ system (tmpDir </> outfile)

export
codegenRC2 : Codegen
codegenRC2 = MkCG compileExpr executeExpr (Just incCompile) (Just "o")
