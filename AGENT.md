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
  depend on lives under `libs/`.
  - `rc2/src/Compiler/RC2/` — the compiler: the driver (`RC2.idr`,
    `Stage.idr`, `CC.idr`, `LibraryFiles.idr`), the IR and its lowering
    (`RCExp.idr`, `RC.idr`, `Types.idr`, ...), the C emitter (`Emit.idr`,
    `Emit/`) and the `%foreign` handling (`ForeignSpec.idr`,
    `ForeignDivert.idr`). The optimisation passes and the analyses only
    they use are in `Opts/`. `rc2/src/Main.idr` is the executable.
  - `rc2/rc2.ipkg` builds `idris2-rc2`; `rc2/rc2api.ipkg` lists the same
    modules but has no `main`/`executable` or runtime build hooks, so it
    installs as a library; `rc2/rc2-norepl.ipkg` with
    `rc2/src_norepl/` builds `idris2-rc2-norepl`, the driver without a
    REPL (`rc2/doc/norepl.md`).
  - `rc2/support/rc2/` — the C runtime.
  - `rc2/tests/` — `verify.sh` and the `Test*/` regression tests, plus
    `bench.sh` and `bench/`, `refc-suite/`, `unit/`, `pool/`, `library/`,
    `tsan.sh`, `selfhost.sh` (`rc2/tests/README.md`).
  - `rc2/bootstrap/` — the C of `idris2-rc2-norepl` built by rc2 itself,
    the seed that builds rc2 without an Idris compiler
    (`rc2/doc/self-hosting.md`).
  - `rc2/BENCHMARKS.md` — the benchmark log.
- `rc2/doc/` — implementation deep-dives, one file per pass or subsystem
  (`ls rc2/doc/*.md`), meant to let a future session regain context
  without re-deriving the design. `reading-the-ir.md` is the practical
  reference for dumping and reading the `RCExp` IR. Before adding any
  `where`-bound collection to a pass, read
  `constant-constructor-specialization.md`'s "The `where`-clause trap"
  section. `TODO.md` holds only open gaps, and history lives in the git
  log; `rc2/doc/` is where the *why* and the
  bugs-found-along-the-way for a specific subsystem live.
  `rc2/doc/ja/` holds Japanese translations of some files directly
  under `rc2/doc/` (same filenames) — the English originals are always
  authoritative and are the only ones maintained on every edit; only
  update `rc2/doc/ja/` when specifically asked to translate/sync it.
- `env.sh` / `gen-env.sh` — environment setup; `source env.sh` before
  building/running rc2 or plain `idris2`. Also puts the self-built
  `install/bin` first on `PATH`, so plain `idris2` resolves to it.
- `libs/` — libraries for programs compiled with rc2, one package each:
  `rc2base`, `control-async`, `web`, `notcurses`, `sqlite`, `text-re2`, `termui`,
  `sdl3`, `opengl`, `stb-image`.
- `tools/` — standalone tools: `rcexpr-lint` (reference-count checker
  over an IR dump), `rcexpr-diff` (compares two IR dumps), `c-split`
  (splits a generated C file), `idris2-browser` (a terminal browser
  for the installed Idris 2 packages).
- `Makefile` — `all`, `install` and `clean` build rc2 with `idris2`,
  then upstream's prelude/base/contrib and the `libs/` packages with
  `idris2-rc2`. `pack.toml` declares `libs/rc2base` for pack.
- `code-style.md`, `code-style-Idris2.md`, `code-style-C.md` — the
  coding conventions (see below).
- `.claude/` — the `rc2-implementer` agent and the project skills.
  `.github/` — CI
  (`.github/ci/README.md`), the Claude and Copilot review workflows and
  `copilot-instructions.md`. `CLAUDE.md` and `GEMINI.md` only point here.

## Policy: don't use nixpkgs' idris2 for rc2 work

nixpkgs' `idris2` package is for the one-time bootstrap of the
self-built compiler ONLY -- never for building rc2, never for
reference/comparison test runs, unless there's a specific genuine need
(e.g. isolating whether a bug is specific to the self-built compiler's
own dev-snapshot state). `rc2/tests/verify.sh` and `rc2/tests/bench.sh`
use whatever `idris2` is first on `PATH`: run them after `source env.sh`,
which puts the self-built `install/bin` first (both stop with "no
'idris2' on PATH" without one; bench.sh then sources `env.sh` again
itself, verify.sh does not). For that specific-need case, run the compile by hand inside `nix-shell -p idris2`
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

See `README.md`'s own "2. Building and Installing rc2" and "Testing and Quality Assurance" sections for
the actual commands and flags (`idris2 --build rc2.ipkg`,
`rc2/tests/verify.sh`, `rc2/tests/bench.sh`) — don't duplicate them
here. CI (GitHub Actions: build, `verify.sh`, the pinned upstream Idris 2) is
described in `.github/ci/README.md`.

## Conventions

- Code, comments, and commit messages: English.
- When changing codegen (`Compiler/RC2/Emit.idr`, `Emit/Util.idr`,
  `Emit/Foreign.idr`, `RC.idr`, `Types.idr`, `RCExp.idr`), verify the generated C against real RefC
  (`idris2 --cg refc`) for parity, and re-run the full refc-suite plus
  the `rc2/tests/Test*/` smoke tests (`verify.sh` runs both) and benchmarks before considering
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

