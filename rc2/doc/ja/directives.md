# rc2のディレクティブ機構(`--directive VALUE` / `%cg rc2 <directive>`)

(原文: `doc/directives.md`。内容が乖離した場合は原文を正とする。)

rc2が認識するすべてのディレクティブのリファレンスである。各ディレクティブの働きと存在理由、実際の渡し方を説明する。`doc/reading-the-ir.md`の姉妹編にあたる。そちらは`dumprcexpr`の*出力*形式を詳しく扱う。本書が扱うのは、ディレクティブの仕組みそのものと、その上に作られたすべてのディレクティブである。

## 1. 仕組み

Idris2には、バックエンドに依存しない汎用のソースプラグマ`%cg <codegen> <directive>`がある。このプラグマは、パースされ、推移的なimportをまたいで集約され、TTCに永続化される。同じく汎用で、繰り返し指定できるCLIフラグ`--directive VALUE`もある。どちらも上流の汎用の仕組みであり(`Core.Context.addDirective`/`cgdirectives`と`Idris.Session`のCLIパース)、本書で扱うどのディレクティブも、rc2専用のものを含めて、idris2-srcに変更を加えずに実現できた。

`Compiler.RC2.RC2.compileExpr`は、rc2自身が登録したコードジェネレータ名`Other "rc2"`を使って、`getDirectives (Other "rc2")`で両方の入力元の和集合を冒頭で一度だけ読み込む。結果は1つの`directiveList : List String`に入り、以下のディレクティブはすべて、この`directiveList`に対して検査される。

```idris2
%cg rc2 noloop
%cg rc2 dumprcexpr
%cg rc2 extraRuntime=path/to/helpers.c
```

```sh
idris2-rc2 --cg rc2 --directive noloop --directive dumprcexpr Program.idr -o program
```

本物の上流RefCは、`--directive`/`%cg`をまったく読まない(`idris2-src/src/Compiler/RefC/RefC.idr`に`getDirectives`/`getSession`を呼ぶ箇所はない)。したがって、本書のすべてのディレクティブは、挙動がrc2専用であるか、(`extraRuntime`のように)RefCがたまたま使っていない汎用の仕組みをrc2が利用しているものである。

## 2. パイプライン段階の無効化(`no<stagename>`)

A/Bの回帰切り分けのための機能である。たとえば「この差異やリークは、特定の1つのパスに起因するか」を調べたいとき、`Compiler.RC2.RC2.toRCDefs`を編集して`idris2-rc2`を手作業で再ビルドする必要がなくなる。

各段階は純粋に追加的でオプションである。段階を飛ばしても、*正しい*Cは生成されるはずである。最適化は弱くなり、本物の`idris2 --cg refc`の出力の形と、バイト単位では一致しなくなる場合もある。下流のどの段階も、正しさのためにその段階を必要としてはいない。必要とするのは、その段階が提供する最適化だけである。粒度は意図的に粗い。段階全体のオン/オフの切り替えであり、関数やノード単位の細かい制御ではない。

| ディレクティブ | 無効にするもの |
|---|---|
| `noinline` | `Compiler.RC2.Opts.InlineCExp`のプログラム全体のインライン化(ラムダリフティングの前に走る)。2つの基準が両方とも無効になる。1つは、呼び出しを含まない小さな呼び出し先を、すべての呼び出し箇所でインライン化するもの。もう1つは、ループを含まない呼び出し先を、唯一の呼び出し箇所でインライン化するもの。その後のcase-of-caseの畳み込みも無効になる(`doc/inlining.md`)。 |
| `noinlinecalls` | `Compiler.RC2.Opts.InlineCExp`の基準A'だけを無効にする。名前付き関数の飽和した呼び出しを*含む*小さな本体(6ノード以下で、ラムダ、delay、force、foreign呼び出しを含まず、どの呼び出しの循環にも属さないもの)を、すべての呼び出し箇所に展開する基準である(`doc/inlining.md`の "Criterion A'")。 |
| `noconstfields` | `Compiler.RC2.Opts.ConstFields`。どの`case`の分岐も束縛しない定数コンストラクタのフィールドにあるクロージャと、それが指す関数を残す(`doc/dead-fields.md`の "Constant constructors")。 |
| `nosharesubtrees` | `Compiler.RC2.Opts.ShareSubtrees`。ローカル変数の番号付けを除いて等しい関数の部分木を、各コピーが呼ぶ1つの新しい関数にせず、そのまま残す(`doc/shared-subtrees.md`)。 |
| `nojoinpoints` | `Compiler.RC2.Opts.JoinPoints`。ローカル変数の番号付けを除いて等しい関数の末尾の部分木を、各コピーがジャンプする1つの結合点にせず、そのまま残す(`doc/join-points.md`)。 |
| `noconstfold` | `Compiler.RC2.Opts.ConstFold`のプログラム全体の不動点畳み込み。算術、比較、コンストラクタ、クロージャ、CAFの畳み込みが含まれる。名前付きcase tree上での`prim__codegen`の畳み込みと、`target-os=dynamic`でなければ`prim__os`の畳み込み(第9節)、インライン化の中の`Compiler.RC2.Opts.NamedFold`の畳み込み(`doc/named-fold.md`)も止める。 |
| `noknowncon` | `Compiler.RC2.Opts.ConstFold`の既知コンストラクタの畳み込みだけを無効にする。これは、同じ関数内で構築された、エスケープしないコンストラクタに対する`case`を解決し、構築そのものを消すものである(`doc/constructor-escape-analysis.md`の "Rewrite A")。そのクロージャ版(エスケープしない部分適用に対する、飽和した`apply`を、直接呼び出しに変える)も無効になる。`ConstFold`のそれ以外の部分は、引き続き走る。`noconstfold`が暗黙に含む。`Compiler.RC2.Opts.PushCon`(変更した定義)と`Compiler.RC2.Opts.SpecClosure`(そのクローン)が行う再畳み込みは、この畳み込みを保つ。完了のためにそれを前提としているからである。 |
| `nopushcon` | `Compiler.RC2.Opts.PushCon`。これは、`case`を、スクルーティニーとなる値の各末尾へ押し込み、コンストラクタを構築する各末尾がそれ自身のaltだけに出会って畳み込まれるようにする(`doc/constructor-escape-analysis.md`の "Rewrite B")。押し込みはConstFoldが仕上げることを前提にしているので、`noconstfold`が暗黙に含む。 |
| `nospecclosure` | `Compiler.RC2.Opts.SpecClosure`の、投機的な、採算が見込める場合に限って行うクロージャ引数の特殊化。呼び出し箇所で観測した、クロージャのターゲットごとに関数を複製し、`apply`を直接の`call`に解決する(`doc/speculative-closure-specialization.md`)。 |
| `nospecconstcon` | `Compiler.RC2.Opts.SpecClosure`の、定数コンストラクタ引数の特殊化。呼び出し箇所で観測した、定数辞書ごとに呼び出し先を複製し、分解する`case`を畳み込んで消し、各メソッドの`apply`を直接の`call`に解決する(`doc/constant-constructor-specialization.md`)。同じモジュールにあるが、`nospecclosure`とは別のスイッチである。特殊化の対象とする引数の形が異なるからである。 |
| `noconaltnative` | `Compiler.RC2.Opts.ConAltNative`のネイティブシャドウによるフィールドキャッシュ(`doc/con-alt-native.md`)。 |
| `nomutualloop` | `Compiler.RC2.Opts.MutualLoop`の相互末尾再帰のマージ。 |
| `noloop` | `Compiler.RC2.Opts.Loop`の、自己末尾呼び出しから`goto`への変換と、ネイティブシャドウ/ループ不変式の昇格(`doc/loop-conversion.md`)。 |
| `noearlyinline` | `Compiler.RC2.Opts.LateInline`の、呼び出し元が1つだけの関数のスプライシングのうち、早期に走る実行。SpecConstConの直後、RCアノテーションの前に走り、その後、結果に対してConstFold/PushConで畳み込み直す(`doc/constructor-escape-analysis.md`の "The shapes `LateInline` creates")。CAFは決してスプライスしない。`nolateinline`と`noconstfold`が暗黙に含む。 |
| `notinyinline` | 早期インライン化のうち、ごく小さな呼び出し先の基準だけを無効にする(`doc/inlining.md`の "Criterion C: tiny callees")。2個以下の`RCExp`ノードからなる呼び出し先も、呼び出し元が構築したクロージャを引数に取る8個以下のノードからなる呼び出し先も、すべての呼び出し箇所に展開されなくなる。早期インライン化のラウンドは、いずれかが何かを変える限り(呼び出し箇所が1つの呼び出し先の展開、push、畳み込みは引き続き変える)、`maxEarlyInlineRounds`を上限として繰り返される。`noearlyinline`、`nolateinline`、`noconstfold`が暗黙に含む。 |
| `nopushapply` | `Compiler.RC2.Opts.PushApply`。適用対象が分岐する値であり、その末尾のどれかがクロージャを構築するか遅延値をforceする場合に、`apply`をその各末尾へ移す。こうすると、それぞれが構築されずにその場で適用される(`doc/inlining.md`の "Pushing an apply into the tails")。早期インライン化の一部なので、`noearlyinline`、`nolateinline`、`noconstfold`が暗黙に含む。 |
| `nolateinline` | `Compiler.RC2.Opts.LateInline`の、プログラム全体で呼び出し元が1つだけの関数のインライン化。Loop/MutualLoopの変換の後に走る(`doc/inlining.md`の "Criterion B, revisited")。 |
| `nosink` | `Compiler.RC2.Opts.Sink`の枝ローカルなsinking(`doc/branch-sinking.md`)。 |
| `nocmpmerge` | `Compiler.RC2.Opts.CmpMerge`。同じオペランドに対する2つの入れ子の比較(`<`/`==`、`>`/`==`)で`then`分岐が等しいものを、1つの`<=`/`>=`ノードにまとめる。分岐が等しい比較は取り除く(`doc/native-type-inference.md`の "Merging nested comparisons")。同じことをする`case`の選択肢はデフォルトにまとめ(同じ文書の "Merging the alternatives of a case")、本体が同じ定数`case`の選択肢は1つにする(`1 \| 2 -> body`)。 |
| `nodualabi` | `Compiler.RC2.Opts.DualABI`のワーカー/ラッパの合成と、呼び出し箇所の書き換えの*両方*をまとめて無効にする。書き換えは、合成の段階が作るワーカーの表を必要とするので、両者を分けても意味がない(`doc/dual-abi.md`)。 |
| `noboolret` | `Compiler.RC2.Opts.DualABI`のBool返却(`boolReturnPlan`、`applyBoolReturnTails`)。すべての末尾が`B8`リテラル、ネイティブの`Bits8`の値、またはそのような関数の呼び出しである関数は、ネイティブの`Bits8`を返す(`doc/dual-abi.md`の "Bool return")。 |
| `noboolcase` | 型付き定数のcaseスクルーティニーの規則(`Types.typedConstScrutinees`)。altがすべて`B8`/`Char`/`Int8`...の定数である`RConstCase`が調べるローカルには、`dup`/`drop`を付けない(`doc/native-type-inference.md`の "Typed-constant case scrutinees")。また、DualABIの呼び出し箇所の書き換えは、そのようなローカルを`postDrop`から取り除かなくなる。 |
| `noboolfield` | 型付き定数の規則のフィールド側。`Reuse.resolveReuse`と`ConAltNative.shadowOneField`は、型付き定数の`case`が調べるコンストラクタのフィールドに、参照カウント操作(drop前の`dup`、`dupOnShared`/`dropOnUnique`のエントリ、導出し直した`drop`)を残さなくなる(`doc/native-type-inference.md`の "Always-unboxed constructor fields")。`noboolcase`でも無効になる。 |
| `noapplyfold` | `LateInline`の直後に走る`Compiler.RC2.Opts.ArityRaise.applyFoldApplied`。構築と同時に適用されるクロージャ(それ以外ではdropされるだけのもの)を、呼び出しに変える(`doc/world-arity-raising.md`の "Post-RC fold")。 |
| `nodeadargs` | `Compiler.RC2.Opts.DeadArgs`。唯一の使用が別の死んだパラメータへ渡すことだけであるパラメータと、すべての呼び出しでのその引数を取り除く(`doc/dead-args.md`)。インクリメンタルコンパイルでは常に無効である。 |
| `noarityraise` | `Compiler.RC2.Opts.ArityRaise`。もう1つの引数(world)を待つクロージャを返す関数に、その引数を取るバージョンを作り、クロージャをすぐに適用する呼び出しが、そのバージョンを呼ぶようにする(`doc/world-arity-raising.md`)。 |
| `notrmc` | `Compiler.RC2.Opts.Trmc`。再帰呼び出しがコンストラクタの下にある関数(`x :: f xs`)に、前のセルのホールを埋めてループする、アキュムレータ付きの双子の関数を作る(`doc/trmc.md`)。 |
| `noctx` | `Compiler.RC2.Opts.ClosureCtx`。自己呼び出しのたびに`c . (y ::)`で拡張され、最後に一度だけ適用されるパラメータを、開いたホールを持つセルの連鎖に変える(`doc/closure-accumulator.md`)。 |
| `nodropnullparams` | `Compiler.RC2.Opts.DualABI`の最後の段階。ワーカーの`NULL`型のパラメータ(world、消去された値)を、そのシグネチャと呼び出しに残し、そこに`NULL`を渡す(`doc/null-params.md`の "Out of the worker's signature")。`nodualabi`が暗黙に含む。 |
| `nocafeval` | CAFに対する`Compiler.RC2.Opts.StaticEval`。実行時から何も必要としない値のCAFを、コンパイル時に評価しなくなる(`doc/static-eval.md`)。`noconstfold`が暗黙に含む。`staticeval`を指定すると、これらに関係なく走る(組み合わせは下の`staticeval`の表を参照)。 |
| `nonullparams` | `Compiler.RC2.Opts.NullParams`。すべての呼び出し元がworldまたは消去された値を渡すパラメータ、あるいは`%foreign`のworldの引数位置に届くパラメータには、ワーカー側の`dup`/`drop`を付けず、不透明な`NULL`ポインタとして渡す(`doc/null-params.md`)。`nodualabi`が暗黙に含む。 |
| `nostructreturn` | `Compiler.RC2.Opts.DualABI`の構造体返却(`applyStructReturn`)。すべての末尾が最大8フィールドのコンストラクタで、呼び出し元のどれかが恩恵を受ける関数に、`IDRIS2RC2_Ret1`〜`IDRIS2RC2_Ret8`の構造体を返すワーカーを作る。結果をすぐにswitchする呼び出しは、そのワーカーに到達する(`doc/struct-return.md`)。`nodualabi`が暗黙に含む。 |
| `nomutualstruct` | `MutualLoop`でマージされた関数に対する、`Compiler.RC2.Opts.DualABI`の構造体返却。無効にすると、従来どおり`structReturnPlan`から除外される(`doc/struct-return.md`の "Eligibility")。`nostructreturn`と`nodualabi`が暗黙に含む。 |
| `nodeadcode` | `Compiler.RC2.Opts.DeadCode`による、呼び出し元が1つも残っていない定義の削除(`doc/dead-code-elim.md`)。 |
| `nopushdown` | `Compiler.RC2.Opts.PushDown`。`case`の直前に並ぶ`dup`/`drop`ノードの連なりを各分岐へ移し、`dup`が、その分岐自身の同じローカルの`drop`と出会うようにする(`doc/pushdown.md`)。 |
| `nodupmerge` | `Compiler.RC2.Opts.DupMerge`による、複数の個別の`RDup`ノードを、`extra`の大きい1つの`RDup`にまとめる処理と、`cancelDupDrop`のピープホール最適化。後者は、ある`RDup`のローカル変数を、参照カウントだけの同じ連なりの中の`RDrop`、またはその`dup`の直後にある読み取り専用ノードの`postDrop`が再び解放する場合に、両者を打ち消す。エイリアスの`let x = w; drop [x]`は`drop [w]`になる。 |
| `noleaftail` | `Compiler.RC2.Opts.LeafTail`の直接の末尾呼び出し。既知の関数への末尾呼び出しは、すべて元どおりトランポリン用のクロージャを経由する。`leaf-tail-calls.md`を参照する。 |
| `nofwdalias` | `Compiler.RC2.Opts.FwdAlias`。自分のパラメータを順にそのまま渡して別の関数を呼ぶだけの関数が残り、それを名指すクロージャもすべて残る。`fwd-alias.md`を参照する。 |
| `noconstalias` | `Compiler.RC2.Opts.DeadVars`による、`let x = <constant>`と`x`の`dup`/`drop`の除去(代わりにその定数を直接読む)。`dead-vars.md`の "Constant aliases" を参照する。 |
| `noreusenested` | `Compiler.RC2.Opts.Reuse`による、`let`の*値*(`case`/`let`の木)の中での同名コンストラクタの探索。本体が何も確保を主張していない場合に働く。無効にすると、再利用のパスは従来どおりに動く(`doc/reuse-analysis.md`の "Nested let values")。 |
| `nodropspec` | `Compiler.RC2.Opts.Reuse`による、同名のコンストラクタを作らない選択肢へフィールドがすべて移る scrutinee へのオファー。無効にすると、そのような scrutinee は従来どおり、各フィールドの`dup`とセルの`drop`で分解される(`doc/reuse-analysis.md`の "Unpacking a unique scrutinee")。 |
| `noreuserecheck` | `Compiler.RC2.Opts.Reuse.recheckReuse`。`DualABI`の後に走るパスで、死んだオファー(内側のオファーがそのコンストラクタを確保したため、先頭で解放されたもの)に、`DualABI`の構造体返却が内側の確保を取り除いた場合、確保の権利を与え直す。無効にすると、再利用の結果は`Reuse`が残したままになる(`doc/reuse-analysis.md`の "Re-checking dead offers after DualABI")。 |

この一覧に入りそうで、入らないディレクティブがある。

- **`noreuse`は廃止されており、単に記載が漏れているわけではない。** かつては`Compiler.RC2.Opts.Reuse`を無効にするものだった。しかし無効にすると、ほとんどのスモークテストで確実にヒープが壊れ、根本原因は診断されないままだった。現在`applyReuse`は常に無条件で走る。今日`--directive noreuse`を渡しても、ほかの認識されないディレクティブ文字列と同じく、害のないno-opになる。2026-09-25に、有力な根本原因が見つかった。`Reuse`の`resolveReuse`は、`annotate`が`Reuse`に任せているフィールドの`dup`(`dupOnSurvive`)も挿入する。そのため`Reuse`がないと、スクルーティニーをdropしたあとで読まれるフィールドは、自分自身の参照を持たない。これは、`refc-suite/clock`で、同じ関数の`RMemoize`ケースが欠けていたために生じた解放後使用と同じ現象である(`doc/caf-memoization.md`)。
- **`listdivert`はオプトインの段階である。** `Compiler.RC2.Opts.ListDivert`を*有効にする*。上流の2パスの末尾再帰による`++`/`map`/`filter`/`mapMaybe`を、TRMCが1つのループにする素朴な定義に置き換える(`doc/list-divert.md`)。デフォルトで無効なのは、短いリストしか扱わないプログラムでは得るものがなく、コードが大きくなる(コンパイラ自身の実行ファイルで5.5%)からである。一方、リストを多用するプログラムでは、実行時間の約4分の1が減る。プログラム全体のコンパイルでのみ使える。`verify.sh --directive listdivert`でこれを試せる。
- **`listfuse`はオプトインの段階であり、** `listdivert`も有効にする。`map`/`filter`/`mapMaybe`の呼び出しの連鎖と、そのような呼び出しに`++`が続く形を1つのループにし、そのあいだにリストを作らない。各段階の関数が走る順序は変わる(その中の`unsafePerformIO`や`crash`は純粋なものとして扱われる)。`doc/list-divert.md`の "Fusion" を参照する。
- **`deadfields`はオプトインの段階である。** `Compiler.RC2.Opts.DeadFields`を有効にする。結果をすぐに分解し、一部のフィールドを読まない呼び出しは、それらのフィールドを作らない関数のコピーを呼ぶようになる。上流の`isLTE`のような、`Dec`を返す再帰はループになる。デフォルトで無効なのは、コンパイラとlambda-rogueでは測定できる差が出なかったからである(`doc/dead-fields.md`)。
- **`staticeval`はオプトインの段階である。** `Compiler.RC2.Opts.StaticEval`はデフォルトでCAFを評価する(`nocafeval`)。これを指定すると、自由な局所変数を持たない呼び出し、`let`、`case`も対象になる。それぞれを小さなインタプリタでコンパイル時に実行し、値が小さな定数ならその値に置き換える(`doc/static-eval.md`)。効果を持つものは実行しない。燃料とサイズの上限で、長いループや大きくなる値を止める。デフォルトで無効なのは、コンパイラではコードが0.7%縮むものの、データがそれ以上に増え、実行ファイルが0.2%大きくなるからである。プログラム全体のコンパイルでのみ使える。

  指定したディレクティブごとに`StaticEval`が評価するもの(CAFと呼び出しは別々に切り替わる。`staticeval`はCAFより多くを求めるので、ほかの2つより優先する):

  | ディレクティブ | CAF | 関数の中の呼び出し、`let`、`case` |
  |---|---|---|
  | なし | 評価する | しない |
  | `nocafeval`、または`noconstfold` | しない | しない |
  | `staticeval` | 評価する | 評価する |
  | `staticeval`と`nocafeval`または`noconstfold` | 評価する | 評価する |

  `noconstfold`がCAFを止めるのは、CAFの評価も定数畳み込みだからである。`staticeval`は名指しで求めるものなので、`noconstfold`では止まらない。
- **`loosenative`** は、宣言された型の表と、宣言された型が何も示さないパラメータに既定で適用する全パスの規則(`doc/native-type-inference.md`の "The default: a use on every path")を使わずにビルドする。参照カウントの全パスの規則は残る。型が値に依存する値をコンパイルし間違えるので、この規則のコストを計測するためだけにある。`strictnative`と一緒に指定しても何も起きない。
- **`strictnative`はオプトインの段階である。** 関数の境界をまたいで値をnativeのまま保持する(ワーカーの引数や結果、ループ変数、展開された呼び出し先のパラメータ)のは、宣言された型が表現を示す場合に限る。リフトされたラムダ、rc2が作ったコピー、型変数は示さないので、boxedのままである。常にunboxedのコンストラクタフィールド(`noboolfield`)はこの下では無効になり、コンストラクタのフィールドをnativeのシャドウにするのも、宣言された型が示す範囲に限る。型が値に依存するプログラム向けである(`doc/native-type-inference.md`の "The strict mode")。プログラム全体のコンパイルでのみ使え、インクリメンタルコンパイルでは無視される。`dumpstrict`は、この段階が使う宣言の表を`<output>.strict`に書き出す。
- **`latepushcon`も、もう1つのオプトインの段階である。** `Compiler.RC2.Opts.PushCon`のRC後の押し込み(`applyPushConRC`)を、あとの`LateInline`の実行の直後に*有効にする*。同じ、caseを末尾へ押し込む処理だが、既知の各末尾を、明示的な所有権の移転によって、そのaltに対して畳み込む(`doc/constructor-escape-analysis.md`の "What is left after Early inline, and the RC-aware fold")。デフォルトで無効なのは、idris2-lspでは243個の末尾を畳み込むものの、静的なコンストラクタの数が変わらないからである。実際のワークロードで測定できるように残してある。デフォルトのスイートはこれを実行しないので、この部分に手を入れたあとは`verify.sh --directive latepushcon`を実行すること。無効化のディレクティブと同じリストで渡される(`Stage.idr`の`OptIn`)。
- **`nomain`は、現在も使える本物のディレクティブだが、パイプライン段階の無効化ではない。** `compileExpr`で、独立した素の`Bool`として直接読まれ、`toRCDefs`/`disabled`を通らない。制御するのは、`Compiler.RC2.Emit`の`footer`がCの`main()`を出力するかどうかだけである。このディレクティブが想定する、端から端までのシナリオ(`%export`したプログラムを、独自の`main`を提供する手書きのCドライバにリンクする)は、後述の第5節と`doc/export-support.md`の "Linking as a library" を参照する。生成される`main()`は、ランタイムのライフサイクルフックを呼ぶ場所でもある。したがって、`nomain`のドライバは、`idris2rc2_rtInit()` / `idris2rc2_rtFinish()`を自分で呼ばなければならない(`doc/runtime-lifecycle.md`を参照)。
- **`multithreaded`** は、生成される`main()`が、`idris2rc2_rtInit()`の直後に参照カウントをアトミック操作へ切り替えるようにする。ランタイムから見えない場所でスレッドが始まるプログラム向けである(`doc/hybrid-refcount.md`)。`nomain`のドライバは、代わりに`idris2rc2_enableMultiThreading()`を自分で呼ぶ。

## 3. デバッグダンプのディレクティブ

いずれも`directiveList`を共有する。検査は、`toRCDefs`がすでに結果を生成した*あと*に行われる(第2節の段階の無効化は、`toRCDefs`自身が走る*前*に参照する必要があり、この点が異なる)。

- **`dumprcexpr`**: 無効にされなかったすべてのパイプライン段階を経た最終的な`RCExp`を、`.c`の出力の隣の`.rcexpr`ファイルにダンプする。形式のリファレンスと読み方は`doc/reading-the-ir.md`を参照する。
- **`dumpnamed`**: `lowerProgram`がこれからラムダリフティングする名前付きのcase tree(`NamedDef`。上流の`--dumpcases`の形式で、整数リテラルには`reading-the-ir.md`の "Literal types" と同じ型が付く)を、インライン化、デッド引数の除去、アリティの引き上げの後の状態で、`.named`ファイルにダンプする(プログラム全体のコンパイルでのみ)。`noinline`と組み合わせると、インライン化の前の状態を見られる。
- **`dumpdualabi`**: `Compiler.RC2.Opts.DualABI`のStage 2の適格性解析を、`.dualabi`ファイルにダンプする。仕組みは`dumprcexpr`と同じである。`doc/dual-abi.md`を参照する。1行目には、値で返す資格のある関数の数が出力され、そのような関数の行は、末尾が` ret1`で終わる(`doc/struct-return.md`)。
- **`staticlib`**、**`sharedlib`**: `%export`した関数を、実行ファイルの代わりに`lib<name>.a` / `lib<name>.so`にビルドし、その隣に`<name>.h`(プロトタイプ)と`<name>.link`(リンクフラグ)を書き出す。`nomain`を暗黙に含み、互いに排他である。プログラム全体のコンパイルでのみ使える。`doc/library-output.md`を参照する。
- **`sharedruntime`**: 実行ファイルのリンク、または静的ライブラリの`.link`の出力を、ランタイムのアーカイブではなく`shared/libidris2rc2.so`に対して行う。rc2でビルドした共有ライブラリをプログラムが使うための方法である。`doc/library-output.md`を参照する。
- **`dumppending`**: `Compiler.RC2.Opts.Pending`の`.pending`ファイルを書き出す(プログラム全体のコンパイルでのみ)。非末尾の呼び出し箇所の数と、そのうちトランポリンが不要なものの数を出力し、続いて、保留中のクロージャを決して返さない関数のC名を列挙する。`doc/trampoline-elision.md`を参照する。
- **`dumpcc`**: これから実行するCのコンパイル/リンクコマンドを、そのまま標準出力に出力する。
- **`writecc`**: 同じコマンドを、`.c`の隣の`<name>.cmd`に書き出す(プログラム全体のコンパイルでのみ)。1行に1つで、先頭にキーを付ける。`cwd`(コマンドを実行するディレクトリ。コマンドはファイルをそこからの相対パスで名指すため)、`object`(オブジェクトファイル)、`compile`(Cのソースからそのオブジェクトへ)、`final`(オブジェクトから実行ファイルへ。`staticlib`/`sharedlib`ではライブラリへ)である。`tools/c-split`がこれを読み、`.c`を分割した各パートのMakefileを書く。
- **`nocc`**: `.c`(ライブラリでは`.h`/`.link`、`writecc`では`.cmd`も)を書き出したところで止まり、Cコンパイラを走らせない(プログラム全体のコンパイルでのみ)。`tools/c-split`のMakefileのように、Cを別の方法でコンパイルするビルド向けである。`dumpcc`と併用しても、何も実行されないので何も出力されない。コマンドが必要なら`writecc`で書き出す。
- **`keepforeign`**: すべての`%foreign`宣言のCラッパを書き出す。どの呼び出しからももう名指されていないもの(呼び出しがすべてインライン化されたもの)も含む。これがないと、プログラム全体のビルドではそのようなラッパを書き出さない。ヘッダとライブラリは残す(`doc/dead-code-elim.md`の "Not written, but not pruned")。ラッパの形を読むテストのためのものである。
- **`dumplifts`**: リフトされた定義を、その元となったトップレベル定義、ラムダだったか`Delay`(`LazyReason`つき)だったか、自身のパラメータ数とともに列挙する`.lifts`ファイルを書き出す。`doc/lambda-lifting.md`を参照する。

## 4. コード注入のディレクティブ

2つのディレクティブが、任意のCを、生成される`.c`に直接スプライスする。位置は、`#include`の直後で、生成された定義より前である(`Compiler.RC2.Emit`の`header`)。そのため、注入したコードはrc2自身のランタイム型(`IDRIS2RC2_Value`など)を使え、その後ろの生成された関数本体から呼び出せる。

```idris2
%cg rc2 extraRuntime=path/to/helpers.c
%cg rc2 inlineRuntime=int64_t helper(int64_t x) { return x * 2; };
```

- **`extraRuntime=<path>`** は、ファイル全体を読み込み、その内容をそのまま挿入する。Chezバックエンドが`%cg chez extraRuntime=file.ss`で使っているのと同じ汎用のディレクティブ(および同じ`Compiler.Common.getExtraRuntime`)である。
- **`inlineRuntime=<code>`** は、ファイルの代わりにテキストを直接渡せる、rc2独自の相方である(上流に対応するものはない)。

### 注入されるコードの順序は保証されない

複数の`inlineRuntime`の断片(または複数の`extraRuntime`のファイル)を指定したとき、生成されるファイルの中での並び順は保証されない。並び順は、コンパイラがディレクティブを返す順であり、コンパイラのバージョンによって変わりうる(たとえばディレクティブを集合で保持するコンパイラは、書いた順ではなく、テキストの辞書順で返す)。そのため、ある断片が別の断片に依存してはならない。ある断片で定義した`static`関数、`typedef`、マクロは、それを使う断片よりあとに置かれる可能性がある。ほかのコードに依存するコードは、同じ`inlineRuntime=`の断片、または同じ`extraRuntime=`のファイルにまとめる。

### `inlineRuntime`の2つの落とし穴

どちらもIdris2自身の汎用の`%cg`レキサ/パーサに内在する問題であり、idris2-srcに手を入れなければ直せない。特定のディレクティブの値に固有の問題ではない。複数行にわたる、あるいは波括弧で終わる`%cg`ディレクティブのテキストなら、rc2が定義したものかどうかにかかわらず、同じ目に遭う。

1. **1行に収めなければならない。** 波括弧つきの形式`%cg name { ... }`は、*最初の*リテラルの`}`で止まり、ネストをサポートしない。本物のCの関数本体は`}`を含むので、気付かないうちに途中で切り捨てられる。`inlineRuntime=`の直後に(`{`ではなく)コードを書くと、レキサの、波括弧なしのもう一方のフォールバックに当たる。これは行の残りを、波括弧の対応を見ずにそのまま取り込む。ただし、すべてが1行にある場合に限る。
2. **リテラルの`}`で終わってはならない。** `Idris.Parser`の`stripBraces`は、どの形式のレキサが作ったかにかかわらず、*あらゆる* `%cg`ディレクティブの取り込んだテキストから、末尾の`}`を1つ(と先頭の`{`を1つ)、無条件に取り除く。本物の関数本体の閉じ括弧と、波括弧つきの形式の区切りを、区別できない。Cの関数定義は必ず`}`で終わるので、これが気付かないうちに削られ、壊れたCが、ずっと後のgccの段階で、本当の原因から遠いところで初めて失敗する。関数自身の`}`の後ろに`;`(害のない、空のトップレベルC宣言)を置くと回避できる。その`;`が新しい最後の文字になるからである。1行のスニペットより長いものや、込み入ったものには、`extraRuntime=`と本物のファイルを使う。

### 自然な組み合わせ: 素の`%foreign "C:funcName"`

どちらのディレクティブにも、自然な組み合わせは、*素の* `%foreign "C:funcName"`宣言である。lib/headerフィールドはまったく付けない。生成された1つの翻訳単位の中で、単純にテキストの順序によって、注入したコードを直接呼び出す。別の静的ライブラリをビルドしたり、`IDRIS2_CFLAGS`/`IDRIS2_LDFLAGS`を配線したりする必要は、まったくなくなる。`libs/rc2base`自身のREADMEは、これと対照的である。そのCヘルパーは本物の別個の`.a`にあるので、そのすべてが必要になる。

## 5. 構造体typedefの抑制(`externStruct=<name>`)

`Compiler.RC2.Emit`の構造体収集パス(Part C。`doc/c-struct-support.md`の "Design" 節)は、`%foreign`定義の`Struct "name" [...]`型の引数/戻り値から到達できる、構造体名ごとに1つ、`typedef struct { ... } name;`を出力する。この出力は無条件であり、`name`がインクルードされたシステム/ライブラリのヘッダですでに`typedef`されているかは調べない。プログラム自身のprivateな構造体(`Test24CStructSupport`の`test_point`のようなもの)ではなく、実際のコードが結び付けたい構造体名は、すでにそのように定義されていることが多い。姉妹リポジトリ`idris2-curl`の`doc/version-info-struct.md`に実例がある。libcurlの`curl/curl.h`は、`curl_version_info_data`をすでに`typedef`している。両方のtypedefを同じ翻訳単位にコンパイルすると、`error: conflicting types for 'name'`で失敗する。このエラーを出すのはgccであり、rc2自身ではない。

```idris2
%cg rc2 externStruct=curl_version_info_data
%cg rc2 externStruct=some_other_struct_name
```

繰り返し指定でき、1回の指定につき1つの名前を渡す。名前を指定した構造体は、`header`のtypedef出力の段階でだけ、スキップされる。`StructDefs`(`RStructGet`/`RStructSet`がフィールドを解決する、フィールド名/型の表)は、まったくフィルタされない。したがって、その名前の`Struct`に対する`getField`/`setField`は、まったく通常どおりに動き、ほかの構造体と同じ`((name*)ptr)->field`というC式にコンパイルされる。

**この集合に含まれる名前については、Idris側のフィールドのリストは、純粋に名目上のものになる。** 通常(`externStruct`なし)は、このフィールドのリストが正式なものであり、rc2が生成する構造体の本当のフィールド順とレイアウトを、バイト単位で決める。名前を`externStruct`に指定すると、rc2はその名前のtypedefをまったく出力しなくなる。したがって`((name*)ptr)->field`は、インクルードされたヘッダが実際に提供する定義に対してコンパイルされる。Cコンパイラは、フィールドのオフセットを、*その*定義から解決する。Idrisの宣言の順序からは決して解決しない。そのため、`Struct`宣言のフィールド名と型は、結果のキャストが正しくなるように、本物の外部構造体のフィールドと合っている必要がある(名前が同じで、型が`cTypeOfCFType`の意味でCの型として互換であること)。しかし、宣言のフィールドの*順序*は、正しさには無関係である。本物の構造体のすべてのフィールドを列挙する必要もない。`getField`/`setField`の呼び出し箇所が実際に触る部分集合だけを、都合のよい順に並べればよい。

**タグだけで知られる構造体**(`struct tm`、`struct dirent`。`typedef`がないので、Cのコードでは`struct`キーワードを書く必要がある)も、同じように扱える。両方の場所で、空白を含むCの完全な綴りを使う。

```idris2
%cg rc2 externStruct=struct dirent
Dirent : Type
Dirent = Struct "struct dirent" [("d_ino", Bits64), ("d_name", String)]
```

名前は、生成されるキャスト(`((struct dirent*)ptr)->d_name`)にそのまま使われる。ディレクティブの値は`=`より後ろのすべてなので、空白を引用符で囲む必要はない。ディレクティブがなければ、rc2は`typedef struct { ... } struct dirent;`を出力してしまい、これは構文エラーになる。テストは`Test120CStruct/CgSpacedStructName.idr`である。

**フィールドの型が間違っていても検出されない。** `RStructGet`は、読み取った生のフィールドを、ボックス化する前に`cTypeOfCFType ty`にキャストする。本物のヘッダの余分な修飾子(`const char *ssl_version`を、Idris側では`AnyPtr`と宣言した場合など)で、ビルドが失敗しないようにするためである。同じキャストは、本物の不一致(幅の違い、符号の違い、形そのものの違い)も黙らせる。その結果、バインディングは、実行時に警告なしでゴミを読む。宣言した各型をヘッダと一致させるのは、バインディングを書く人の責任であり、`externStruct`を使うすべてのバインディングについて、レビュー時に確認すること。`Test120CStruct/CgExternStructPtrField.idr`は`const`のケースを検査する。

## 6. ディレクティブの実際の使い方

- `idris2-rc2`のコマンドラインに直接渡す: `--directive VALUE`。繰り返し指定できる(第1節の例を参照)。
- `rc2/tests/verify.sh`の`--directive VALUE`フラグ経由で渡す。繰り返し指定でき、`idris2-rc2`にそのまま転送される。テスト中に回帰を特定の1つのパスに切り分ける標準的な方法である。たとえば`--directive noloop`や`--directive noconstfold`を渡せば、実行のあいだに`toRCDefs`を手で編集して再ビルドする必要がない。

## 7. 動機となったスモークテスト

`rc2/tests/Test121CgRuntime/CgExtraRuntime.idr`(`extraRuntime=`)と`rc2/tests/Test121CgRuntime/CgInlineRuntime.idr`(`inlineRuntime=`)は、第4節のディレクティブの専用の回帰テストである。`rc2/tests/Test120CStruct/CgExternStruct.idr`は、第5節の専用テストである。付属するヘッダのコメントに、このディレクティブが避けるために存在する`conflicting types`の失敗が示されている。3つとも、`verify.sh`の`NO_REFC_DIFF_TESTS`に入っている。本物のRefCは`--directive`/`%cg`をまったく読まないので、食い違う共通のベースライン挙動がなく、`verify.sh`が行える意味のあるRefCとの比較もないからである。

## 8. 時間計測の診断(`timing`)

ほとんどのパスは、すでに自分の実時間を無条件に出力している。`logTime`/`logTimeOver`を、0でない閾値で呼ぶ方式であり、出力するかどうかは、上流の通常の`log`/ログレベルの仕組みで決まる。ここで述べるディレクティブは関係しない。たとえば`Compiler.RC2.RC2.toRCDefs`が、各段階の前後で呼ぶ`logTime 2 "rc2: ..."`を参照する。`Compiler.RC2.Opts.SpecClosure`自身の、パス全体レベルの各ステップの行(収集とグループ化、`rebuildCafTable`、`buildAll`、`redirectAll`)だけが例外である。これらの行は、もともと`O(distinct keys x program size)`の遅さを診断する際に、永続的に無条件で出力されるように残してあった(`log`/ログレベルも、ディレクティブも迂回する)。この遅さを直した経緯は`doc/speculative-closure-specialization.md`に書いてある。その調査はとうに終わっているので、今は`--directive timing`を指定したときだけ出力される(`applySpecClosure`の`maybeLogTimeOver`)。本書のほかのオプトインの診断と同じ扱いである。

```sh
idris2-rc2 --cg rc2 --directive timing Program.idr -o program
```

同じディレクティブは、特殊化のラウンドごとに、各半分(`SpecRound N: closure half` / `const-con half`)の時間と、その各ステップの時間も出力する。ステップは、キーの収集、クローンの構築と畳み込み(`buildAll`、`buildConstAll`)、プログラム全体のリダイレクトである。半分の時間のうち、これらのステップに含まれないのは、受理、テーブルの更新、件数の集計である。各ラウンドは、`SpecRound N`の要約行も1行出力する。内容は、各半分が残したクローンの数、定義の数(とそのうち新しいものの数)、ノードの総数である。

## 9. ターゲットOS(`target-os=<name>`)

`System.Info.os`は`prim__os`である。rc2はデフォルトで、これをコンパイル時に、コンパイラが動いているOSの名前へ畳み込む。生成されるCの先頭には、CコンパイラのターゲットがそのOSであるかを確かめる検査が入る。

```c
#ifndef IDRIS2RC2_OS_IS_LINUX
#error "rc2: prim__os was folded to \"Linux\" (target-os), ..."
#endif
```

したがって、ディレクティブを付け忘れたクロスビルドは、誤った名前のまま動くのではなく、Cコンパイラの段階で止まる。

| 値 | 意味 |
|---|---|
| なし、または`host` | コンパイラのOS。Chezバックエンドは、macOS以外のUnixをすべて`unix`としか言わないので、rc2は`uname -s`に問い合わせる。それが失敗した場合は動的なままにする。 |
| `windows`、`macOS`、`Linux`、`FreeBSD`、`OpenBSD`、`NetBSD`、`Unix`、`Other` | クロスビルド用の、そのOS。大文字と小文字を区別しない。`darwin`、`mingw32`、`cygwin32`も受け付ける。 |
| `dynamic` | 畳み込まない。`prim__os`は`idris2rc2_osString`を読み、その値はCコンパイラが決める(`support/rc2/idris2rc2_ioprims.h`)。検査は出力しない。 |

畳み込みは、プリミティブがどこで宣言されていても、その読み出しをすべて置き換える。`prim__codegen`(常に`"rc2"`)も同様である。名前付きcase treeの上で、`ListDivert`とインライン化より前に走る(`Compiler.RC2.Opts.TargetOs.foldTargetPrims`)。これで`System.Info.os`と`codegen`の本体はリテラルになり、`InlineCExp`がそれを呼び出し側へコピーするので、それらに対する`case`はlambda liftingより前に決まる。`noconstfold`は畳み込みを無効にし、そのときは検査も出力しない。

畳み込んだ値は、そのOSでランタイム自身が返す文字列なので、2つのモードの結果は一致する。これは、コンパイラ自身のChezバックエンドが返す文字列(`unix`、`darwin`)とは異なる。それらの文字列と比較するプログラムは、rc2ではもともと誤っている。

1つのビルドの中で異なる値を指定すること(`%cg`プラグマと`--directive`を併用した場合も含む)と、未知の名前はエラーになる。`noconstfold`は、畳み込みと検査の両方を無効にする。`Test148TargetOs`が各ケースを検査する。

`isWindows`(`os \`elem\` [...]`)は`StaticEval`が評価するCAFであり(doc/static-eval.md)、それや`os`に対する`case`は`NamedFold`が決める(doc/named-fold.md)。選ばれない分岐は、そこだけが呼ぶ`%foreign`と一緒に、lambda liftingより前に消える(doc/dead-code-elim.md の "A `%foreign` in a branch not taken")。したがって、別のOS向けの分岐は、このOSではビルドできないものを呼んでもよい。`Test202DeadTargetBranch`が各`target-os`についてこれを検査する。

## ファイル

- `rc2/src/Compiler/RC2/RC2.idr`: `toRCDefs`の段階の無効化の配線、`compileExpr`の`directiveList`の取得とそこから読まれるすべてのディレクティブ、`getInlineRuntime`、`getExternStructs`。
- `rc2/src/Compiler/RC2/Emit/Util.idr`: `InjectedRuntime`(2つのコード注入のディレクティブが書き込む、`header`スコープの状態)。`ExternStructs`(第5節のもの)。
- `rc2/src/Compiler/RC2/Opts/SpecClosure.idr`: `maybeLogTimeOver`(第8節の`timing`のゲート)。
- `rc2/tests/Test121CgRuntime/`、`rc2/tests/Test120CStruct/`: 動機となったスモークテスト(第7節)。
