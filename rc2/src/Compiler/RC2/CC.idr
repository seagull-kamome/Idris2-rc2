||| Invokes the system C compiler to build an executable from generated C code,
||| linking against the `rc2` runtime and upstream Idris2 support library.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Compiler.RC2.CC

import Core.Context.Log
import Core.Options
import Core.Directory

import System
import Idris.Env

import Data.Maybe
import Data.String
import Libraries.Utils.Path

%default total

||| The first of `lookups` that finds its variable set, else `dflt`.
firstEnv : List (IO (Maybe String)) -> (dflt : String) -> IO String
firstEnv [] dflt = pure dflt
firstEnv (look :: rest) dflt
    = do Nothing <- look
           | Just v => pure v
         firstEnv rest dflt

findCC : IO String
findCC = firstEnv [idrisGetEnv "IDRIS2_CC", idrisGetEnv "CC"] "cc"

findCFlags : IO String
findCFlags = firstEnv [idrisGetEnv "IDRIS2_CFLAGS", idrisGetEnv "CFLAGS"] ""

findCPPFlags : IO String
findCPPFlags = firstEnv [idrisGetEnv "IDRIS2_CPPFLAGS", idrisGetEnv "CPPFLAGS"] ""

-- Not `idrisGetEnv` -- that's restricted to `Idris.Env.envNames`'s own
-- fixed, documented whitelist (for accurate `--help` env var listings),
-- and `IDRIS2_AR`/`AR` aren't in it (out of scope to add to idris2-src
-- itself for this). Plain `getEnv` has no such restriction.
findAR : IO String
findAR = firstEnv [getEnv "IDRIS2_AR", getEnv "AR"] "ar"

findLDFlags : IO String
findLDFlags = firstEnv [idrisGetEnv "IDRIS2_LDFLAGS", idrisGetEnv "LDFLAGS"] ""

findLDLibs : IO String
findLDLibs = firstEnv [idrisGetEnv "IDRIS2_LDLIBS", idrisGetEnv "LDLIBS"] ""

clibdirs : List String -> List String
clibdirs ds = map (\d => "-L" ++ d) ds

||| Every currently depended-upon package's own `lib` subdirectory
||| (Idris2's own packaging convention for shipping a compiled native
||| library alongside a package -- see `libs/rc2base/support/c/
||| Makefile`'s `install` target for a concrete producer).
||| `package_dirs`/`extra_dirs` are already resolved to this build's
||| transitive dependency install roots by upstream's own
||| Idris.Package.addDeps (mirrors the same fields
||| Core.Directory.findLibraryFile searches for exact-filename
||| lookups) -- no new dependency-resolution logic needed here, just
||| search each one's own lib/ for both headers (-I) and compiled
||| libraries (-L), since that's where this repo's own packages (e.g.
||| rc2base) put both. Lets a dependency's native library link
||| without the caller having to set IDRIS2_CFLAGS/IDRIS2_LDFLAGS by
||| hand.
depPkgLibDirs : {auto c : Ref Ctxt Defs} -> Core (List String)
depPkgLibDirs
    = do dirs <- getDirs
         pure (map (</> "lib") (package_dirs dirs ++ extra_dirs dirs))

||| Runs one command line through the shell; `verbose` (`--directive dumpcc`)
||| prints it first, unconditionally rather than behind a log level, and
||| before running so that it is still seen when the command fails.
export
runCommand : {auto c : Ref Ctxt Defs} -> (verbose : Bool) -> String -> Core Bool
runCommand verbose cmd
    = do log "compiler.refc.cc" 10 cmd
         when verbose $ coreLift_ $ putStrLn cmd
         pure (!(coreLift $ system cmd) == 0)

||| The command line that compiles `sourceFile` to `objectFile`.
export
compileCommand : {auto c : Ref Ctxt Defs}
              -> (sourceFile : String)
              -> (objectFile : String)
              -> (extraFlags : List String)
              -> Core String
compileCommand sourceFile objectFile extraFlags
    = do cc <- coreLift findCC
         cFlags <- coreLift findCFlags
         cppFlags <- coreLift findCPPFlags

         rc2Dir <- findDataFile "rc2"
         cDir <- findDataFile "c"
         depLibDirs <- depPkgLibDirs

         -- `-Wno-error=deprecated-declarations`: fastPack/fastConcat are deprecated
         -- as a safety net (`rc2/doc/fastpack-fix.md`); a regression in the redirect
         -- should warn, not fail every build.
         -- `-ffunction-sections -fdata-sections`: pairs with `--gc-sections` to strip
         -- unused functions per function; load-bearing for incremental mode
         -- (`rc2/doc/incremental-compile.md` "Bugs found while implementing").
         -- `-O2` goes before `cFlags` on purpose: the last `-O` wins, so
         -- `CFLAGS=-O0` still overrides.
         pure $ (escapeCmd $
             [cc, "-O2", "-Werror", "-Wno-error=deprecated-declarations",
                  "-ffunction-sections", "-fdata-sections", "-c", sourceFile,
                  "-o", objectFile,
                  "-I" ++ rc2Dir,
                  "-I" ++ cDir] ++ map ("-I" ++) depLibDirs ++ extraFlags)
                  ++ " " ++ cppFlags ++ " " ++ cFlags

export
compileCObjectFile : {auto c : Ref Ctxt Defs}
                  -> (sourceFile : String)
                  -> (objectFile : String)
                  -> (extraFlags : List String)
                  -> (verbose : Bool)
                  -> Core (Maybe String)
compileCObjectFile sourceFile objectFile extraFlags verbose
    = do True <- runCommand verbose !(compileCommand sourceFile objectFile extraFlags)
           | False => pure Nothing
         pure (Just objectFile)

||| Bundles `objectFiles` into a single `ar`-format static archive at
||| `archivePath` (`rcs`: replace/create, add an index). Used by
||| incremental mode's own final link step (`Compiler.RC2.RC2`'s
||| `compileExprInc`) instead of listing every accumulated per-module
||| `.o` directly on `compileCFile`'s own command line below -- a plain
||| `.o` a linker command line names is *always* linked in whole,
||| unlike an archive member, which is only pulled in if something
||| still-unresolved at that point in the link actually needs a symbol
||| it provides. That distinction is exactly what lets incremental
||| mode's own "drop an unimplementable definition, fail at link time
||| instead" mechanism (`Emit/Foreign.idr`'s `hasUsableForeignImpl`/
||| `generateCSourceFile`'s `dropUnimplementableForeign`,
||| rc2/doc/incremental-compile.md's "Bugs found while implementing")
||| degrade gracefully rather than universally: a module that
||| references a dropped definition (e.g. `Prelude.IO`'s own
||| `threadWait`, calling the dropped `prim__threadWait`) would
||| otherwise always be linked in whole regardless of whether the
||| program being built ever calls it, turning one always-present-but-
||| never-called reference into a link failure for every single
||| incrementally-compiled program, not just the ones that actually
||| call it.
export
archiveCommand : (objectFiles : List String) -> (archivePath : String) -> Core String
archiveCommand objectFiles archivePath
    = do ar <- coreLift findAR
         pure (escapeCmd ([ar, "rcs", archivePath] ++ objectFiles))

export
archiveObjectFiles : {auto c : Ref Ctxt Defs}
                  -> (objectFiles : List String)
                  -> (archivePath : String)
                  -> (verbose : Bool)
                  -> Core (Maybe String)
archiveObjectFiles objectFiles archivePath verbose
    = do True <- runCommand verbose !(archiveCommand objectFiles archivePath)
           | False => pure Nothing
         pure (Just archivePath)

||| What follows the object files on a link line: the `-l` flags of the
||| program's own `%foreign` libraries, the rc2 runtime, the upstream support
||| library, the search paths and the system libraries. `sharedRuntime` links
||| the runtime as `shared/libidris2rc2.so` (one copy for the host and every
||| library it loads, rc2/doc/library-output.md) instead of the archive.
|||
||| `-lidris2rc2` must resolve before `supportFile` (the shared
||| `libidris2_support.a`): C static linking resolves an unresolved symbol from
||| the first library on the command line that provides it, and rc2's own
||| runtime provides native implementations (e.g. `idrnet_*`) for symbols the
||| shared library also happens to define -- rc2's own must shadow the shared
||| one, not the other way around. Anything rc2 doesn't provide natively still
||| resolves from `supportFile` afterwards, unaffected by this reordering.
export
linkTail : {auto c : Ref Ctxt Defs}
        -> (sharedRuntime : Bool)
        -> (foreignLibs : List String)
        -> Core (List String)
linkTail sharedRuntime foreignLibs
    = do dirs <- getDirs
         rc2Dir <- findDataFile "rc2"
         supportFile <- findLibraryFile "libidris2_support.a"
         depLibDirs <- depPkgLibDirs
         let runtime = if sharedRuntime
                          then ["-L" ++ rc2Dir </> "shared", "-Wl,-rpath," ++ rc2Dir </> "shared", "-lidris2rc2"]
                          else ["-L" ++ rc2Dir, "-lidris2rc2"]
         pure (map ("-l" ++) (filter (/= "idris2_support") foreignLibs)
               ++ runtime ++ [supportFile]
               ++ clibdirs (lib_dirs dirs) ++ clibdirs depLibDirs
               ++ ["-lgmp", "-lm", "-lpthread"])

||| (`linkTail`'s) `foreignLibs` -- distinct link-library names collected from every
||| program-level `%foreign` declaration's own lib field (see
||| `Compiler.RC2.Emit`'s `generateCSourceFile`/`linkLibName`) --
||| become `-l<name>` flags placed right after `objectFiles`, ahead of
||| the rc2 runtime and its own dependencies: the symbols they provide
||| are the ones a program's own FFI call sites reference directly, so
||| they need to resolve before anything downstream does. Lets a
||| binding to a genuinely external library (e.g. libcurl) link without
||| the caller having to set `IDRIS2_LDLIBS`/`LDLIBS` by hand. The `-L`
||| search path for those names includes every depended-upon package's
||| own `lib/` (see `depPkgLibDirs`), so a package shipping its own
||| native library (e.g. rc2base) also links without the caller
||| having to set `IDRIS2_LDFLAGS`/`IDRIS2_LIBS` by hand.
|||
||| `objectFiles` -- a list, not a single file: whole-program
||| compilation just passes a one-element list (its own single `.o`);
||| incremental mode's own final link step (`Compiler.RC2.RC2`'s
||| `compileExprInc`) passes a one-element list too, but of the single
||| archive `archiveObjectFiles` just bundled every accumulated
||| per-module `.o` into (see that function's own doc comment for why
||| an archive, not the raw list, matters there).
export
linkCommand : {auto c : Ref Ctxt Defs}
           -> (objectFiles : List String)
           -> (outFile : String)
           -> (foreignLibs : List String)
           -> (sharedRuntime : Bool)
           -> Core String
linkCommand objectFiles outFile foreignLibs sharedRuntime
    = do cc <- coreLift findCC
         cFlags <- coreLift findCFlags
         ldFlags <- coreLift findLDFlags
         ldLibs <- coreLift findLDLibs
         tail <- linkTail sharedRuntime foreignLibs

         -- `-Wno-error=deprecated-declarations`: see `compileCommand`'s
         -- own comment on the same flag -- kept here too since this
         -- step's own `cc` invocation could in principle also compile
         -- from source (not just link an already-built object file),
         -- same reasoning either way.
         -- `-Wl,--gc-sections`: pairs with `compileCommand`'s own
         -- `-ffunction-sections -fdata-sections` -- see that flag's own
         -- comment for why this matters specifically for incremental
         -- mode's own per-module `.o`s.
         pure $ (escapeCmd $
             [cc, "-Werror", "-Wno-error=deprecated-declarations", "-Wl,--gc-sections"] ++ objectFiles
                  ++ ["-o", outFile] ++ tail)
                  ++ " " ++ (unwords [cFlags, ldFlags, ldLibs])

export
compileCFile : {auto c : Ref Ctxt Defs}
            -> (objectFiles : List String)
            -> (outFile : String)
            -> (foreignLibs : List String)
            -> (sharedRuntime : Bool)
            -> (verbose : Bool)
            -> Core (Maybe String)
compileCFile objectFiles outFile foreignLibs sharedRuntime verbose
    = do True <- runCommand verbose !(linkCommand objectFiles outFile foreignLibs sharedRuntime)
           | False => pure Nothing
         pure (Just outFile)

||| Links `objectFiles` into a shared library, with no runtime and no other
||| library: what the library needs is named in the `.link` file written next
||| to it, and the host links it (`Compiler.RC2.RC2`, rc2/doc/library-output.md).
export
sharedLibraryCommand : (objectFiles : List String) -> (outFile : String) -> Core String
sharedLibraryCommand objectFiles outFile
    = do cc <- coreLift findCC
         cFlags <- coreLift findCFlags
         ldFlags <- coreLift findLDFlags
         -- The soname is the file name, so a host that links it records the name, not a path
         -- (rc2/doc/library-output.md, "Where a shared library is found").
         pure $ (escapeCmd ([cc, "-shared", "-Werror", "-Wl,-soname," ++ fromMaybe outFile (fileName outFile)] ++ objectFiles ++ ["-o", outFile]))
                     ++ " " ++ unwords [cFlags, ldFlags]

export
linkSharedLibrary : {auto c : Ref Ctxt Defs}
                 -> (objectFiles : List String)
                 -> (outFile : String)
                 -> (verbose : Bool)
                 -> Core (Maybe String)
linkSharedLibrary objectFiles outFile verbose
    = do True <- runCommand verbose !(sharedLibraryCommand objectFiles outFile)
           | False => pure Nothing
         pure (Just outFile)
