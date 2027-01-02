# idris2-rc-cg (rc2)

*[English](README.md)*

idris2-rc-cg（rc2）は、依存型プログラミング言語[Idris 2](https://github.com/idris-lang/Idris2)のための高速で堅牢な、独立した外部C言語コード生成バックエンドです。

Idris 2公式のCバックエンド（RefC）の基本設計（値の表現、参照カウント、クロージャ機構）を手本にしつつ、上流RefCの根本的な制約を解決しています。提供するのは、Perceus方式の参照カウント最適化パイプライン、POSIXスレッドによる本格的なマルチスレッド並行処理、厳密なUnicode準拠、インクリメンタルコンパイル、そして実用的なネイティブC ABI連携ツールキットです。

rc2は、上流のIdris 2本体を変更せずに開発されています。手を加えていない参照用のIdris 2チェックアウトと同じ場所に独自のリポジトリを置き、完全に独立した実行ファイル`idris2-rc2`としてビルドします。

---

## 目次

- [主な特徴とハイライト](#主な特徴とハイライト)
- [クイックスタート](#クイックスタート)（[環境準備](#1-環境変数の準備) / [ビルド](#2-rc2本体のビルドとインストール) / [ライブラリ導入](#3-サポートライブラリrc2baseのインストール) / [コンパイル実行](#4-プログラムのコンパイルと実行) / [セルフホスティング](#5-rc2-自身でコンパイラをビルドするセルフホスティングchez-scheme-なし) / [性能計測](#ビルド時の性能計測--timing)）
- [付属エコシステムと開発ツール](#付属エコシステムと開発ツール)（[rc2base](#libsrc2baseネイティブc-abiツールキット) / [control-async](#libscontrol-asyncタスクとノンブロッキングソケット) / [web](#libswebhttpクライアントとサーバ) / [text-re2](#libstext-re2google-re2正規表現バインディング) / [sqlite・notcurses・sdl3・opengl・stb-image・termui](#その他のバインディングsqlite-notcurses-sdl3-opengl-stb-image-termui) / [rcexpr-lint](#toolsrcexpr-lintir静的解析バグ検出ツール) / [rcexpr-diff](#toolsrcexpr-diffir差分比較ツール) / [c-split](#toolsc-splitcファイル分割ツール) / [idris2-browser](#toolsidris2-browserパッケージブラウザ)）
- [アーキテクチャと最適化パイプライン](#アーキテクチャと最適化パイプライン)（[リポジトリ構成](#リポジトリ全体の構成) / [コンパイラ内部構成](#コンパイラ本体rc2の内部構成) / [パイプラインの順序](#パイプラインの順序) / [最適化パス](#主要な最適化パス10の技術的柱)）
- [上流RefCとの意図的な違い・改善点](#上流refcとの意図的な違い改善点)（[Char](#1-完全なunicodeスカラー値に対応したchar) / [String](#2-コードポイント準拠とnul終端安全なstring) / [pthread](#3-本物のマルチスレッド並行処理pthread) / [%export](#4-ネイティブc-abiとの直接連携export) / [ライフサイクル](#5-プロセスのライフサイクルとロケール非依存な数値書式化) / [CAF・Lazyメモ化](#6-正しい意味論を保証するcafとlazy--infのメモ化) / [数の計算](#8-型検査器と一致する数の計算)）
- [%cg rc2ディレクティブによるチューニング](#cg-rc2ディレクティブによるチューニング)
- [インクリメンタルコンパイル（--inc rc2）](#インクリメンタルコンパイル--inc-rc2)
- [テストと品質保証](#テストと品質保証)（[verify.sh](#一括回帰テストverifysh) / [snapshot・nopass](#出力を変えない変更の検証snapshotsh-nopasssh) / [bench.sh](#性能測定ベンチマークbenchsh) / [IRリンター](#irリンター単体テスト)）
- [現状とサポート範囲](#現状とサポート範囲)

---

## 主な特徴とハイライト

### 独立したIRパスによる高精度な参照カウント（Perceus / Koka方式）
RefCは、Cコードを出力する途中で、参照カウントの判断をアドホックに差し込みます。rc2はこれと違い、ANF正規化した中間表現`RCExp`の上で、所有権解析を独立したパスとして実行します。明示的な`RDup`、`RDrop`、`RFree`ノードは一度だけ挿入されます。そのため後続の最適化は厳密に健全なまま保たれ、C出力は機械的な変換だけになります。

### コンストラクタのその場再利用（In-place Reuse）
パターンマッチで分解した値が実行時に一意に所有されている（参照カウントが1）場合、rc2は同じ形状のセルを解放して確保し直さず、既存のヒープセルをその場で更新します。

### ネイティブ型推論（Unboxing）と二重ABI（Dual ABI）
固定幅の数値の中間値は、unboxedなnative値として推論されます。二重呼び出し規約（`DualABI`）により、native値は関数境界を越えてもボックス化されません。ループ変換は、自己末尾再帰と相互末尾再帰のループ全体でカウンタをアンボックスのまま保ちます。頻繁に読まれるフィールドは、native shadowとしてキャッシュされます（`ConAltNative`）。

### 本物のマルチスレッド並行処理（POSIX Threads）
上流RefCのスタブ（`exit(0)`）に代えて、rc2は本物のデタッチされた`pthread`を起動します。ハイブリッド参照カウントは、第2スレッドが実際に生成されるまで高速な非アトミック命令を使います。シングルスレッドの処理にアトミック操作のコストは一切かかりません。

### 厳密なUnicode準拠とNUL安全な文字列
`Char`は32ビットのUnicodeスカラー値を保持し、`String`はChez Schemeと同じコードポイント単位の意味論に厳密に従います。ヘッダのパディングに明示的なバイト長フィールド（`len`）を持つため、埋め込みNUL（`\0`）を含む文字列も、切り捨てられることなく往復でき、パターンマッチも安全に行えます。

### ネイティブC ABIラッパーの自動生成（`%export`）
rc2は、`%export`で公開したIdris 2関数に対して、本物のネイティブC ABIラッパーを生成します。スカラー型、GMP `Integer`、文字列、ポインタ、構造体のマーシャリングとボックス化・アンボックス化は自動で行われます。素のCコードは、ランタイムの内部表現を知らなくてもIdris関数を呼べます。

### インクリメンタルコンパイル（`--inc rc2`）
rc2はモジュールごとに個別のオブジェクトファイル（`.o`）へコンパイルし、ビルドをまたいで再利用します。反復開発中のコンパイル時間は大幅に短くなります。

### 充実したネイティブツールキット
rc2は、広範なネイティブツールキットを同梱しています。`MVar`を備えた`libs/rc2base`、`Task`スケジューラを備えた`libs/control-async`、HTTPクライアントとHTTP/1.1サーバを備えた`libs/web`、Google RE2バインディング、そして静的IR検査ツール`tools/rcexpr-lint`です。`tools/rcexpr-lint`は、use-after-freeやdouble-dropのバグを、実行前に静的に検出します。

---

## クイックスタート

### 1. 環境変数の準備

リポジトリをクローンしたら、環境設定ファイルを生成してシェルに読み込みます。

```sh
./gen-env.sh
source env.sh
```

- `gen-env.sh`は`env.sh`を生成します。`env.sh`は、自前ビルドのコンパイラがある`install/bin`を`PATH`に加え、サポートライブラリのパスも設定します。`idris2 --build`のChez Schemeバックエンドの段階にはChez Schemeが必要で、Idris 2は環境変数`CHEZ`から実行ファイルを取得し、なければ`PATH`上の`chez`、`chezscheme`、`chez-scheme`、`chezscheme9.5`、`scheme`のいずれかを探します（`gen-env.sh`自身が確認するのは`scheme`だけです）。
- `idris2-src/`は`https://github.com/idris-lang/Idris2.git`のクローンです。参照資料として、また自前ビルドのIdris 2コンパイラのブートストラップ元としてのみ使います（編集しません）。
- `install/`はビルド成果物のローカルインストール先です（gitignore対象）。

### 2. rc2本体のビルドとインストール

```sh
cd rc2
source ../env.sh
idris2 --build rc2.ipkg && idris2 --install rc2.ipkg
```

- `source ../env.sh`により、自前ビルドの`install/bin/idris2`が`PATH`の先頭に置かれます。このコンパイラはブートストラップ時に`install/`を既定のプレフィックスとして埋め込んでいるため、`IDRIS2_PREFIX`のexportは不要です。
- *（注：nixpkgsの`idris2`でビルドする場合は、`export IDRIS2_PREFIX="$(cd .. && pwd)/install"`を明示的に指定する必要があります。nixpkgsの既定は、読み取り専用のnix storeのパスを指すためです）*
- ビルドにより、実行ファイル`rc2/build/exec/idris2-rc2`が生成されます。
- rc2でコンパイルした全プログラムにリンクされるランタイムライブラリ（`libidris2rc2.a`）は`rc2/support/rc2/`にあります。`rc2.ipkg`のフックで自動的にビルド・インストールされ、`make -C support/rc2 && make -C support/rc2 install`で単独に再ビルドすることもできます。

### 3. サポートライブラリ（rc2base）のインストール

実用的なプログラムのほとんどでは、付属のサポートライブラリ[`libs/rc2base/`](#libsrc2baseネイティブc-abiツールキット)が必要です。上流の`%foreign`プリミティブのうち、RefC用の実装がないもの（GMPによる`Integer`演算、`Data.Buffer`の一部、`Data.Double`の定数、`System.Random`など）に、C実装を提供するためです。

```sh
cd ..
source env.sh
(cd libs/rc2base && idris2 --install rc2base.ipkg)
```

- 自前ビルドの`idris2`は、既定で自身のインストール先（`install/`）を探します。そのため、ここにインストールしたパッケージは、パッケージパスを追加設定しなくても自動的に見つかります。

### 4. プログラムのコンパイルと実行

rc2コード生成バックエンドで、Idris 2のプログラムをコンパイルします。

```sh
./rc2/build/exec/idris2-rc2 --cg rc2 -p rc2base Program.idr -o program
./program
```

- 生成したCコードは、ランタイムライブラリと同じ`-O2`で既定でコンパイルされます。
- 最適化を無効にするには、`CFLAGS=-O0`を渡すか、`IDRIS2_CFLAGS`を設定します。

### 5. rc2 自身でコンパイラをビルドする（セルフホスティング、Chez Scheme なし）

> **実験的な機能です。** rc2でビルドしたコンパイラは、Chez版より遅くなります。`libs/prelude`のビルドで実行する命令数は約2.1倍で、`idris2-rc2-norepl`のビルドは、Chez版で約10分のところ約12分かかります（Cのコンパイルを含みます）。Chez Schemeなしでrc2を試すための機能で、普段使いのコンパイラには向きません。数値は`rc2/doc/self-hosting.md`にあります。

`idris2-rc2-norepl` は、REPL を持たないドライバを使う同じコンパイラです（`rc2/doc/norepl.md`）。rc2 でこれをビルドでき、できたコンパイラは、ライブラリと自分自身をビルドし、コンパイラの API パッケージを型検査して、Chez 版と同じ出力になります。分かったこと、数値、未解決の点は`rc2/doc/self-hosting.md`にあります。

```sh
cd rc2
source ../env.sh
idris2 --build rc2.ipkg && idris2 --install rc2.ipkg          # 1. 手順2と同じ（Chezがidris2-rc2とrc2パッケージをビルドします）
build/exec/idris2-rc2 --cg rc2 --build rc2-norepl.ipkg        # 2. rc2がコンパイラをビルドします。約10分
build/exec/idris2-rc2-norepl --cg rc2 Program.idr -o program  # 3. idris2-rc2と同じように使えます
```

- 手順2は114 MBのCファイルを作ってコンパイルするので、時間の大半はCコンパイラです。Chez Schemeはここでは動きませんが、手順1ではまだ動きます。最初のコンパイラとライブラリの`.ttc`は、Chez製の`idris2`が作るためです。
- `rc2/tests/selfhost.sh [stage1|libs|api|fixed|all]`が、この実験を`rc2/build/selfhost`の下で繰り返します。`libs`は`prelude`、`base`、`linear`、`network`、`contrib`、`test`をrc2版コンパイラでビルドし、`api`は`idris2api`を型検査し、`fixed`は`idris2-rc2-norepl`をもう一度ビルドして、Cが同じことを確かめ、`diff`は`rc2/tests`を両方のコンパイラでコンパイルしてCを比べます。
- rc2版コンパイラにはREPLがなく（`--ide-mode`、`--yaffle`、`--ttm`、`--repl`、`--client`は断ります）、Chez版より遅くなります（この節の冒頭の注を参照）。

### ビルド時の性能計測（--timing）

上流Idris 2の`--timing N`フラグで、コード生成パイプラインの所要時間を確認できます。

- `--timing 1`：コード生成全体の合計時間（"Code generation overall"）を表示します。
- `--timing 2`：合計時間を、`rc2: <stage>`というラベルのrc2パイプライン段階ごとに分けて表示します（inline, RC normalize, ConstFold, CAF memoization, RC annotate/reuse/ConAltNative, mutual loop, loop conversion, sink, dual ABI, dead-code elimination, dup merge, C generation, C compile, C link）。
- `--timing 3`：計算量の大きい段階（inlineやloop conversionなど）を、名前付きの下位フェーズにさらに分けて表示します。
- `--directive no<stage>`で無効にした段階は、実際には0であるかのような所要時間を出さず、計測行そのものを出力しません。

---

## 付属エコシステムと開発ツール

### `libs/rc2base/`：ネイティブC ABIツールキット

```
libs/rc2base/
├── rc2base.ipkg   Idris2パッケージ: Control.Concurrent.{MVar,Atomic},
│                  Data.Text/Data.TextBuffer, Data.String.{FFI,RC2},
│                  Data.Double.{RC2,Convert}, Data.IORef.RC2, Data.Integer.GMP, Data.Queue,
│                  Language.RCExpr.{AST,Lexer,Parser},
│                  Network.{RC2,URL},
│                  System.Concurrency.RC2, System.FFI.C.{Array,Ptr,Sizeof},
│                  System.GC.RC2, System.Linux.Epoll,
│                  System.Random.Xoroshiro{128PlusPlus,64StarStar},
│                  Text.Encoding.UTF8, Text.Regex.POSIX
├── src/           上記モジュールのIdris2ソース
├── support/c/     Cシム（libidris2rc2base.a）。prebuild / postinstallフックでビルド
├── doc/           主要コンポーネントの設計ノート（regex-posix.md、url.md ほか）
└── tests/         各モジュールの単体テスト（verify.sh）
```

上流の`base`や`contrib`に欠けている、または不十分な機能を補う基盤パッケージです。

- **ネットワーク**：バッファへのソケットIO（`Network.RC2`）、URLパーサ（`Network.URL`）。
- **並行処理・同期プリミティブ**：Haskell風の`MVar`、アトミックカウンタ（`Control.Concurrent.*`）、OSネイティブのスレッドとMutex（`System.Concurrency.RC2`）。
- **低レベルC連携とメモリ**：POSIX正規表現（`Text.Regex.POSIX`）、GMP整数演算（`Data.Integer.GMP`）、メモリバッファ、生UTF-8バイト列の変換（`Text.Encoding.UTF8`）、不透明なFFI値に対する参照カウントの明示的な操作（`System.GC.RC2`）。
- **コンパイラ解析基盤**：rc2が出力するIRダンプのパーサ（`Language.RCExpr.*`）。

モジュールごとの設計ノートは[`libs/rc2base/README.ja.md`](libs/rc2base/README.ja.md)を参照してください。

### `libs/control-async/`：タスクとノンブロッキングソケット

`Task`モナド（spawn/both/race、キャンセル、タイマー）と、`epoll`と任意で`io_uring`の上のスケジューラ、複数スレッドのタスクのための`Ref`/`MVar`/`Chan`、そのためのノンブロッキングソケット（`Control.Task*`、`Network.Async`）を備えます。`rc2base`に依存し、そこから切り出したパッケージです。`web`と`termui`はこの上で動きます。`libs/control-async/tests/verify.sh`（先に`libs/rc2base/tests/verify.sh`）でビルドし、プログラムは`-p control-async -p rc2base -p contrib`でコンパイルします。[`libs/control-async/README.ja.md`](libs/control-async/README.ja.md)を参照してください。

### `libs/web/`：HTTPクライアントとサーバ

`System.Linux.Epoll`上のHTTP/1.1サーバ（`Network.HTTP.Server`）と型安全なExpress風ルータ（`Network.HTTP.Route` / `Router`）、`Control.Task`のタスクで作った2つ目のサーバ（静的ファイル、CGI、リバースプロキシ、URL書き換え付き。`Network.Async.HTTP.*`）、libcurlのクライアントとOpenAI互換のチャットクライアント、OAuth 2.0（PKCE）ログイン（`Network.HTTP.Client.*`）を備えます。`rc2base`と`control-async`に依存し、`rc2base`から切り出したパッケージです。`libs/web/tests/verify.sh`（先に`libs/rc2base/tests/verify.sh`と`libs/control-async/tests/verify.sh`）でビルドし、プログラムは`-p web -p control-async -p rc2base -p contrib`でコンパイルします。[`libs/web/README.ja.md`](libs/web/README.ja.md)を参照してください。

### `libs/text-re2/`：Google RE2正規表現バインディング

```
libs/text-re2/
├── text-re2.ipkg   Idris2パッケージ: Text.Regex.RE2
├── src/            Idris2ソース
├── support/c/      C++シム（re2_util.cpp, libidris2rc2re2.so）
├── doc/regex.md    独立パッケージ化の設計背景
└── tests/          TestRE2.idr
```

線形時間でのマッチングを保証する、Googleの[RE2](https://github.com/re2)正規表現エンジンへのバインディングです。

`rc2base`から分離してあるのは、`rc2base`が依存するものを標準的なCツールチェーン（`gcc` / `ar`）だけに保つためです。RE2にはC++コンパイラ（`g++`）が必要で、Abseilの多数のフラグ（`pkg-config --libs re2`）も、専用の共有ライブラリ（`libidris2rc2re2.so`）にリンクする必要があります。通常の用途なら、`rc2base`の`Text.Regex.POSIX`が、外部依存のない正規表現マッチングを提供します。詳細は[`libs/text-re2/README.md`](libs/text-re2/README.md)を参照してください。

### その他のバインディング（sqlite, notcurses, sdl3, opengl, stb-image, termui）

- **`libs/sqlite/`**：SQLite（`Database.SQLite`）。パラメータ、タプルやレコードとしての行の読み取り、トランザクション、複数スレッドでの共有と`Control.Task`からの利用。Cのシムは持たず、使うプログラムのコンパイルに`sqlite3.h`と`libsqlite3`が必要。詳細は[`libs/sqlite/README.md`](libs/sqlite/README.md)を参照。
- **`libs/notcurses/`**：notcursesで高機能な端末UIを構築するための、rc2専用バインディング（`System.Notcurses`）。詳細は[`libs/notcurses/README.md`](libs/notcurses/README.md)を参照。
- **`libs/sdl3/`**：SDL3のrc2専用バインディング。窓、入力イベント、OpenGLコンテキストを扱う（`System.SDL3`）。詳細は[`libs/sdl3/README.md`](libs/sdl3/README.md)を参照。
- **`libs/opengl/`**：OpenGL 3.3〜4.6のコアプロファイルのrc2専用バインディング（`Graphics.GL`）。コンテキストを作るライブラリは選ばない。詳細は[`libs/opengl/README.md`](libs/opengl/README.md)を参照。
- **`libs/stb-image/`**：stb_imageによる画像ファイルの読み書き（`Graphics.STB.Image`）。PNG、JPEG、BMP、TGAなど。信頼できる画像だけに使う。詳細は[`libs/stb-image/README.md`](libs/stb-image/README.md)を参照。

### `tools/rcexpr-lint/`：IR静的解析・バグ検出ツール

```
tools/rcexpr-lint/
├── RcexprLint.idr  CLI: .rcexprファイルを読み、異常とメトリクスを出力
├── Lint.idr        検査の中核となる規則
├── Metrics.idr     静的メトリクス（定義数、アロケーション数、クロージャ数、呼び出し数、dup/drop数）
├── README.md       検出範囲とレポートの見方
└── tests/          テストフィクスチャと verify.sh
```

IRダンプ（`--directive dumprcexpr`）から参照カウントの遷移を直接再導出し、コンパイル時にメモリ安全性を検証する静的解析ツールです。

- **検出する問題**：use-after-free（カウントが0に達した`Boxed`のローカル変数を読むこと）と、double-drop（すでに解放された変数を再度dropすること）を検出します。
- **開発の背景**：`Sink.idr`で、原因を突き止めにくい所有権バグに3回遭遇したことから開発されました。valgrindで欠陥を表に出すには、特定のテストを実行し、メモリを再利用させる必要があります。このツールは、コンパイルできるプログラムなら*どれでも*静的に検査できます。
- **静的メトリクス**：定義数、新規アロケーションとセルのその場再利用の件数、クロージャ数、関数呼び出し数、`dup`/`drop`の箇所数を報告します。最適化パスの評価に使えます。

```sh
source env.sh
rc2/build/exec/idris2-rc2 --cg rc2 --directive dumprcexpr Prog.idr -o prog
tools/rcexpr-lint/build/exec/rcexpr-lint build/exec/prog.rcexpr
```

規則、終了コード、既知の制限（`case`の分岐で束縛されたフィールドは明示的な`Rep`を持たないため、`Boxed`と仮定される）は、[`tools/rcexpr-lint/README.md`](tools/rcexpr-lint/README.md)を参照してください。

### `tools/rcexpr-diff/`：IR差分比較ツール

2つの`.rcexpr` IRダンプを定義単位で比較します。変数の識別子を出現順に正規化し、コンパイラが生成した名前の連番を取り除きます。そのため、コンパイラのリビジョン間でどの定義が変わったかだけを、変数名の付け替えという連鎖的なノイズなしに取り出せます。詳細は[`tools/rcexpr-diff/README.md`](tools/rcexpr-diff/README.md)を参照してください。

### `tools/c-split/`：Cファイル分割ツール

rc2がプログラム全体について書き出す1つの`.c`ファイルを、共有ヘッダと複数のパートに分割し、Cコンパイラがそれを小分けにして並列に処理できるようにします。`--directive writecc --directive nocc`を指定すると、rc2はコンパイルとリンクのコマンドを実行せず、`.c`の隣に書き出します。`c-split --commands`は、それをMakefileにします。セルフホスティングしたコンパイラ（Cで111 MB）では、1回の`clang`で9分・2.2 GBかかるところ、`make -j4`なら5分・0.95 GBで済みます。詳細は[`tools/c-split/README.ja.md`](tools/c-split/README.ja.md)を参照してください。

### `tools/idris2-browser/`：パッケージブラウザ

環境にインストールされているIdris 2のパッケージを端末で閲覧するツールです。パッケージとその統計、モジュール、各モジュールの定義（種類・型・ドキュメントコメント）を表示し、全定義名を検索できます。`idris2api`を使うインデクサ（Chez）がインストール済みのTTCファイルを読んでJSONの索引を作ります。索引の形式は公開されているので、エディタのプラグインからも読めます。画面はrc2と`termui`で作っています。詳細は[`tools/idris2-browser/README.ja.md`](tools/idris2-browser/README.ja.md)を参照してください。

---

## アーキテクチャと最適化パイプライン

### リポジトリ全体の構成

```
.
├── env.sh          生成された環境設定（ビルド・実行前にsourceする。gitignore対象）
├── gen-env.sh       env.shを再生成するスクリプト（Chez Schemeがscheme名で見つかることを確認する）
├── idris2-src/      github.com/idris-lang/Idris2のクローン（参照用・ブートストラップ用、gitignore対象）
├── install/         自前ビルドツールチェーンおよびrc2のローカルインストール先（gitignore対象）
├── libs/rc2base/    付属のネイティブC ABIサポートライブラリ
├── libs/control-async/  Taskモナド、スケジューラ、ノンブロッキングソケット（rc2baseが必要）
├── libs/web/        HTTPクライアントとサーバ（rc2baseとcontrol-asyncが必要）
├── libs/text-re2/   Google RE2正規表現バインディング
├── libs/sqlite/     SQLiteバインディング（Database.SQLite、rc2baseが必要）
├── libs/notcurses/  notcursesバインディング（System.Notcurses）
├── libs/sdl3/       SDL3バインディング（System.SDL3）
├── libs/opengl/     OpenGLバインディング（Graphics.GL）
├── libs/stb-image/  画像ファイルの読み書き（Graphics.STB.Image）
├── tools/           IR検証・差分解析ツール、Cファイル分割ツール、パッケージブラウザ（rcexpr-lint, rcexpr-diff, c-split, idris2-browser）
└── rc2/             コアコンパイラ本体
```

### コンパイラ本体（`rc2/`）の内部構成

rc2は上流の構文木（case tree）を受け取り、独自のANF中間表現`RCExp`へ変換して、最適化パスを適用し、Cコードを出力します。

```
rc2/
├── rc2.ipkg           Idris2パッケージ設定。実行ファイル idris2-rc2 をビルド
├── rc2api.ipkg        同じモジュールを持つが、実行ファイルとランタイムのビルドフックがなく、ライブラリとしてインストールする
├── rc2-norepl.ipkg    REPL を持たないドライバ idris2-rc2-norepl をビルド（src_norepl/）
├── src/Compiler/RC2/  コンパイラ本体。最適化パス（下の「パイプラインの順序」に順番どおり並べる）は Opts/ にある
│   ├── RCExp.idr        IR定義。ANF正規化され所有権注釈を持つ式構造
│   ├── Util.idr         依存の少ない共通ユーティリティ（import循環を防ぐ末端設計）
│   ├── Types.idr        native / boxed 表現の推論（Rep）
│   ├── WorkerName.idr   rc2 が合成する関数の名前
│   ├── Stage.idr        `--directive no<stage>` で止められるステージの一覧
│   ├── ForeignSpec.idr  %foreign 規約文字列（C:/RefC:/RC2:/CExpr:/C__collect_safe:）のパーサ
│   ├── Emit.idr         RCExp -> C コードの機械的変換
│   ├── Emit/Util.idr        名前マングリング、リテラル・値出力、クロージャ、FFI 型変換
│   ├── Emit/Foreign.idr     %foreign / %export ラッパー生成と FFI マーシャリング
│   ├── Emit/ExternRefs.idr  インクリメンタルコンパイル用の前方宣言ウォーカー
│   ├── Pretty.idr       RCExp ダンプ出力（--directive dumprcexpr）
│   ├── CC.idr           C コンパイラ起動とリンク処理
│   ├── LibraryFiles.idr 静的・共有ライブラリと一緒に書き出すファイル
│   ├── RC2.idr          バックエンドエントリポイントとパイプライン登録
│   └── Opts/            最適化パスと、パスが共有する解析:
│       ├── Rewrite.idr      複数のパスが共有する木全体の書き換え
│       ├── NativeUse.idr    式がどの局所変数を native として読むか
│       ├── CalleeTable.idr  呼び出し先が引数ごとに native で読むかの表（呼び出し側が使う）
│       └── Pending.idr      未完了のクロージャを返しうる関数の判定（トランポリン省略用）
├── support/rc2/       ランタイムライブラリ（libidris2rc2.a）
├── doc/               設計ノート。パスやサブシステムごとに1ファイル
├── tests/             回帰テスト・ベンチマークスイート
└── bootstrap/         rc2 自身がビルドした idris2-rc2-norepl の C コード。セルフホストの種
```

### パイプラインの順序

プログラム全体をコンパイルするとき、`Compiler.RC2.RC2` が各ステージを走らせる順番です。ステージ名から設計ドキュメント（英語版）へ飛べます。モジュールは `Compiler.RC2.Opts` の下にあります。ただし `RC`、`ForeignDivert`、`Emit`、`CC` は `Compiler.RC2` の直下です。多くのステージは、最後の列のディレクティブで止められます（[`rc2/doc/directives.md`](rc2/doc/directives.md)）。「opt-in」と書いたステージは、そのディレクティブを指定したときだけ走ります。インクリメンタルモードでは、最初に上流の CSE（`IncCse`）が走ります。また、プログラム全体を見るステージ（部分木の共通化、読まれない定数フィールドの除去、関数の重複除去）は走りません。

| # | ステージ | モジュール | 内容 | ディレクティブ |
|---|---|---|---|---|
| | **名前付き case tree の上で** | | | |
| 1 | ターゲット | `TargetOs` | `prim__codegen` と `prim__os`（`target-os=dynamic` のときを除く）を定数に畳む（[ディレクティブ](rc2/doc/directives.md)の 9 節） | `target-os=<name>`、`noconstfold` |
| 2 | [Delay CAF](rc2/doc/lazy-memoization.md) | `LazyCaf` | トップレベルの `Delay` をメモ化 CAF にする | |
| 3 | [List divert](rc2/doc/list-divert.md) | `ListDivert` | 上流の 2 パスの末尾再帰リスト関数を、TRMC が 1 つのループにできる素朴な形に置き換える | opt-in `listdivert` / `listfuse` |
| 4 | [静的評価](rc2/doc/static-eval.md) | `StaticEval` | CAF と定数を引数にした呼び出しをコンパイル時に実行し、その値に置き換える（インライン化のあとにもう一度） | CAF: `nocafeval`、呼び出し: opt-in `staticeval` |
| 5 | [インライン化](rc2/doc/inlining.md) | `InlineCExp` | lambda lifting 前のプログラム全体インライン化 | `noinline` |
| 6 | [読まれないフィールド](rc2/doc/dead-fields.md) | `DeadFields` | 呼び出し側が読まない結果のフィールドを作らない関数の複製 | opt-in `deadfields` |
| 7 | [未使用引数](rc2/doc/dead-args.md) | `DeadArgs` | `where` 関数の使われない引数を除く | `nodeadargs` |
| 8 | [arity raising](rc2/doc/world-arity-raising.md) | `ArityRaiseCExp` | world を待つクロージャを返す関数が、world を直接受け取るようにする | `noarityraise` |
| 9 | [宣言された型](rc2/doc/native-type-inference.md) | `StrictNative` | 各関数の引数と結果を、どの native 型で持てるか | `loosenative`、opt-in `strictnative` |
| | **`RCExp` へ** | | | |
| 10 | [lambda lifting と正規化](rc2/doc/lambda-lifting.md) | `RC`（Phase 1）、[`ForeignDivert`](rc2/doc/fastpack-fix.md) | lambda lifting と ANF 化。一部の `%foreign` 宣言を rc2 独自のものに差し替える | |
| | **RC 注釈の前**（`toRCDefs`） | | | |
| 11 | [定数畳み込み](rc2/doc/const-con-fold.md) | `ConstFold`（[クロージャ](rc2/doc/const-closure-fold.md)、[CAF](rc2/doc/const-caf-fold.md)） | プログラム全体で不動点まで定数を畳む | `noconstfold`、`noknowncon` |
| 12 | [case を末尾へ](rc2/doc/constructor-escape-analysis.md) | `PushCon` | `case` を、それが調べる値の末尾へ移す | `nopushcon` |
| 13 | [特殊化](rc2/doc/speculative-closure-specialization.md) | `SpecClosure`（[辞書](rc2/doc/constant-constructor-specialization.md)） | 定数クロージャ・定数辞書の引数ごとに呼び出し先を複製する | `nospecclosure`、`nospecconstcon` |
| 14 | [早期インライン化](rc2/doc/inlining.md) | `LateInline`、`PushApply`、`KnownPartial` | 呼び出し元が 1 つの関数と小さな関数を展開し、畳み直す | `noearlyinline`、`notinyinline`、`nopushapply` |
| 15 | [比較の統合](rc2/doc/native-type-inference.md) | `CmpMerge` | 同じ値どうしの入れ子の比較を 1 つにする | `nocmpmerge` |
| 16 | [遅延値の畳み込み](rc2/doc/lazy-memoization.md) | `LazyFold` | 1 回だけ force される遅延値を呼び出しにする | |
| 17 | [再度の arity raising](rc2/doc/world-arity-raising.md) | `ArityRaise` | インライン化で見えるようになった箇所に 8 をもう一度 | `noarityraise` |
| 18 | [TRMC](rc2/doc/trmc.md) | `Trmc`, `TrmcWrap` | `x :: f xs` 型の再帰を、セルの穴を埋めるループにする。リストが `Either`・`Maybe`・組に入って返る形も扱う | `notrmc`, `notrmcwrap` |
| 19 | [差分リスト](rc2/doc/closure-accumulator.md) | `ClosureCtx` | `c . (y ::)` の差分リストをセルの連鎖として持つ | `noctx` |
| 20 | [CAF のメモ化](rc2/doc/caf-memoization.md) | `RC`（`insertMemoize`） | トップレベルの `unsafePerformIO` CAF を `RMemoize` で包む | |
| 21 | [部分木の共通化](rc2/doc/shared-subtrees.md) | `FunDedup`、`ShareSubtrees` | 関数の中で繰り返される部分木を 1 つの新しい関数にする | `nosharesubtrees` |
| | **RC 注釈とその後** | | | |
| 22 | [RC 注釈](rc2/doc/reuse-analysis.md) | `RC`（Phase 2）、`Reuse`、[`ConAltNative`](rc2/doc/con-alt-native.md) | dup/drop/free の挿入、コンストラクタの再利用、フィールドの native 影変数 | `noconaltnative`、`noreusenested` |
| 23 | [相互ループ](rc2/doc/loop-conversion.md) | `MutualLoop` | 相互末尾再帰の関数を 1 つのループにまとめる | `nomutualloop` |
| 24 | [ループ](rc2/doc/loop-conversion.md) | `Loop` | 自己末尾呼び出しを `goto` にし、ループ不変の引数を除く | `noloop` |
| 25 | [Late inline](rc2/doc/inlining.md) | `LateInline` | 呼び出し元が 1 つの関数を、ループも含めて展開する | `nolateinline` |
| 26 | [適用されたクロージャの畳み込み](rc2/doc/world-arity-raising.md) | `ArityRaise` | 作ってすぐ適用するクロージャを呼び出しにする | `noapplyfold` |
| 27 | [case を末尾へ（RC 後）](rc2/doc/constructor-escape-analysis.md) | `PushCon` | Late inline が作った形に 12 をもう一度 | opt-in `latepushcon` |
| 28 | [Sink](rc2/doc/branch-sinking.md) | `Sink` | `let` を、それを読む唯一の分岐へ移す（そのあと 27 をもう一度） | `nosink` |
| 29 | [二重 ABI](rc2/doc/dual-abi.md) | `DualABI`（[構造体での返却](rc2/doc/struct-return.md)）、[`NullParams`](rc2/doc/null-params.md) | native のワーカー、構造体での返却、world・消去済み引数の NULL 型化 | `nodualabi`、`nostructreturn`、`noboolret`、`nonullparams` など |
| 30 | [再利用の再確認](rc2/doc/reuse-analysis.md) | `Reuse` | DualABI のあとで使われなくなった再利用の申し出を除く | `noreuserecheck` |
| 31 | [転送関数の別名](rc2/doc/fwd-alias.md) | `FwdAlias` | 引数を転送するだけの関数への参照を、転送先に向ける | `nofwdalias` |
| 32 | [デッドコード除去](rc2/doc/dead-code-elim.md) | `DeadCode` | プログラム全体の mark-and-sweep | `nodeadcode` |
| 33 | [押し下げ](rc2/doc/pushdown.md) | `PushDown` | `case` の直前の dup/drop を各分岐へ移して打ち消す | `nopushdown` |
| 34 | dup の統合 | `DupMerge` | 同じ局所変数の複数の `dup` を 1 つにする | `nodupmerge` |
| 35 | [末端の末尾呼び出し](rc2/doc/leaf-tail-calls.md) | `LeafTail` | 末尾呼び出しの循環に入らない末尾呼び出しを、C の直接呼び出しにする | `noleaftail` |
| 36 | [借用する引数](rc2/doc/borrow-params.md) | `BorrowParams` | 引数を読むだけのワーカーは引数を借用で受け取り、中に `dup`/`drop` を持たない | `noborrowparams` |
| 37 | [未使用変数](rc2/doc/dead-vars.md) | `DeadVars` | 使われない束縛変数を消す（そのあと 33 の打ち消しをもう一度） | `nodeadvars` |
| 38 | [読まれない定数フィールド](rc2/doc/dead-fields.md) | `ConstFields` | どの alt も読まない定数コンストラクタのフィールドを除く | `noconstfields` |
| 39 | [関数の重複除去](rc2/doc/fun-dedup.md) | `FunDedup` | 局所変数の番号を除いて同じ関数を 1 つにする | `nofundedup` |
| 40 | [スタック上のコンストラクタ](rc2/doc/stack-con.md) | `StackCon` | 関数の外へ出ないコンストラクタを C のフレームに作る | `nostackcon` |
| | **出力** | | | |
| 41 | C の生成 | `Emit` | `RCExp` から C へ | |
| 42 | C のコンパイルとリンク | `CC` | C コンパイラを走らせる | `nocc` |

### 主要な最適化パス（10の技術的柱）

rc2のパイプライン（`Compiler.RC2.RC2`の`toRCDefs`で組み立て）は、互いに独立してオン・オフできるパスで構成されています。

1. **独立したIRパスとしての参照カウント解析（`RC.idr`）**  
   RefCは、コード生成の途中で参照カウントを追跡します。rc2はこれと違い、C出力の前に所有権解析パス（Perceus / Koka方式）を実行します。`RCExp`には明示的な`RDup`、`RDrop`、`RFree`ノードが挿入されます。後続のパスは所有権を前提に最適化でき、`Emit.idr`は機械的なC出力に専念できます。
2. **native（unboxed）表現の推論（`Types.idr`, `DualABI.idr`）**  
   固定幅数値の中間値についてunboxed表現を推論し、Boxed / nativeの二重呼び出し規約（`DualABI`）で関数境界を越えて共有します。ループ内ではカウンタ変数をアンボックスのまま保ち（`Loop` / `MutualLoop`）、頻繁に読まれるフィールドはnative shadowとしてキャッシュします（`ConAltNative`）。
3. **コンストラクタのその場再利用（`Reuse.idr`）**  
   パターンマッチで値を分解し、直後に同じ形状のコンストラクタを再構築するとき、実行時に一意に所有されていれば（参照カウントが1）、既存のヒープセルを上書きして再利用します。再確保は行いません。
4. **ループ不変式の巻き上げとパラメータ除去（`Loop.idr`）**  
   反復のあいだ変化しないループパラメータは、ループのシグネチャから取り除きます。また、無条件に実行される先頭部分にある不変式は、ループの前へ巻き上げます。
5. **分岐局所への沈め込み（`Sink.idr`）**  
   `let`で束縛された計算が1つの分岐の中だけで使われる場合、その計算をその分岐へ直接沈め込みます。ほかの経路での無駄な計算を避けられます。
6. **プログラム全体のインライン化と定数畳み込み（`InlineCExp.idr`, `LateInline.idr`, `ConstFold.idr`）**  
   呼び出しを含まない小さな関数と、呼び出し箇所が1つだけの呼び出し先を展開します。定数の`ExtPrim`、算術、比較、分岐は畳み込みます。捕捉変数のない名前付きトップレベルクロージャは不変の定数に畳み込まれるため、インターフェース辞書レコードを完全に消去できます（最大4ラウンドの不動点計算）。
7. **クロージャ適用の高速パス（`support/rc2/idris2rc2_rt.c`）**  
   共有クロージャに最後の引数を適用するとき、一時的なクロージャを確保してすぐ破棄することはしません。対象の関数へ直接ディスパッチします。
8. **末尾再帰を超える高度な再帰最適化**  
   コンストラクタ直前の再帰（`x :: f xs`）は、セルのホールを埋めていく反復ループに変換します（Tail Recursion Modulo Constructor、`Trmc.idr`）。差分リストの累積引数（`c . (y ::)`）は、セルの連鎖として保持します（`ClosureCtx.idr`）。
9. **特殊化と呼び出し規約の再構成**  
   定数クロージャやインターフェース辞書を渡して呼ばれる関数は、複製して特殊化します（`SpecClosure.idr`）。そのほか、world引数のarity raising（`ArityRaise.idr`）、`where`関数の未使用引数の削除（`DeadArgs.idr`）、4フィールド以下のコンストラクタをヒープ確保ではなくC構造体の値として返す処理（`DualABI.idr`）を行います。
10. **実行時コストの極小化（即値整数とハイブリッド参照カウント）**  
    62ビットに収まる整数（`Int`, `Int64`, `Bits64`, `Integer`）は、ヒープ確保なしでポインタのワードに直接格納します。参照カウント操作は、第2スレッドが実際に生成されるまで、通常の非アトミック命令のままです。

---

## 上流RefCとの意図的な違い・改善点

rc2は、上流RefCの重大なバグと欠落を修正し、Chez Schemeバックエンドと意味論を揃えています。

### 1. 完全なUnicodeスカラー値に対応したChar

上流RefCは、ランタイム全体で`Char`を1バイトのC `char`に切り詰めるため、ASCII範囲外の文字が壊れます。rc2は、32ビットのUnicodeスカラー値（`0..0x10FFFF`）をそのまま保持します。範囲外の値は安全にNULへ変換します。

例外として、`CFStruct`の`Char`として束縛されたフィールドだけは、1バイトの`char`のままです。ネイティブCライブラリの構造体とバイト単位でレイアウトを一致させるためです。

### 2. コードポイント準拠とNUL終端安全なString

RefCは文字列をバイト単位で処理しますが、rc2は言語仕様どおり、コードポイント単位でインデックス指定、切り出し、長さの計算を行います（不正なバイト列は安全に`U+FFFD`へデコードします）。文字列はUTF-8のバイトバッファとして保持します。文字位置とバイト位置の対応をランタイムが覚えるので、長い文字列を`strIndex`で位置ごとに読んでも、`strUncons`で先頭から読んでも、かかる時間は長さに比例します（`rc2/doc/string-positions.md`）。

また、上流RefCは文字列を単なる`char *`で表すため、最初に現れる埋め込みNUL（`\0`）で切り捨てられます。rc2の`IDRIS2RC2_String`は、ヘッダのパディングに明示的なバイト長（`len`）を持ちます。そのため、埋め込みNULを含むバイト列も、そのまま往復でき、`memcmp`で正確にパターンマッチできます（標準のC FFI境界を`char *`として越えるときは、Cの規則どおりNULで終端されます）。

### 3. 本物のマルチスレッド並行処理（pthread）

上流RefCは、`prim__fork`を`exit(0)`で済ませるスタブにしています。また`System.Concurrency`のプリミティブは、Scheme専用の外部宣言にしています。

rc2は、本物のデタッチされたPOSIXスレッド（`pthread`）を起動します。さらに`%foreign_impl`で、上流の宣言（`Mutex`, `Condition`, `Semaphore`, `Barrier`, `Channel`）を本物のpthreadオブジェクトに対応付けます（`libs/rc2base`の`System.Concurrency.RC2`をimportするだけで使えます）。join可能なスレッドのプリミティブ（`forkJoin`, `join`, `JoinHandle`）も追加しています。`Channel`の非ブロッキング操作は、`Prelude.Maybe`の`Just`コンストラクタがtag=1 / arity=1であることを前提にしています。

### 4. ネイティブC ABIとの直接連携（%export）

上流RefCは`%export`プラグマを完全に無視します。

rc2は、本物のネイティブC ABIラッパーを生成します。引数と戻り値のマーシャリングとアンボックス化の対象は、スカラー型、`Ptr` / `AnyPtr`、`GCPtr`（引数のみ）、GMP `Integer`、文字列、構造体です。素のCプログラムは、Idrisのランタイムヘッダをリンクしなくても、エクスポートされたIdris関数を直接呼び出せます。

### 5. プロセスのライフサイクルとロケール非依存な数値書式化

rc2が生成する`main()`は、ライフサイクルフック`idris2rc2_rtInit()`と`idris2rc2_rtFinish()`を呼び出します。`rtInit`は`setlocale(LC_ALL, "")`を呼ぶので、POSIX正規表現関数はUTF-8環境を正しく解釈します。`rtFinish`は`fflush(NULL)`で標準ストリームをフラッシュします。

`Double <-> String`の変換には、自前の10進変換エンジンを使います。出力は正確で、往復可能な最短の文字列です。書き方はChez Schemeと同じです（8節）。ロケールの小数点記号（`LC_NUMERIC`）にはまったく依存しません。

### 6. 正しい意味論を保証するCAFとLazy / Infのメモ化

上流RefCでは、引数0個のトップレベル定義（CAF）が参照のたびに再評価されていました。たとえば`counter = unsafePerformIO (newIORef 0)`は、アクセスのたびに別々のIORefインスタンスを生成していました。rc2は、定数畳み込みのあとに`RMemoize` IRノードを挿入します。このノードが、結果をアトミックに評価・キャッシュし、すべての参照で共有します。これにより、Chez Schemeと同じ`0 1 2`という期待どおりの出力が得られます。

同様に、上流RefCは`Delay` / `Force`を通常のクロージャに変換していたため、forceのたびに遅延された計算が再実行されていました。rc2は専用の`RDelay`ノードと`RForce`ノードを保持し、最初の評価結果を`idris2rc2_force`でキャッシュします。

### 7. `%foreign`の対象としてのC式（`CExpr:`）
`%foreign "CExpr:abs($1),libc,stdlib.h"`は、宣言を関数名ではなく、C式や定数（`O_CREAT`のようなマクロ）に束縛します。そのため、Cシムは不要です。`$1`, `$2`, ...は引数で、括弧で囲んで置換されます。`Integer`を返す宣言では、`$r`がGMPの出力パラメータになります（`"CExpr:mpz_add($r, $1, $2),libgmp,gmp.h"`）。GMPの関数も、シムなしで束縛できます。

ヘッダのオプションには、`;`で区切って複数のヘッダを指定できます（`fcntl.h;sys/stat.h`。RefCは全体を1つの名前として読みます）。`CExpr:`は、rc2が扱うタグの中で最優先であり、ほかのバックエンドは無視します。詳細は[`rc2/doc/ffi-cexpr.md`](rc2/doc/ffi-cexpr.md)を参照してください。

### 8. 型検査器と一致する数の計算

型検査器は、リテラルの計算をChez Schemeの上で自分で行い、その答えを証明として受け入れます。たとえば`the Integer (cast "1 2") = 0`は`Refl`で証明できます。コンパイルしたプログラムも、同じ答えを出さなければなりません。答えが違うと、実行時には証明が成り立たず、型検査器が「ありえない」と認めた分岐に、全域なプログラムが入ってしまいます。

次の4つでは、上流RefCの答えが型検査器と違います。rc2も以前は違う答えを出していましたが、型検査器に合わせて修正しました。

- **文字列から数への`cast`**：文字列の全体が1つの数でなければ、どの型への変換でも0になります。`cast " 5"`と`cast "12abc"`は0、`cast "3.7"`は`Integer`なら3、`cast "1/2"`は`Double`なら0.5です。RefCはCの変換関数を使うので、読めるところまで読み、答えは型によっても違います。詳細は[`rc2/doc/cast-fold-scope.md`](rc2/doc/cast-fold-scope.md)を参照してください。
- **`Double`から文字列への`cast`と`show`**：読み戻すと同じ数になる最短の桁を、Chezと同じ書き方で出力します。`9999999999.0`の次は`1e10`、`0.001`より小さい数は`1e-4`になり、ほかに`+inf.0`、`-inf.0`、`+nan.0`があります。とても小さい数には`5e-324|1`のように目印が付きます。RefCは小数点以下6桁（`0.000100`）で出力します。この中にはCのコードがそのまま読めないものもあります。それを受け入れた理由は[`KNOWN-BUGS.md`](KNOWN-BUGS.md)にあります。
- **任意の幅のシフト**：値のビットをすべて越える幅では0（負の数の右シフトは-1）になり、負の幅では逆向きにシフトします。RefCは`Integer`の幅の下位64ビットだけを使い、符号を捨てるので、12345を2^64だけ右シフトすると12345になります。詳細は[`rc2/doc/shifts.md`](rc2/doc/shifts.md)を参照してください。答えを型の幅で切るために、型検査器と違いが残る場合も、1つ載せています。
- **とても小さい`Double`のリテラル**（約2.2e-308未満。`5.0e-324`など）：リテラルの値がそのまま保たれます。RefCは、コンパイルできないCか、どんな数にも一致するパターンを生成します。

以前の答えに頼っていたプログラムは、書き換えが必要です。たとえば`" 5"`を5と読むには、先に文字列を`trim`してください。

---

## %cg rc2ディレクティブによるチューニング

rc2は、ソースファイル中の`%cg rc2 <directive>`プラグマと、コマンドラインの`--directive VALUE`フラグを受け付けます。

- **パスの切り替え（A/Bテスト・診断用）**：`--directive noloop`や`--directive noconstfold`のように、最適化の段階を個別に無効にできます。
- **デバッグダンプ**：`dumprcexpr`、`dumpdualabi`、`dumpcc`で、人間が読める表現を出力します。
- **Cコードの直接取り込み**：`extraRuntime=<path>`（Cソースファイルを含む）または`inlineRuntime=<code>`（インラインのCスニペット）で、外部のCコードを直接組み込めます。CFLAGSやLDFLAGSを変更する必要はありません。

全ディレクティブの一覧と設計の背景は、[`rc2/doc/directives.md`](rc2/doc/directives.md)を参照してください。

---

## インクリメンタルコンパイル（--inc rc2）

RefCはインクリメンタルビルドに対応しておらず、コンパイルのたびに全体を再ビルドします。rc2は、上流の`Codegen.incCompileFile` / `incExt`の仕組みを実装しています。

```sh
idris2-rc2 --cg rc2 --inc rc2 -o program Program.idr
```

- 各モジュールは、個別の`.o`オブジェクトファイルに一度だけコンパイルされます。ソースが変わっていなければ、既存のオブジェクトを再利用します。
- `prelude`, `base`, `linear`, `contrib`, `network`の合計272モジュールで、インクリメンタルビルド用のシンボルが欠けていないことを確認済みです。
- **現在の制限**：C構造体のアクセサ（`getField` / `setField` / `Struct`）はプログラム全体のインライン化を必要とするため、現時点では`--inc rc2`と併用できません（リンク時に未定義参照エラーになります。プログラム全体を一括でビルドする場合は影響を受けません）。ビルドを十分に高速化するには、標準ライブラリをあらかじめ一度`--inc rc2`で再ビルドしておく必要があります。詳細は[`rc2/doc/incremental-compile.md`](rc2/doc/incremental-compile.md)を参照してください。

---

## テストと品質保証

### 一括回帰テスト（verify.sh）

```sh
cd rc2/tests
source ../../env.sh
./verify.sh
```

`verify.sh`は、次のテストをまとめて実行します。

1. `idris2-rc2`とランタイムライブラリをビルドします。
2. 上流RefCから移植した回帰テストスイート（`rc2/tests/refc-suite/`）を実行します。
3. 手書きのスモークテスト55個をコンパイルし、保存済みの`.expected`出力と突き合わせます。
4. リーク検出の対象テストを`valgrind --leak-check=full`で実行します。
5. マルチスレッドのテストを、`tsan.sh`経由で**ThreadSanitizer（TSan）**の下で実行します。
6. すべてのスモークテストのIRダンプを`tools/rcexpr-lint`で検査します。

**主なオプション**
- `--skip-build`：コンパイラの再ビルドを省略します。
- `--no-valgrind`：valgrindによる検査を省略して、高速に実行します。
- `--valgrind-all`：すべてのテストをvalgrindの下で実行します。
- `--no-refc-suite` / `--no-tsan`：特定のテストスイートを除外します。
- `--directive VALUE`：コンパイラにディレクティブを渡します（例：`--directive noloop`）。
- `--regen-expected`：スモークテストの期待出力を再生成します。
- 環境変数`TEST_TIMEOUT`（既定値は60秒。valgrind / TSan実行時は10倍）。

### 出力を変えない変更の検証（snapshot.sh, nopass.sh）

コンパイラの出力を完全に保つべきリファクタリングや最適化では、次のスクリプトを使います。

- `snapshot.sh save DIR` / `snapshot.sh diff DIR`：実行間で、生成されたIRダンプとC出力をバイト単位で比較します。
- `nopass.sh`：最適化の段階を1つずつ無効にしてスモークテストを実行し、パス間の隠れた依存関係を明らかにします。

### 性能測定ベンチマーク（bench.sh）

```sh
cd rc2/tests
./bench.sh
```

`rc2/tests/bench/Bench*.idr`を、`idris2-rc2`と上流の`idris2 --cg refc`の両方でコンパイルして時間を測り、実時間での速度向上比を報告します（`--runs N`で反復回数を指定し、`--missing-containers`で外部コンテナのベンチマークを追加します）。結果と測定方法は[`rc2/BENCHMARKS.md`](rc2/BENCHMARKS.md)に記録されています。

### IRリンター単体テスト

```sh
cd tools/rcexpr-lint/tests
./verify.sh
```

---

## 現状とサポート範囲

rc2は、実運用に耐える水準の外部Cコード生成バックエンドとして動作します。

### 検証済み機能

- **メモリ・値表現の最適化**：コンストラクタのその場再利用、native表現の推論と二重呼び出し規約（`DualABI`）、C構造体による値返し、重複した参照カウント操作の統合（`DupMerge`）、即値整数、ハイブリッド参照カウント。
- **制御フロー・最適化パス**：自己末尾呼び出しと相互末尾呼び出しのループ化とループ不変式の巻き上げ、Tail Recursion Modulo Constructor（TRMC）、分岐局所へのlet沈め込み、プログラム全体のインライン化、定数畳み込み、デッドコード除去、クロージャと辞書の特殊化、world引数のarity raising。
- **意味論の修正とビルド機能**：CAFとLazy / Infのアトミックなメモ化、インクリメンタルコンパイル（`--inc rc2`）。
- **標準ライブラリのサポート**：`Data.Buffer`、`System.Clock`、標準の`network`パッケージをネイティブにサポートします。

### 今後の課題とトレードオフ

検討中の課題（末尾委譲呼び出しのネイティブ化、小型オブジェクト用アロケータなど）と、意図的に選んだ設計上のトレードオフの詳細は、[`TODO.md`](TODO.md)に記録しています。設計の背景とバグ修正の経緯は、[`rc2/doc/`](rc2/doc/)にあります。
