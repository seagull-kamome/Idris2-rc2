||| Folding the target's primitives to constants: `prim__codegen` to `"rc2"`,
||| and `prim__os` (`--directive target-os=<name>`). The compiler decides once
||| which OS the generated C is built for, folds the `System.Info.os` primitive
||| to that name, and makes the C compiler check the claim. See
||| rc2/doc/directives.md.
|||
||| Copyright 2026, Hattori,Hiroki. All rights reserved.
||| This module was licensed by BSD3. see LICENSE file for detail.
module Compiler.RC2.TargetOs

import Core.CompileExpr
import Core.TT

import Data.List
import Data.String
import Data.Vect

import System
import System.File
import System.Info

%default total

-------------------------------------------------------------------------------
-- The OS names
-- `runtimeName` and `cMacro` mirror the chain in rc2/support/rc2/idris2rc2_ioprims.h.

public export
data TargetOs = Windows | MacOS | Linux | FreeBSD | OpenBSD | NetBSD | OtherUnix | Other

||| The string the runtime's `idris2rc2_osString` holds on that OS.
export
runtimeName : TargetOs -> String
runtimeName Windows = "windows"
runtimeName MacOS = "macOS"
runtimeName Linux = "Linux"
runtimeName FreeBSD = "FreeBSD"
runtimeName OpenBSD = "OpenBSD"
runtimeName NetBSD = "NetBSD"
runtimeName OtherUnix = "Unix"
runtimeName Other = "Other"

cMacro : TargetOs -> String
cMacro Windows = "IDRIS2RC2_OS_IS_WINDOWS"
cMacro MacOS = "IDRIS2RC2_OS_IS_MACOS"
cMacro Linux = "IDRIS2RC2_OS_IS_LINUX"
cMacro FreeBSD = "IDRIS2RC2_OS_IS_FREEBSD"
cMacro OpenBSD = "IDRIS2RC2_OS_IS_OPENBSD"
cMacro NetBSD = "IDRIS2RC2_OS_IS_NETBSD"
cMacro OtherUnix = "IDRIS2RC2_OS_IS_UNIX"
cMacro Other = "IDRIS2RC2_OS_IS_OTHER"

||| Spellings of an OS name, case-insensitive: the runtime's own names, the
||| ones `System.Info.os` returns elsewhere (`darwin`, `mingw32`...), and
||| the lower-case `unix` the Chez backend returns for every Unix but macOS.
export
parseTargetOs : String -> Maybe TargetOs
parseTargetOs s = case toLower (trim s) of
  "windows" => Just Windows
  "mingw32" => Just Windows
  "cygwin32" => Just Windows
  "macos" => Just MacOS
  "darwin" => Just MacOS
  "linux" => Just Linux
  "freebsd" => Just FreeBSD
  "openbsd" => Just OpenBSD
  "netbsd" => Just NetBSD
  "unix" => Just OtherUnix
  "other" => Just Other
  _ => Nothing

-------------------------------------------------------------------------------
-- The directive

key : String
key = "target-os"

||| The values of every `target-os=` among the directives, in order.
values : List String -> List String
values = mapMaybe value
  where
    value : String -> Maybe String
    value d = case break (== '=') d of
      (k, v) => if trim k == key && not (null v) then Just (trim (assert_total (strTail v))) else Nothing

||| What `withTargetOs` left in the list: `Nothing` when `prim__os` is read at run time.
export
targetOsOf : List String -> Maybe TargetOs
targetOsOf ds = case reverse (values ds) of
  v :: _ => parseTargetOs v
  [] => Nothing

||| The OS the compiler itself runs on. The Chez backend only tells
||| `unix` for everything but macOS and Windows, so that one is refined with
||| `uname -s`. `Nothing` when it can't be told.
hostOs : IO (Maybe TargetOs)
hostOs = if os == "unix" then uname else pure (parseTargetOs os)
  where
    uname : IO (Maybe TargetOs)
    uname = do
      Right f <- popen "uname -s 2>/dev/null" Read
        | Left _ => pure Nothing
      line <- fGetLine f
      _ <- pclose f
      pure $ case line of
        Right l => case parseTargetOs l of
          Just OtherUnix => Nothing
          r => r
        Left _ => Nothing

||| Settles `target-os` for the whole compilation: an absent value is `host`,
||| and the result is the one canonical `target-os=<runtime name>` (or
||| `target-os=dynamic`) in place of what the user gave, so that
||| `targetOsOf` is all the later stages need. Conflicting values are an error.
export
withTargetOs : List String -> IO (Either String (List String))
withTargetOs ds = case nub (map toLower (values ds)) of
    [] => settle "host"
    [v] => settle v
    vs => pure (Left "conflicting target-os directives: \{joinBy ", " vs}")
  where
    rest : List String
    rest = filter (\d => null (values [d])) ds

    set : String -> Either String (List String)
    set v = Right (rest ++ ["\{key}=\{v}"])

    settle : String -> IO (Either String (List String))
    settle "dynamic" = pure (set "dynamic")
    settle "host" = pure (set (maybe "dynamic" runtimeName !hostOs))
    settle v = pure $ case parseTargetOs v of
      Just t => set (runtimeName t)
      Nothing => Left "unknown target-os '\{v}' (windows, macOS, Linux, FreeBSD, OpenBSD, NetBSD, Unix, Other, host or dynamic)"

-------------------------------------------------------------------------------
-- Using it

||| Replaces each read of `prim__codegen` with `"rc2"` and, with a target `t`,
||| each read of `prim__os` with the name of `t`. On the named case trees,
||| ahead of the passes that work on them (rc2/doc/directives.md, "target-os").
export covering
foldTargetPrims : Maybe TargetOs -> NamedCExp -> NamedCExp
foldTargetPrims t = go
  where
    go : NamedCExp -> NamedCExp
    go e@(NmExtPrim fc (NS _ (UN (Basic p))) []) = case (p, t) of
        ("prim__codegen", _) => NmPrimVal fc (Str "rc2")
        ("prim__os", Just os) => NmPrimVal fc (Str (runtimeName os))
        _ => e
    go (NmExtPrim fc p args) = NmExtPrim fc p (map go args)
    go (NmLam fc x b) = NmLam fc x (go b)
    go (NmLet fc x v b) = NmLet fc x (go v) (go b)
    go (NmApp fc f args) = NmApp fc (go f) (map go args)
    go (NmCon fc n ci tag args) = NmCon fc n ci tag (map go args)
    go (NmOp fc op args) = NmOp fc op (map go args)
    go (NmForce fc lr b) = NmForce fc lr (go b)
    go (NmDelay fc lr b) = NmDelay fc lr (go b)
    go (NmConCase fc sc alts def) =
        NmConCase fc (go sc) (map (\(MkNConAlt n ci tag args b) => MkNConAlt n ci tag args (go b)) alts) (map go def)
    go (NmConstCase fc sc alts def) =
        NmConstCase fc (go sc) (map (\(MkNConstAlt c b) => MkNConstAlt c (go b)) alts) (map go def)
    go e = e

||| `foldTargetPrims` over `main` and every definition.
export covering
foldTargetPrimsProgram : Maybe TargetOs -> Maybe NamedCExp -> List (Name, FC, NamedDef) -> (Maybe NamedCExp, List (Name, FC, NamedDef))
foldTargetPrimsProgram t main defs = (map (foldTargetPrims t) main, map def defs)
  where
    def : (Name, FC, NamedDef) -> (Name, FC, NamedDef)
    def (n, fc, MkNmFun args b) = (n, fc, MkNmFun args (foldTargetPrims t b))
    def (n, fc, MkNmError b) = (n, fc, MkNmError (foldTargetPrims t b))
    def d = d

||| The check the generated C starts with when it relies on `t`: a C compiler for
||| another OS (a cross compiler) stops the build instead of running with a
||| wrong name.
export
guardLines : TargetOs -> List String
guardLines t =
  [ "#ifndef \{cMacro t}"
  , "#error \"rc2: prim__os was folded to \\\"\{runtimeName t}\\\" (target-os), but this C compiler targets another OS; pass --directive target-os=<name> or target-os=dynamic\""
  , "#endif"
  ]
