module RcexprLint

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- CLI over `Language.RCExpr.Parser` (rc2base) and this tool's own
-- `Lint`/`Leak`: reads a `--directive dumprcexpr`-produced `.rcexpr` file,
-- parses it, runs the ownership-anomaly and leak checks over every `def`,
-- and prints one line per anomaly found; with `--borrow-stats`, prints
-- `Borrow`'s statistics instead. See the README for what they do and
-- don't catch.

import Language.RCExpr.AST
import Language.RCExpr.Parser
import Borrow
import Leak
import Lint
import Metrics
import Pushdown
import Flow

import Data.List
import Data.SortedMap
import Data.String
import System
import System.File

usage : String
usage = "usage: rcexpr-lint [--borrow-stats | --borrow-stats-direct | --borrow-tail-stats | --pushdown-stats | --flow | --flow-stats | --flow-params | --flow-debug] <file.rcexpr>"

runOn : Maybe (RCProgram -> List String) -> String -> IO ()
runOn stats path = do
    result <- readFile path
    case result of
         Left err => do
             putStrLn ("rcexpr-lint: could not read " ++ path ++ ": " ++ show err)
             exitFailure
         Right content => case parseProgram content of
             Left err => do
                 putStrLn ("rcexpr-lint: " ++ path ++ ": " ++ show err)
                 exitFailure
             Right prog => case stats of
                 Just f => traverse_ putStrLn (f prog)
                 Nothing => reportAnomalies path prog
  where
    isUnknown : Anomaly -> Bool
    isUnknown a = case a.kind of
                       Unknown _ => True
                       _ => False

    -- Cases the leak check could not decide are counted, never failed on.
    unknownSummary : List Anomaly -> String
    unknownSummary us =
        let counts = foldl (\m, a => insertWith (+) (show a.kind) (the Nat 1) m) (the (SortedMap String Nat) empty) us
        in joinBy ", " (map (\(k, n) => k ++ " x" ++ show n) (SortedMap.toList counts))

    reportAnomalies : String -> RCProgram -> IO ()
    reportAnomalies path prog = do
        let (unknowns, anomalies) = partition isUnknown (lintProgram prog ++ leakProgram prog)
        case anomalies of
             [] => putStrLn ("rcexpr-lint: " ++ path ++ ": " ++ show (length prog) ++ " defs, no anomalies found")
             _ => do
                 traverse_ (\a => putStrLn (path ++ ": " ++ show a)) anomalies
                 putStrLn ("rcexpr-lint: " ++ show (length anomalies) ++ " anomalies found")
        unless (null unknowns) $
            putStrLn ("leak check: " ++ show (length unknowns) ++ " cases not decided (" ++ unknownSummary unknowns ++ ")")
        reportMetrics
        unless (null anomalies) exitFailure
      where
        reportMetrics : IO ()
        reportMetrics = do
            putStrLn "metrics (places in the IR, not executions):"
            traverse_ putStrLn (renderMetrics (metricsOf prog))

||| `--flow`: the producer-flow check (`Flow`), alone.
runFlow : String -> IO ()
runFlow path = do
    Right content <- readFile path
      | Left err => do putStrLn ("rcexpr-lint: could not read " ++ path ++ ": " ++ show err); exitFailure
    case parseProgram content of
         Left err => do putStrLn ("rcexpr-lint: " ++ path ++ ": " ++ show err); exitFailure
         Right prog => do
             let (rounds, reports) = flowProgram prog
             traverse_ (\r => putStrLn (path ++ ": " ++ r)) reports
             if rounds >= flowRoundLimit
                then do putStrLn ("flow: " ++ show (length prog) ++ " defs, no fixpoint in " ++ show rounds ++ " rounds (conflicts may be missed), " ++ show (length reports) ++ " conflicts")
                        exitFailure
                else putStrLn ("flow: " ++ show (length prog) ++ " defs, fixpoint in " ++ show rounds ++ " rounds, " ++ show (length reports) ++ " conflicts")
             unless (null reports) exitFailure

main : IO ()
main = do
    args <- getArgs
    case args of
         [_, path] => runOn Nothing path
         [_, "--borrow-stats", path] => runOn (Just (borrowStats False)) path
         [_, "--borrow-stats-direct", path] => runOn (Just (borrowStats True)) path
         [_, "--borrow-tail-stats", path] => runOn (Just borrowTailStats) path
         [_, "--pushdown-stats", path] => runOn (Just pushdownStats) path
         [_, "--flow", path] => runFlow path
         [_, "--flow-debug", path] => runOn (Just flowDebug) path
         [_, "--flow-stats", path] => runOn (Just flowStats) path
         [_, "--flow-params", path] => runOn (Just flowParams) path
         _ => do
             putStrLn usage
             exitFailure
