# CLAUDE.md

This repo hosts **rc2**, an independent external C code generator backend
for Idris2. See `README.md` for the project overview, `TODO.md` for
open gaps; `KNOWN-BUGS.md` for bugs still present,
upstream or in rc2, that don't need re-investigating when they show
up again during testing. Fixed bugs go to `rc2/doc/` and the git
history, not there.

## Layout

- `idris2-src/` — clone of upstream Idris2 (gitignored, read-only, never
  edited; kept current via `git merge --ff-only origin/main`, not
  re-cloned). Both a reference (comparing generated C, checking prelude
  `%foreign` declarations, borrowing/porting regression tests) and the
  SOURCE this repo's own self-built idris2 toolchain (see `install/`
  below) is built from.
- `install/` — build output (gitignored). `install/bin/idris2` +
  `install/idris2-0.8.0/` is the PERMANENT self-built idris2 toolchain
  (self-hosted: its own prelude/base/contrib/network/idris2api all
  built by itself, not by nix) built from `idris2-src/` -- the default
  compiler for all rc2 work now (see policy note below). `install/` is
  also the place to `git clone` any external package needed only
  temporarily (e.g. for a one-off benchmark comparison) -- everything
  under `install/` is already gitignored wholesale, so nothing needs
  adding to `.gitignore` per clone. Don't clone such things at the repo
  root.
- `rc2/` — the actual deliverable: the rc2 compiler backend itself
  (own package, own runtime, own tests) and nothing else. Anything
  that isn't the compiler proper doesn't belong under `rc2/`, even
  when it exists only because of something rc2-specific — a
  standalone tool consuming rc2's own output lives at the repo root
  (e.g. `tools/rcexpr-lint`, moved out of `rc2/tools/` for exactly
  this reason), and a support library a program compiled with rc2 can
  depend on lives under `libs/` (`rc2base`, `control-async`, `web`, `notcurses`,
  `text-re2`).
- `rc2/doc/` — implementation deep-dives for specific compiler passes,
  meant to let a future session regain context without re-deriving the
  design (currently: `reuse-analysis.md` for the constructor-reuse-in-
  place pass, `native-type-inference.md` for native/unboxed Rep
  inference, `loop-conversion.md` for self-/mutual-tail-call ->
  `goto` conversion and native-shadow loop params, `reading-the-ir.md`
  for how to dump and read the `RCExp` IR itself — a practical
  reference, not a pass write-up, `dual-abi.md` for the dual (Boxed/
  native) calling convention letting native representations cross
  ordinary function-call boundaries — a living document, updated as
  later stages land, `con-alt-native.md` for caching a repeatedly-
  native-read constructor-destructured field into a fresh native
  shadow, `reuse-monadic-bind-gap.md` for an investigated-but-not-
  pursued gap: constructor reuse doesn't reach across a monadic-bind
  continuation, `inlining.md` for the whole-program inlining (on the case
  trees, before lifting) that lets an interface-dispatched comparison fuse into
  `RCmpCase` through a call boundary, `branch-sinking.md` for the
  loop-independent pass that moves a `let`-bound value into the one
  branch arm that actually reads it, dropping it everywhere else
  instead of computing it unconditionally, `pushdown.md` for the final-IR pass that moves the dup/drop run sitting right
  before a `case` into every branch head and cancels them there, `ffi-cexpr.md` for the `"CExpr:(expression),lib,header"` `%foreign` tag (a C
  expression or constant with `$1`/`$2` argument placeholders (and `$r` for an `Integer` result) instead of a
  shim function) and its bracket-aware option parser, `cast-fold-scope.md` for an
  investigated-but-not-pursued gap: why `Compiler.RC2.ConstFold`'s
  constant folding excludes `Char`-/`Double`-to-`String` casts and any
  `String`-sourced `Cast`, `const-con-fold.md` for folding a
  constructor whose fields are all recursively constant into a single
  immortal file-scope static (`RCConstCon`) instead of a fresh heap
  allocation on every evaluation),
  `speculative-closure-specialization.md` for cloning a callee per
  distinct closure argument seen at its call sites, and
  `constant-constructor-specialization.md` for its sibling that does
  the same for a constant interface dictionary -- whose own "The
  `where`-clause trap" section is worth reading before adding any
  `where`-bound collection to a pass, `constructor-escape-analysis.md` for
  dropping a constructor built and only `case`-matched in the same
  function (`ConstFold`'s known-constructor fold and
  `Compiler.RC2.PushCon`; the post-`LateInline` part is still design), `dead-code-elim.md` for the
  whole-program mark-and-sweep pass that drops definitions rc2's own
  optimizations (Inline, DualABI's Stage 3a wrapper split) leave with
  zero remaining callers, run in `toRCDefs` after DualABI, `fun-dedup.md` for
  merging functions whose bodies are equal up to the numbering of their locals,
  `fwd-alias.md` for pointing every reference at the target of a function that only
  forwards its parameters to another,
  `batched-drops.md` for making a run of drops or dups in the generated C an out-of-line call per six,
  `shared-subtrees.md` for making the repeated subtrees of a function one new function each copy calls,
  `join-points.md` for making the repeated tail subtrees of a function one block each copy jumps to,
  `stack-con.md` for building a constructor that never leaves its function in the C frame,
  `concurrency.md` for the runtime's
  multi-step move to thread-safety -- atomic reference count, then real
  OS thread spawning (`refc_fork`) and Mutex/Condition, then the
  remaining `System.Concurrency`-family primitives plus a joinable fork
  and `Channel` -- a living document, updated as later stages land,
  `directives.md` for the `--directive`/`%cg rc2 <directive>` mechanism
  itself -- pipeline-stage disabling, debug dumps, and C code injection
  -- rather than any one specific pass, `caf-memoization.md` for the
  `RMemoize` IR node that memoizes a plain top-level `unsafePerformIO`
  CAF (Boxed CAFs only; the doc explains why the native case turned
  out unreachable), `struct-return.md` for returning a constructor
  of at most eight fields as a by-value `{tag, f0, ...}` struct from a DualABI
  worker, `world-arity-raising.md` for the pass that
  passes the world to a function returning a closure waiting for it,
  so its callers call instead of applying, `leaf-tail-calls.md` for
  calling a known function directly from a tail position, instead of
  through a closure, unless the call stays inside a cycle of tail calls, `library-output.md` for building the `%export`ed functions into a static or shared library, `trampoline-elision.md` for leaving out the
  trampoline around a call whose callee never returns a pending closure, `static-closures.md` for closures over
  constants only built once as file-scope statics, `list-divert.md` for replacing upstream's two-pass tail-recursive list functions by naive ones TRMC makes one loop, `nat-magic.md` for `Data.Nat.isLTE` and `lte` in constant time, `dead-fields.md` for a copy of a function that does not make the fields of its result a caller does not read, `trmc.md` for tail recursion
  modulo constructor, which turns `x :: f xs`-shaped recursion into a
  loop that fills each cell's hole, `closure-accumulator.md` for
  its sibling that keeps a `c . (y ::)` difference list as such a chain
  of cells, `dead-args.md` for removing the unused arguments the
  frontend gives `where` functions, `constructor-layout.md` for the
  field layout of constructor and closure cells, and why they are that
  size, `hybrid-refcount.md` for plain refcount operations until a
  process-wide flag says the program went multi-threaded,
  `immediate-ints.md` for keeping `Int`/`Int64`/`Bits64`/`Integer` in the pointer
  word when they fit in 62 bits, `lambda-lifting.md` for rc2 lifting
  lambdas itself instead of taking upstream's `Lifted` (and what lifting
  loses), and `lazy-memoization.md` for memoizing a `Lazy`/`Inf` value
  behind a lazy cell, `world-erased-marks.md` for the `[erased]`/`[world]` constants and
  what was tried (and dropped) to mark the world on parameters. `null-params.md` for the parameters that can only hold the world or
  an erased value, which get a native NULL type in the worker. `TODO.md` holds only open gaps, and history lives in the git
  log; `rc2/doc/` is where the *why* and the
  bugs-found-along-the-way for a specific subsystem live.
  `rc2/doc/ja/` holds Japanese translations of some files directly
  under `rc2/doc/` (same filenames) — the English originals are always
  authoritative and are the only ones maintained on every edit; only
  update `rc2/doc/ja/` when specifically asked to translate/sync it.
- `env.sh` / `gen-env.sh` — environment setup; `source env.sh` before
  building/running rc2 or plain `idris2`. Also puts the self-built
  `install/bin` first on `PATH`, so plain `idris2` resolves to it.

## Policy: don't use nixpkgs' idris2 for rc2 work

nixpkgs' `idris2` package is for the one-time bootstrap of the
self-built compiler ONLY -- never for building rc2, never for
reference/comparison test runs, unless there's a specific genuine need
(e.g. isolating whether a bug is specific to the self-built compiler's
own dev-snapshot state). `rc2/tests/verify.sh` and `rc2/tests/bench.sh`
use whatever `idris2` is first on `PATH` after they source `env.sh`,
which puts the self-built `install/bin` first -- so neither script can
switch to nixpkgs' `idris2` while the self-built one exists. For that
specific-need case, run the compile by hand inside `nix-shell -p idris2`
without sourcing `env.sh`. Do not regress back to nix-idris2-by-default.

## Building/running a single test by hand

Use `rc2/build/exec/idris2-rc2` directly with an explicit `--cg rc2`,
never plain `idris2` with no `--cg` flag -- that silently falls back to
upstream's default Chez backend and produces/runs a `.ss` file instead,
which is not what you want here:

```sh
cd rc2/tests
../build/exec/idris2-rc2 --cg rc2 TestN/TestN.idr -o build/TestN_rc2
./build/TestN_rc2
```

See `rc2/tests/verify.sh`'s own header comment for the full version
(cwd requirements, `TestN.c` companion files, etc.).


## コーディング規約
コードを書く際には言語中立コーディング規約 code-style.md を読みその規約に従う事



### テストコード

退行テストとスモークテストは、期待出力をテキストファイルに置き、diffだけで成否を判定する。
テストは`rc2/tests/verify.sh`で実行する。`Test*/`は自動で拾われるが、
`LEAK_SENSITIVE_TESTS`・`NO_REFC_DIFF_TESTS`への登録は手で行う。単体で走らせる手順は
このスクリプトの冒頭コメントに保つ。生成物(Cコード、IRダンプ、テスト出力)は
`rc2/tests/build/`に残り、次回の実行開始時に掃除される。
ベンチマークは`rc2/tests/bench.sh`で取る。


## Build & test

See `README.md`'s own "Building and running" and "Testing" sections for
the actual commands and flags (`idris2 --build rc2.ipkg`,
`rc2/tests/verify.sh`, `rc2/tests/bench.sh`) — don't duplicate them
here. CI (GitHub Actions: build, `verify.sh`, the pinned upstream Idris 2) is
described in `.github/ci/README.md`.

## Conventions

- Code, comments, and commit messages: English.
- When changing codegen (`Compiler/RC2/Emit.idr`, `Emit/Util.idr`,
  `Emit/Foreign.idr`, `RC.idr`, `Types.idr`, `RCExp.idr`), verify the generated C against real RefC
  (`idris2 --cg refc`) for parity, and re-run the full refc-suite plus
  the `rc2/tests/*.idr` smoke tests and benchmarks before considering
  the change done.
- Never modify git config. Set identity inline per-commit only:
  `git -c user.name="..." -c user.email="..." commit ...`.
- Only commit when the user explicitly asks.
- Don't delete test build artifacts (`build/`, generated `.c` files)
  immediately after a test run — leave them in place for review until
  after the related commit lands. They're gitignored, so nothing extra
  ends up staged.
- TODO.mdには積み残しの課題を記録する。実装が済んでドキュメント化した項目は削除する。
- ドキュメントを読めばわかる事はコードのコメントには書かず、参照リンクの記載に留める。
- 最終出力段の Emit(`Compiler/RC2/Emit.idr`、`Emit/Util.idr`、`Emit/Foreign.idr`)ではコードを変形しない。
  Emit は IR をそのまま C に写すだけにして、生成されるコードを変える処理(最適化、上流の不具合の回避、
  特定の宣言だけの特例、文の追加や省略)は、すべて IR に対するパスとして書き、IR のダンプ
  (`--directive dumprcexpr`)に現れるようにする。上流の宣言の差し替えは `ForeignDivert` が手本。
  こうすれば変形が `rcexpr-lint` と IR の `check.sh` で検査でき、他のパスとの前後関係も見える。
  Emit が前提にする不変条件(例: 空の `case` が来ない)は、前のパスで保証し、`rcexpr-lint` で検査する。
  Emit の側で穴埋めはしない。Emit に今ある変形は負債として扱い、手を入れる機会にIR側へ移す。


## サブエージェント

目的に応じて適切なサブエージェントを活用し、トークン消費量の削減に務める事。
例えば、

- よく練られた設計がすでに存在する機能の実装は rc2-implementer（Sonnet、Low effort）に任せる。
  解決困難な問題に衝突したらその時点で作業を止め、状況をまとめてメインに返させる。
  メインが判断し、SendMessage で同じエージェントに続きを指示する。
- ログやダンプの解析は思考する必要が無い単純作業なので log-analyzer（Sonnet、Low effort）
  に任せ、結果の要点だけをメインエージェントに戻す。
- 探すべきものが判っている調査も log-analyzer に任せる。
- effort は呼び出し時に指定できないので、エージェント定義の frontmatter で固定する。
- 文書の修正は、行番号や段落ではなく目的で依頼する（例:「この誤った説明をファイルから
  取り除く。同じ内容に触れている見出しや参照も直す」）。範囲を行で縛ると、周りの
  見出しや参照が食い違ったまま残る。書き換えた節は見出しから通して読み直させ、
  前の節を読んでいない人にも通じる文にさせる。返ってきた差分はメインが読んでから確定する。

