# コンストラクタのインプレース再利用解析(`Compiler.RC2.Opts.Reuse`)

(原文: `doc/reuse-analysis.md`。内容が乖離した場合は原文を正とする。)

IRレベルの再利用パスの実装ノートである。後続のセッション(将来の自分を含む)が、設計を一から導き直したり、すでに見つけて直したバグを再発見したりせずに、全体の文脈を取り戻せるように書いている。コミット`92078f8`("Elevate constructor-reuse-in-place analysis to a dedicated IR pass")に対応する。`Compiler/RC2/Opts/Reuse.idr`のファイルレベルのモジュールコメントが正式な要約であり、本書はそこに収まらない「なぜそう設計したか」と「途中で何を間違えたか」を記録する。

## 最適化の内容

コンストラクタ値が、照合されたその場で死ぬ(スクルーティニーの参照カウントがちょうど0になろうとしている)場合を考える。照合した分岐がさらに同名のコンストラクタを新しく構築するなら、死にかけの値のヒープ領域は、`free()`して`malloc()`し直さずに、その場で転用できる。転用できるかどうかは、実行時の`idris2rc2_isUnique(x)`チェック(`refCount == 1`)で決まる。値が実際には共有されていた場合は、通常のdropにフォールバックする。

これはRefC自身の最適化と同じ考え方である。RefCはC出力時に、状態を持つ名前キーのマップを使って再利用を決める。rc2も当初は同じ方式を採っていた(`Emit.idr`で、`Ref EnvTracker`を通して受け渡す`ReuseMap : SortedMap Name String`)。ところが`RCExp.idr`のモジュールコメントは「Emitは純粋に機械的である」と述べており、この実装はそれと矛盾していた。本モジュールはこの矛盾を解消する。`RC.idr`の`annotate`が所有権を決めるのと同じやり方で、専用のパスが再利用を一度だけ計算し、結果をデータとしてIRに直接埋め込む。Emit.idrはそれをCに下ろすだけになる。

## パイプライン上の位置

```
Lifted (Compiler.LambdaLift)
  -> Compiler.RC2.Opts.InlineCExp      (whole-program inlining, before lambda lifting)
  -> Compiler.RC2.RC.normalize    (Phase 1: ANF-style, native type inference)
  -> Compiler.RC2.RC.annotate     (Phase 2: ownership -- RDup/RDrop/RFree)
  -> Compiler.RC2.Opts.Reuse.resolveReuse   (this pass)
  -> Compiler.RC2.Opts.ConAltNative    (native-shadow field caching)
  -> Compiler.RC2.Opts.MutualLoop      (mutual tail recursion -> one merged function)
  -> Compiler.RC2.Opts.Loop            (self-tail-call -> RLoop/RLoopContinue)
  -> Compiler.RC2.Opts.Sink            (branch-local sinking, see doc/branch-sinking.md)
  -> Compiler.RC2.Opts.DualABI         (worker/wrapper synthesis, call-site rewrite)
  -> Compiler.RC2.Emit            (purely mechanical RCExp -> C)
```

このパスは`Compiler.RC2.RC2`の`applyReuse`から呼ばれる。呼び出し位置は`toRCDefs`の中で、`toRCDef`(内部ですでにnormalizeとannotateを行う)の直後である。トップレベル定義(`MkRCFun`/`MkRCError`)ごとに一度だけ実行し、再利用の申し出(offer)が関数の境界をまたぐことはない。`MkRCCon`/`MkRCForeign`には走査すべき本体がないので、そのまま通過させる。

**annotateに組み込まず、その「後」に置く理由**: 再利用の判定には、annotateがすでに計算したRDropのリストが必要である。スクルーティニーがその場で死ぬかどうかは、このリストを見れば分かる。判定をannotateに混ぜると、annotateが済ませた所有権・借用の導出をやり直すことになる。この点は、セッション中にユーザーと相談して決めた設計判断である(正確な議論の経過が必要なら会話履歴を参照すること)。`annotate`に直接組み込む案も検討したが、複雑になるだけで利点がないので退けた。

## IRへの追加(`RCExp.idr`)

- `RCon`の`reuseFrom : Maybe RCLocal`。`Just sc`は、この構築が`sc`の領域を再利用してよいことを表す。Phase 1/2は常に`Nothing`のままにし、値を設定するのはこのパスだけである。
- `RReuseOffer : FC -> (sc : LocalId) -> (dupOnShared : List LocalId) -> (dropOnUnique : List LocalId) -> RCExp -> RCExp`。新しいノードであり、以前の`MkRConAlt.offersReuse : Maybe RCLocal`フラグによる設計を置き換えた。`sc`の一意性を実行時にチェックし、一意であれば`sc`の領域を確保したままにして、同じ形の後続の`RCon`が使えるようにする(`reuseFrom = Just sc`)。一意でなければ、`sc`を通常どおりdropする前に、`dupOnShared`の各要素(`sc`から直接分解して取り出した、単なるポインタのエイリアス)をdupする。どちらの場合も実行は`body`に続く。つまりこのノードは、到達の仕方が2通りある準備ステップであり、`RCmpCase`/`RConCase`のような2本腕の分岐ではない。挿入するのはこのパスの`resolveAlt`だけで、対象は、再利用の資格がある`RConAlt`の本体(の先頭部分)である。資格の判定手順の詳細は後述の「アルゴリズム」を参照する。
- `RReleaseReuse : FC -> LocalId -> RCExp -> RCExp`。これも新しいノードで、このパスだけが挿入する。ある実行経路で結局使われなかった再利用の申し出を解放する。使われない場合とは、兄弟の分岐が先に確保した場合と、その経路から一致する`RCon`に到達できない場合である。`idris2rc2_releaseReuse(loc)`(以前は`idris2rc2_dropReuseConstructor`)に下ろされる。`loc`がNULL(別の場所ですでに解決済み)なら何もせず、そうでなければ実際に解放する。`RReuseOffer`の`body`から到達できる`RCon`のうち、申し出を確保するのはちょうど1つである。ほかのすべての経路には代わりに`RReleaseReuse sc`が置かれるので、確保した領域が行方不明になることはない。

`freeLocalsR`/`countUsesR`は、`RCon`の`reuseFrom`を数えない。理由は`ROp.postDrop`と同じである。`reuseFrom`が指すローカル変数は、それ自身の束縛位置(外側の`RReuseOffer`の`sc`)ですでに数えられており、もう一度数えても冗長なだけで、加算にはならない。一方、`RReuseOffer`自身の`sc`/`dupOnShared`は数える。これらは別のフィールドから導出したものではなく、そのローカル変数の本物の使用だからである。

## 確保変数名の決定的な命名(旧設計に対する最大の単純化)

旧設計の`ReuseMap : SortedMap Name String`は、コンストラクタ名をキーにしていた。そのため、確保した領域を保持するC変数は、対応する`RCon`を出力する時点で名前から引く必要があった。これに伴って状態管理が必要になり、マップの受け渡し、スコープ境界でのスナップショットと復元、`intersectionMap`/`differenceMap`による絞り込みが必要だった。

このパスは、引き当てのための表を完全になくす。確保変数の名前は、スクルーティニー自身のローカルIDだけで決まる純粋関数である(`Emit.idr`の`reuseVarName sc = "reuse_" ++ varName sc`)。申し出るalt、確保する`RCon`、解放する`RReleaseReuse`のすべてが、同じ式で名前を計算する。どの`RCon`がどの申し出を確保するかは、`resolveReuse`がすでに解決し、その対応をデータ(`RCon.reuseFrom = Just sc`)として符号化している。したがって、出力時に再発見すべきものは何も残らない。

もう一つの変化として、申し出の数に「コンストラクタ名ごとに生きた確保は1つ」という制約がなくなった。旧マップは暗黙のうちにこの制約を課していた。新設計では、同じコンストラクタ名を構築する2つのスクルーティニーが、それぞれ独立に確保を持てる。これは意図的な緩和であり、安全だと考えている(各確保は自身の`sc`に結び付いていて、独立に解決される)。旧設計から意図して引き継いだ性質ではない。

## アルゴリズム(`Reuse.idr`)

### `peelDrop` / `rewrapDrop`

`RC.idr`の`branchBody`(Phase 2)が作る`RConAlt`/`RConstAlt`/デフォルト分岐の本体は、どれも、先頭に高々1つの`RDrop`を持つ。この`RDrop`は、その分岐の入口で死んでいるローカル変数をフラットなリストで保持しており、複数の`RDrop`が連なることはない。`peelDrop`はこの不変条件を利用して、本体全体を走査せずに、分岐自身のdropリストを調べたり書き換えたりする。

`Emit.idr`にも同名の`peelDrop`がある。2つのモジュールに同じ名前の関数があり、同じ理由で同じ処理をしている。どちらも`Core`のエフェクトを必要としないので、RCExp.idrの共有解析にはまとめていない。Emit側の`peelDrop`は、このパスの実行後も同じ不変条件が成り立っていることを前提にしている。したがって、ここでの書き換えはこの不変条件を保たなければならない。実際、`rewrapDrop`が生成する`RDrop`ノードは0個か1個だけである。

### `resolveAlt`: altごとの資格判定

altが再利用の資格を持つのは、そのaltのdropリスト(`peelDrop`で取り出したもの)について、次の3条件がすべて成り立つときである。

1. alt自身のスクルーティニー`sc`がリストに含まれている(ここで死ぬ)。
2. erasedな形(NIL/NOTHING/ZERO/UNIT)ではない。これらは実際のヒープオブジェクトを持たないNULLチェックであり、再利用するものがない。
3. (`peelDrop`後の)本体に対する`usedConstructorsR`の結果に、alt自身が照合したコンストラクタ名が含まれている。

資格がある場合の処理は次のとおり。`sc`をフラットなdropリストから取り除く(`sc`の運命は無条件のdropではなく、申し出で決まる)。altの本体を`RReuseOffer sc ...`で包む。`tryConsume`が本体を走査して、申し出を確保する(または解放する)相手を探す。資格のないaltには`RReuseOffer`を付けず、dropリストにも手を付けずに残す。デフォルト分岐も資格を持たない。スクルーティニーの形が分からないからである。

### `tryConsume` / `tryClaim`: 確保する相手の探索

`tryClaim`は、ある1つの位置にある、まだ確保されていない対象名の`RCon`を認識する。`annotate`の`wrapDups`は、新しく構築した`RCon`の周りに`RDup`の連鎖を巻き付けることがあるので、`RDup`に包まれた`RCon`も認識する。これは探索ではなく、その位置だけを調べる一回限りの検査である。

実際の探索は`tryConsume`が行う。`tryConsume`は、順序付けを表すノード(`RLet`、`RDup`、`RDrop`、`RFree`)を前方にたどり、値の位置ごとに`tryClaim`を試す。たとえば`RLet`の`value`は`body`より先に評価されるので、それ自体が構築式かもしれず、検査の対象になる。本物の終端に到達したときは、確保するか、`RReleaseReuse`で包む。終端とは、`RV`、`RAppName`、`RApp`、`RUnderApp`、`ROp`、`RExtPrim`、`RPrimVal`、`RErased`、`RCrash`、および末尾位置にある裸の`RCon`である。関数呼び出しは常に行き止まりとして扱う。これは手続き内に閉じた局所的な解析であり、呼び出し先が何をするかは見えないからである。

探索が**ネストした**`RConCase`/`RConstCase`/`RCmpCase`を通るときは、その内側に対象があるかを調べるだけでは済ませない。ネストしたcaseのaltや分岐のすべてを、それぞれ独立に再帰的に解決する。どの分岐も実行時に選ばれる可能性があるからである。そのため、ネストしたcaseの解決結果が、「まだ探索中」という状態を呼び出し元に返すことはない。そのcaseのすべての分岐が、申し出を確保するか解放するかのどちらかで終わる。この性質により、`tryConsume`は部分的な探索ではなく、全域的な解決になる。呼び出し側が残りのケースを処理する必要はない。

### 処理順序: トップダウンではなくボトムアップ

`resolveReuse`は、外側のalt自身の資格を判定する前に、その本体へ再帰する。したがって、外側のaltの`tryConsume`が走る時点で、ネストした側の機会はすでに、確保するものを確保し終えている。外側の探索が見つけるのは、内側の処理が確保しなかった`RCon`だけである。内側の申し出と競合したり、内側の確保を横取りして二重に確保したりすることはない。この処理順序は意図的な選択であり、「子を先に処理する」以外にalt間の調整機構が要らない理由でもある。

## 出力(`Emit.idr`)

- `emitReuseOffer sc conArgs shouldDrop`は、`idris2rc2_isUnique(sc)`のチェックを出力する。真の分岐では、`sc`の領域を`reuse_<sc>`に回収する。偽の分岐では、`conArgs`のうち生き残るもの(`shouldDrop`に含まれないもの)をdupしてから、`sc`を通常どおりdropする。
- `RCon`の`reuseFrom = Just sc`は、`reuse_<sc>`を直接参照する形に下ろされる。`if (!reuse_<sc>) { reuse_<sc> = newConstructor(...); }`で守られており、確保に失敗していても通常どおり割り当てられる。
- `RReleaseReuse`は`idris2rc2_releaseReuse(reuse_<sc>)`に下ろされる(当初は`idris2rc2_dropReuseConstructor`だった。末尾の補遺を参照)。

### 配線中に見つかった二重解放のバグ

`branchBody`は、`RConCase`/`RConstCase`のaltとデフォルト分岐に共通の下ろし処理である。当初の`branchBody`は、「分解して取り出したフィールドのうち生き残るものをdupし、それらを個別にフラットdropせずに親だけをdropする」というプロトコルを、`RReuseOffer`がある場合、つまり再利用を申し出る経路だけの特別扱いにしていた。これは誤りである。このプロトコルは、再利用が起きるかどうかにかかわらず、スクルーティニーがその場で死ぬ、一致したコンストラクタの**すべての**分岐で必要になる。通常の`idris2rc2_drop`は親のフィールドをすべて再帰的にdropするからである。あるフィールドが、分岐内でこの後も必要なのに、`sc->args[k]`経由のエイリアスにすぎず、独立には参照カウントされていないとする。その場合は、親の領域が再利用されようと普通に解放されようと、この再帰的な破棄の前にdupが必要である。

このバグは、refc-suiteの`wasm32cmp001`/`integers`テストで、実際に`free(): unaligned chunk detected`というクラッシュとして現れた。比較演算子は`Prelude.EqOrd`のインスタンスメソッドを経由し、そのメソッドがコンストラクタをパターンマッチしたあと、フィールドの1つを使い続けるためである。原因は、リファクタリング前のコミットの`Emit.idr`を`git show <pre-refactor commit>:.../Emit.idr`で読み、元の`addReuseConstructor`の正確な挙動を復元して突き止めた。元の実装では、`else`の枝(再利用を申し出ない場合)でも、`dupVars (conArgs \\ shouldDrop)`を無条件に行ってから、呼び出し側のフラットdrop用に`shouldDrop \\ conArgs`を返していた。この挙動を`branchBody`の無条件の動作として復元し、再利用固有の一意性チェックは、`sc`自身に対して、かつ`RReuseOffer`があるときだけ、その上に重ねた。最終的な正しい版は`Emit.idr`の`branchBody`自身のdocコメントを参照すること。

検証は次のとおり行った。refc-suiteの全19テスト、`tests/*.idr`のスモークテスト全7件(本物のRefCの出力とバイト単位で一致)、ベンチマーク全3件。さらに、複数のrefc-suiteテストで`idris2rc2_isUnique`と`idris2rc2_dropReuseConstructor`の両方が実際に呼ばれていることを確認した(このパスが黙って死んでいるわけではない)。

## 既知のエッジケース(後述の`dropOnUnique`補遺で解決済みと確認)

`idris2rc2_dropReuseConstructor`(解放経路)は、通常の`idris2rc2_drop`による破棄とは違い、解放するコンストラクタのフィールドを再帰的にはdropしない。これはこのパスが導入した性質ではなく、ランタイム(`support/rc2/runtime.c`)に元からあるものである。この節を最初に書いた時点では、未検証の潜在的な穴として扱っていた。確保が成立した(`isUnique`が成功した)のに、実際にたどった実行経路ではどの`RCon`もその確保を使わなかった場合、転用したあと放棄された領域のフィールドは、解放呼び出し自身では後始末されないように見えたのである。

**その後2回にわたって再調査し、到達不能だと確認した(未確認のままではない)。** 解析だけを行った最初の調査は、この穴は到達可能だと結論した。しかし再現コードを実際にコンパイルしてvalgrindで調べると、その結論は誤りだった。放棄する分岐で本当に死んでいるフィールドは、`idris2rc2_dropReuseConstructor`に到達するより前に、`RC.idr`自身の通常の分岐ごとの死んだ変数の後始末がすでにdropしている。したがって、ここに再帰的なdropを加えても、二重dropになるだけで何も直らない。

2回目の調査で、構造上の本当の理由が分かった。後述の`dropOnUnique`補遺は、分解したコンストラクタの全フィールドを、ちょうど2つの互いに素な集合(`dupOnShared`/`dropOnUnique`。単純な集合の差で関係付けられる)に振り分ける。気付かれないまま落ちる第三の入れ物は存在しない。さらに、どちらの集合も、確保が成立または解放されるより前に、完全に処理される(dupまたはdropされる)。`idris2rc2_dropReuseConstructor`が走る時点で、すべてのフィールドの所有権はすでに解決済みであり、再帰的にdropすべきものは残っていない。よって`idris2rc2_dropReuseConstructor`に変更は要らない。

## 補遺: `dropOnUnique`(再利用(一意)経路でのフィールドのリーク)

上記を書いたあとで発見し、修正した。`sc`から分解して取り出したものの、分岐本体のどこでも参照されないフィールドがある。読まれず、渡されず、下流でdupを要さないので`dupOnShared`にも入らない。このフィールドは、再利用(一意)経路では、dropする持ち主がいなかった。

`emitReuseOffer`の**真**(一意)の分岐は、`sc`の領域を直接`reuse_<sc>`に回収し、通常の`idris2rc2_drop(sc)`を呼ばない。一方、**偽**(非一意)の分岐は、`conArgs`のうち生き残るものをdupしたあとで`sc`をdropする。参照されないフィールドのdropは、この再帰的な破棄が暗黙のうちに担っていた。一意経路にはその役割を担うものがなく、フィールドの参照カウントは減らされないままだった。dupの取りこぼしにとどまらない、本物のリークである。

修正として、`RReuseOffer`(`RCExp.idr`)に新しいフィールド`dropOnUnique : List RCLocal`を直接追加した。この値は`Reuse.idr`の`resolveAlt`で`dupOnShared`と一緒に計算する。`sc`とその分解済みフィールドを特定する、peelしたdropリストの同じ解析を使い、その補集合を名指しする。補集合とは、本体の後続の使用に現れないために、一意経路でとくに死ぬフィールドである。処理するのは`Emit/Util.idr`の`emitReuseOffer`の一意の分岐だけで、`reuse_<sc>`を確保する直前に、`dropOnUnique`の各要素を通常どおりdropする。非一意の分岐には意図的に手を加えていない。その分岐の既存の無条件な`idris2rc2_drop(sc)`がすべてのフィールドを再帰的にdropしており、同じフィールドをもう一度dropすると、修正ではなく二重解放になるからである。

回帰テストは`rc2/tests/Test36ReuseOfferUniqueLeak.idr`である。ソケットを使わない最小の再現コードで、2つ以上のbindを持つ外側の`do`と、`if`のelse分岐にある独自のbindを持つネストした`do`から成り、まさにこの再利用の形になるように作ってある。リークが`valgrind`で消えたことを見るだけでなく、`--directive dumprcexpr`によるIRのトレースと生成されたCの確認でも裏付けた。

## 補遺: 死んだ申し出は、葉ごとではなく先頭でまとめて解放する

`resolveAlt`の資格の事前フィルタは`contains name (usedConstructorsR inner)`である。これは「同名のコンストラクタが下のどこかに現れる」という意味になる。`tryClaim`が到達できる位置はそれよりずっと少ないので、このフィルタは楽観的である。idris2-lspのビルド全体で計測すると、申し出られたスクルーティニー19,011件のうち、**3,228件(17%)はどの`con ... reuse=`にも確保されない**。

`tryConsume`は、どこかで確保したかどうかを報告するようになった。死んだ申し出で変わるのは、申し出の有無ではなく、解放を置く**場所**である。

- **分岐は残す。** 死んだ申し出を、無条件に自身の「共有」経路へ畳み込む案を試したところ、**計測で性能が悪化した**。`idris2rc2_dropReuseConstructor`はフィールドに再帰せずに殻だけを解放するので、一意経路では、生き残るすべてのフィールドのdup/dropを本当に避けられる。分岐を消すと、分岐1つを節約するために、idris2-lsp自身の`dup`数が95,020から105,619に、`drop`数が84,111から92,077に増えた。この案は再び試さないこと。
- **解放を上に移す。** `tryConsume`は、確保に失敗するすべての葉の経路に`RReleaseReuse`をばらまく。死んだ申し出では、それがすべての経路である。本体を直接包む位置に`RReleaseReuse`を1つ置けば、同じ仕事ができる。殻は、たまたま実行された葉ではなく、すぐにアロケータへ戻る。また`reuseVarName sc`のCローカル変数が本体全体にまたがって生きることもなくなる。

idris2-lspのビルド全体での計測では、`releaseReuse`ノードが**33,117から10,270に**減った(22,847件、69%の削減)。1ノードは、生成されたCの`idris2rc2_dropReuseConstructor`の呼び出し箇所1つに対応する。`reuseOffer`(29,452)と`reuse=`(21,829)はどちらも変わらない。再利用の機会は1つも失っておらず、機会のなかった申し出の後始末が減っただけである。

## ネストしたlet値(`tryConsume`が`RLet`のvalueへ降りる)

動機。最終的なidris2-lspのIRを調べると、再利用の申し出13,031件のうち5,921件が死んでいた(どの経路も殻を確保せず、申し出の後に`releaseReuse`が続く)。そのうち4,384件は、同名のコンストラクタが`let`の*value*の内側にしか存在しなかった。典型的には、`Cons`/`Right`/`Left`を分解した後で、`let r = case x of ... Cons a b => ...  in <use r>`となる形である。`tryClaim`は1つの位置しか見ず、下へ降りないので、これには到達できなかった。本体の探索は`let`を通り過ぎ、何も見つけなかった。

規則。`tryConsume`の`RLet`の節では、次の順に処理する。

1. valueに対して`tryClaim`を行う(変更なし)。
2. 本体に対して`tryConsume`を行う(変更なし)。どこかで確保すれば、それが結果になる。従来と同じである。
3. 本体のどこでも確保しない場合に限り(かつ`noreusenested`が指定されていないとき)、valueに対して*完全な*`tryConsume`を行う。どこかの経路で確保すれば、結果は`RLet var rep value' body`になり、本体は元のまま手を付けない。手順2で得た、本体のすべてを解放に書き換えた結果は捨てる。

手順3が動くのは、手順1と2が何も見つけなかった場合だけである。そのため、現在確保されているものが動くことはない。実際に再利用される数は増えるだけで、スイッチを指定すれば、出力は従来の挙動とバイト単位で同一になる(idris2-lspのダンプで確認した。ディレクティブのヘッダ以外は同一である)。

安全性の論拠(変更の前に決着をつけた4つの問い)。

1. *どの経路でもちょうど1回。* `tryConsume`は全域的である。valueの木の葉(入れ子の`case`、`let`、`dup`/`drop`/`free`を通った先)は、すべて`con ... reuse= sc`であるか、`releaseReuse sc`で包まれている。葉は経路を終わらせるので、1つの経路で確保するのは高々1回である。`reuse_<sc>`は、確保によってクリアされない(`emitRC (RCon ..)`は読むだけである)。したがって、同じ経路で確保の後に解放を置くと、生きているセルを解放してしまう。手順3が本体に手を付けないのは、このためである。valueが解決された後は、それに続くどのノードも`sc`に言及してはならない。`con`を含む2つの分岐は、それぞれ自分の分岐の中でだけ確保する(1つの経路が通る分岐は1つである)。リークlintのreuse-token合流検査(「reuse token live on one side only」)と、「reuse without offer」/「releaseReuse without offer」の検査が、これをidris2-lsp全体のIRで確かめている(異常は0件)。
2. *保持。*値を評価している間、殻は保持される。このとき、フィールドはすでに取り出されている。解放は、確保しない最初の葉で起きる。つまり、従来の本体末尾での解放より*早い*。コストは、アクティブなフレームごとに、ポインタ1つ分のCローカル変数と、まだ解放されていないセルが高々1つである。このセルは、再利用しなければ、プログラムが解放して確保し直していたものである。セルの数が、最適化しないプログラムで生きていたセルの数を超えることはない。殻を保持したまま非末尾呼び出しをまたぐフレームは、本体の`let x = call in Con ..`ですでに存在する現状どおりなので、呼び出しの有無やサイズの上限は課さない。let値の内側での1,000,000段の再帰で計測したところ、ピークRSSは112 MBから128 MB(+14%、フレームごとにポインタ1つ分の増加)になり、失敗はなかった。
3. *ほかのパスや構文との相互作用。* `RDelay`が持つのは、サンク名と捕捉変数だけである(サンクの本体は、別にリフトされた定義である)。`RMemoize`が包むのは、CAFの本体全体だけである。したがって、どちらも降りていくvalueの内側には現れない。それ以外のノードは終端の節に入り、解放が付く。let値は末尾位置にならない。そのため、後で動く`Loop`/`MutualLoop`が、その内側でcontinueを見ることはなく、殻が反復をまたいで生き残ることもない(すべての葉が解決される)。`Sink`が動かすのは、裸の`op`/`con`/呼び出しの`let`だけで、case値の`let`は動かさない。`DualABI`の、末尾の`con ... reuse=`をretpackへ書き換える処理には、影響がない。let値の内側の確保は末尾ではないからである。後続のパスは、let値の中のcase分岐にある`reuse=`と`releaseReuse`を、すでに扱える(内側の申し出が、現在それを生成している)。
4. *スレッド。*変更なし。`isUnique`の後、殻は単独で所有される。

スイッチは`--directive noreusenested`である(`directives.md`を参照)。

idris2-lsp(17,549個の定義)で、スイッチの有無を比べて計測した。

| | `noreusenested` | 既定 |
| --- | ---: | ---: |
| `reuseOffer` | 13,031 | 13,030 |
| `con ... reuse=` | 7,811 | 12,189 |
| `releaseReuse` | 9,250 | 10,103 |
| 死んだ申し出(申し出の直後にその解放が続くもの) | 5,474 | 1,757 |
| `dupOnShared`/`dropOnUnique`の要素数 | 31,387 / 1,517 | 31,385 / 1,517 |
| `dup`/`drop`の行数 | 74,638 / 64,804 | 74,639 / 64,803 |
| IRの行数 | 658,449 | 659,301 |
| rcexpr-lintの異常 | 0 | 0 |

コンパイル時間は誤差の範囲である(227秒と222秒。ビルド2つを並行して実行)。ホットループがlet束縛の3分岐`case`の中で結果を構築するマイクロベンチマーク(要素数100のリスト、200,000ラウンド)の実行時間は、1.20秒から0.48秒(-60%)になった。シングルスレッドで、交互に5回実行した。

対象外のものがある。一部だけ確保する本体で、確保の位置より後にしか存在しない`con`がある。手順2が手順3に優先するので、valueのほうがより多くの経路で確保できる場合でも、こうなる。同名のコンストラクタがすべて内側の申し出に確保された274件の申し出も対象外である(ボトムアップの順序による)。`DualABI`が、殻を解放した後でretpackに変える末尾の`con ... reuse=`も対象外である(クラスA)。

## DualABIの後に死んだ申し出を再検査する

動機。最終的なidris2-lspのIR(申し出13,030件、うち2,298件が死んでいる)を調べると、死んだ申し出のうち359件が、確保されていない同名の普通の`con`の隣にあった。そのうち332件は、同じ経緯をたどっていた。

1. `Reuse`の時点では、内側のaltの申し出が、同名の`con`をボトムアップで確保した。このaltのスクルーティニーは、呼び出しの結果である(`let v = call ...; case v of Right ...`)。一方、パラメータの`Right`セルに対する外側の申し出は、確保するものが何も見つからず、先頭でまとめて行う`releaseReuse`で解決された(`resolveAlt`の死んだ申し出の分岐)。
2. その後、`DualABI`の構造体の戻り値(`structRC`、`doc/struct-return.md`)が、その呼び出しを`callRep ... -> Ret1`に変えた。内側の申し出のスクルーティニーは、セルを持たない`Ret`構造体になった。そこで内側の申し出は、`dropOnUnique`のリストを対象とする普通の`drop`に変わった。同時に、`con`の`reuse=`がクリアされ、内側の`releaseReuse`が削除された。外側の殻はすでに解放されていたので、この`con`は普通の確保になった。

`Reuse`の後に`LateInline`が展開するループでも、同じ結果になる死んだ申し出がさらに27件あった。また、`Reuse`が動いた時点ではコンストラクタがまだ存在しなかった箇所が、最大69件ある。これらは対象外である(後述)。

規則。`Reuse.recheckReuse`は、`DualABI`の直後(`Dead code`、`PushDown`、`DupMerge`、`DeadVars`の前)に動く。すべての本体をボトムアップに走査し、環境として、囲んでいる各`case`のスクルーティニーを、そのaltのコンストラクタ名に対応付けて持つ。`resolveAlt`が死んだ申し出に対して作る形、つまり`reuseOffer sc ...; releaseReuse sc; inner`(`sc`は囲むaltのスクルーティニー)の申し出を見つけたときは、`inner`に通常の`tryConsume`を行う(`nested`フラグは同じ)。どこかの経路で確保できれば、その結果で、先頭にあった解放を置き換える。確保できなければ、申し出はそのままにする。解放が申し出の本体の最初のノードでないものと、スクルーティニーが構造体のもの(そのような申し出は`structRC`の後には存在しない)には、手を付けない。

`structRC`が確保を外側の申し出に渡すのではなく、再実行する理由。`structRC`が見るのは一度に1つのaltだけである。外側に申し出があるか、その殻は何か、別の申し出が同じ`con`を欲しがっていないかを、知ることができない。また、自分のaltの外にあるノードの解放を取り消さなければならなくなる。再実行は`tryConsume`を変更せずに使うので、「経路ごとにちょうど1回」の規律は、すでに証明済みのものになる。この方法なら、確保を取り除くほかの後続パスの場合も扱える(`DualABI`より前の`LateInline`は、ループを`RLoop`のまま残す。`tryConsume`は`RLoop`を葉として扱い、その手前で解放する)。

安全性の論拠。

1. *普通のヒープ上の`con`だけで、フィールドは変わらない。* `tryClaim`が一致させるのは、申し出のコンストラクタ名の`RCon`で、`reuse=`が未設定のものだけである。`DualABI`の後では、構造体を返す関数の末尾の`con`は、すでに`RRetPack`(`RCon`ではない)になっている。`callRep`とnative-shadowのノードは、解放が付く葉である。同名の`RCon`は、殻と同じ項数、同じレイアウトを持つ。申し出の`dupOnShared`/`dropOnUnique`は、altの分解済みフィールドと、peelしたdropから計算されたものである。確保しても、どのフィールドが生き残り、どれが死ぬかは変わらない。確保した殻と解放した殻は、一意の経路でも共有の経路でも、まったく同じフィールドを消費する(`emitReuseOffer`は、後続に依存しない)。書き換えはこれらのリストに手を付けておらず、このパスも付けない。idris2-lspでの`dupOnShared`/`dropOnUnique`の要素数は同一であり(31,385 / 1,517)、`dup`/`drop`の行にも違いはない。
2. *保持。*殻は、先に解放されるのではなく、内側の`callRep`をまたいで保持される。これは、「ネストしたlet値」の「保持(2)」がすでに受け入れている状況である(アクティブなフレームごとに、Cローカル変数1つと未解放のセル1つ。このセルは、そうでなければ解放されて確保し直される)。
3. *ちょうど1回。* `tryConsume`は全域的である(すべての葉が確保するか解放する。確保は経路を終わらせる。確保の後に殻を名指すものはない)。確保した場合は、先頭にあった解放を捨てる。入力には`sc`への言及がほかにない(すぐに解放されていた)。`inner`にネストした申し出は先に処理されているので、まだ確保できる内側の申し出は、自分の`con`を保つ。
4. *後続のパス。*このステージは、`Dead code`、`PushDown`、`DupMerge`、`DeadVars`の前にある。これらは`reuse=`/`releaseReuse`をすでに扱える(`Reuse`が確保した場合と同じケースである)。`Sink`と`Loop`/`MutualLoop`/`ConAltNative`は、このステージより前に動く。このパスは`RLoop`(葉)に入らないので、確保が反復をまたぐことはない。
5. *Lint。* `rcexpr-lint`(reuse-tokenの合流検査を含む)は、idris2-lspのIRで異常0件を報告した。

スイッチは`--directive noreuserecheck`である(`directives.md`を参照)。指定すると、出力は従来の挙動と同一になる(idris2-lspのダンプで、ディレクティブのヘッダ以外は同一である)。パスを有効にしたとき、そのダンプで変わる行は、`con ... reuse=`のトークンと`releaseReuse`ノードだけである。

idris2-lsp(17,549個の定義)で、スイッチの有無を比べて計測した。

| | `noreuserecheck` | 既定 |
| --- | ---: | ---: |
| `reuseOffer` | 13,030 | 13,030 |
| `con ... reuse=` | 12,189 | 12,513 |
| `releaseReuse`(静的。確保しない葉ごとに1つ) | 10,103 | 10,739 |
| 死んだ申し出(どの経路も確保しない) | 2,298 | 2,073 |
| 確保されていない同名の`con`の隣にある死んだ申し出 | 359 | 73 |
| 普通の`con`の行 | 41,843 | 41,519 |
| `dupOnShared`/`dropOnUnique`の要素数 | 31,385 / 1,517 | 31,385 / 1,517 |
| `dup`/`drop`の行数 | 74,639 / 64,803 | 74,639 / 64,803 |
| IRの行数 | 659,301 | 659,937 |
| rcexpr-lintの異常 | 0 | 0 |

コンパイル時間は誤差の範囲である(ビルド全体で76秒と75秒。2つを並行して実行)。残った73件は、すべて`RLoop`の下にある(入らない)。実行時間は、内側の構造体を返す呼び出しから`Either`を作り直し、それを同名の親に対するcaseの中で行うマイクロベンチマークで計測した(`chain (chain acc)`、30,000,000ラウンド、シングルスレッド、交互に5回)。2.03秒から1.58秒(-22%)になり、出力は同じだった。

## ファイル

- `rc2/src/Compiler/RC2/Opts/Reuse.idr`: パス本体(新規モジュール)。
- `rc2/src/Compiler/RC2/RCExp.idr`: `RCon.reuseFrom`、`RReleaseReuse`、`RReuseOffer.dropOnUnique`(上記の`dropOnUnique`補遺を参照)。
- `rc2/src/Compiler/RC2/RC.idr`: Phase 1/2は、新しいフィールドを必要に応じて`Nothing`/`[]`にしておくだけである。所有権のロジックには変更がない。
- `rc2/src/Compiler/RC2/Emit.idr`: `reuseVarName`、`emitReuseOffer`、`branchBody`(後から追加したRUnderApp/RAppNameのクロージャ構築の特別扱い(コミット`22ade30`)は再利用とは無関係で、たまたま同じ関数にあるだけである)。
- `rc2/src/Compiler/RC2/RC2.idr`: `applyReuse`、パイプラインへの組み込み。

## 検証手順(今後の変更後に繰り返すためのもの)

1. ビルドと回帰ベースライン: `CLAUDE.md`の「Build & test」節を参照する(`idris2 --build rc2.ipkg`のあと`tests/refc-suite/run.sh`。期待値は19/19)。とくに`reuse`/`refc001`〜`refc003`(この最適化を直接実行する)と、`Prelude.EqOrd`やパターンの多いコード(比較演算、`basicpatternmatch`)に注意する。上述の二重解放が実際に現れたのはそこだったからである。
2. `tests/refc-suite/*/build/exec/`以下の生成`.c`を`idris2rc2_isUnique`と`idris2rc2_dropReuseConstructor`でgrepし、最適化が実際に働いていること(確保経路と解放経路の両方)を確認する。黙って一度も発動していない状態になっていないかを調べる。
3. `tests/*.idr`のスモークテスト一式(`Test111Basics/Basics.idr`から`Test168NumericEdge/CastMatrix`まで)を、本物の`idris2 --cg refc`の出力とdiffする。`Test168NumericEdge/CastMatrix`だけは、nixpkgsのRefCランタイムの無関係なバグのためにRefCとの比較ができないので、保存済みの`.expected`ファイルと比較する(詳細はそのモジュールコメントを参照)。

## 補遺: `releaseReuse`は殻を直接解放する

`RReleaseReuse`は、以前は`idris2rc2_dropReuseConstructor`に下ろされていた。この関数は、`free`の前に`idris2rc2_rc_release`(プログラムがマルチスレッドになった後はアトミックな`fetch_sub`)を通っていた。現在は、`idris2rc2_rt.h`の`static inline idris2rc2_releaseReuse`に下ろされる。これは単に`free(c)`である(`free(NULL)`は何もしないと定義されているので、ありふれた共有経路では、呼び出しも分岐も払わない)。従来の、関数として外に出ていた`idris2rc2_dropReuseConstructor`のシンボルは削除した(コンパイラは開発中であり、生成されるCのバイナリ互換は保たない)。

これが健全である理由は次のとおり。

- NULLでない`reuse_<sc>`が代入されるのは、`emitReuseOffer`の成功の分岐だけである。つまり、`idris2rc2_isUnique(sc)`が成り立った、参照カウントがちょうど1の場合である。不死の/静的な値(`IDRIS2RC2_REFCOUNT_MAX`)と、アンボックスの値は、一意になることがない。そのため、殻になることもない。
- スレッド化モードでは、`isUnique`はカウントをacquireロードで読む。これは、ほかのすべてのスレッドのreleaseデクリメントと対になる。1が見えたなら、ほかのすべての所有者が参照を手放しており、その値を再びdupできるものもない。したがって、このスレッドが単独で所有している。ほかのスレッドがそのセルに到達することはなく、その死を公開するためのRMWも要らない。
- 殻のフィールドには、意図的に触れない。申し出がすでにフィールドを取り出しており(生き残るものは`dupOnShared`/`dropOnUnique`が処理する)、再帰的な破棄は必要ない。従来の経路も再帰しなかった。
- 殻はセルである。`idris2rc2_cellAlloc`に対応する解放である`idris2rc2_cellFree`(`memory.h`)で解放する。そのため、セル用のアロケータがあっても、ここに変更は要らない(`small-object-allocator.md`)。
- `-DIDRIS2RC2_DEBUG`を付けると、このヘルパーは`rc == 1`の検証(VERIFY)も行う。

計測は、cons altがすべての要素で申し出と`releaseReuse`を発火させる、要素数100のリストを200000回走査するループで行った(交互に5回)。シングルスレッドでは約802 msから約778 ms(-3%)になった。先に`idris2rc2_enableMultiThreading`を呼んだ場合は、約905 msから約774 ms(-14%)になった。

- idris2-lspでの計測では、すべての`RLet`と分岐のアームで行う`freeLocalsR body`が、「RC annotate + Reuse + ConAltNative」の段階の3.25秒のうち2.7秒を占めていた。所有権の判断で、所有している少数の対象について`RCExp.mentionedLocals`に問い合わせるようにしているのは、このためである。
