xyzzy リリースノート
====================

  * バージョン: (未リリース)
  * リリース日: (未リリース)
  * ホームページ: <https://github.com/kuwa72/xyzzy>


このリリースについて
--------------------

(次のリリースで何が変わるのかを、1〜2 段落で。)


変更
----

### 開発者向け

  * 異なるアーキテクチャの `tools/x build` を並行して走らせたときに
    ビルドが壊れるのを直した (issue #443)。生成ファイル
    (`gen-syms` 等のコードジェネレータの出力と `version.h`) はこれまで
    ソースツリー内の `src/core/gen/` に書かれていたが、このディレクトリは
    全アーキテクチャのビルドで共有される上に、`tools/x` ではコンテナに
    バインドマウントされた同一のツリーである。2 つのビルドが同じファイルを
    シェルのリダイレクト (truncate してから書く) で生成し直す間に、
    もう片方のビルドのコンパイルが途中までしか書かれていないファイルを
    読み、`Fcar was not declared` のようなエラーで不定に失敗していた。
    生成先をビルドツリー側 (`_build/<arch>/gen/`) に移し、アーキテクチャ間で
    生成ファイルを一切共有しないようにした。ジェネレータを動かせない
    aarch64 向けには従来どおり `tools/x arm-prep` が `src/core/gen/` に
    シードをコピーする (生成物はアーキテクチャに依らないテキストで、
    読むだけなので競合しない)。

  * `build` / `wsl-compile` がどの言語でも `make` に倒れていたのを、
    言語モードとプロジェクト認識から意味のある既定値が出るようにした
    (issue #449)。java-mode・python-mode・rust-mode・javascript-mode・
    typescript-mode・lisp-mode は、モード開始時にバッファローカルの
    `*compile-command*` を立てる。値はまずプロジェクトマーカから決める:
    `Cargo.toml` なら `cargo build`、`pom.xml` なら `mvn compile`、
    `package.json` なら `npm run build`、`pyproject.toml` なら
    `python -m pytest`、`Makefile` があれば (他のマーカに優先して)
    `make`。どれも無ければモードごとの単一ファイル向けコマンドに倒れる
    (`rustc <file>`、`javac <file>`、`python -m py_compile <file>`、
    `node --check <file>`、`tsc --noEmit <file>`、
    `xyzzy-batch -q -load <file>`)。Emacs の `compile-command` は一律
    `make -k` でプロジェクトごとの調整はユーザーの仕事だったが、
    マーカは `project.l` がプロジェクトルート検出のために既に持っている
    知識なので、それをそのままビルドコマンドの推定に使う方が
    「開いてすぐビルドが動く」に近い。マーカ検出はプロジェクトルート
    (`.git` 等) の外には出ないので、関係ない親ディレクトリのマーカを
    拾うことはない。モードを持たない言語でも、モードが
    `*compile-command*` を立てなければ `project-default-build-command`
    が同じ検出を起動時に行う (kotlin の gradle プロジェクト等)。
    従来どおり `.xyzzy.d/build.l` が最優先で、ユーザーが
    `*compile-command*` を自分で立てた場合も検出より優先される。
    kotlin・clojure・scheme・ruby・php のようにモード自体が無い言語は
    対象外。

  * CLI エージェントとの cockpit workflow の実測プローブ
    `misc/cockpit-probe.l` と実機ランナー `tools/cockpit-probe-run.sh`
    を追加した。`make-process :terminal t` の spawn/input/output/resize/
    Unicode、ANSI state、agent.l のコンテキスト送信と diff レビュー、
    外部変更検知と `agent-revert-changed` を windows-native と WSL の
    2 コンテキストで 1 チェック 1 行の証跡として採取する。stdio を
    汚染しない detached 起動では `xyzzy-batch` でも ConPTY roundtrip、
    ANSI state、resize、terminal key input、Unicode、agent-send-text が
    windows/WSL 両方で通ることを実測した。runner から stdin/stdout
    を継承する起動では、ConPTY child に非 console handle が残って
    出力が xyzzy の stdout 側へ逃げる比較証跡も残す。製品側の修正はまだ
    入れていない。再現方法と batch/headless で測れる範囲の整理は
    `docs/dev/cockpit-probe.md`。Wine/CI で動くハーネス検査は
    `unittest/cockpit-probe-tests.l` に固定した。

  * 言語開発体験の実測プローブ `misc/dx-probe.l` と実機ランナー
    `tools/dx-probe-run.sh` を追加した。10 言語 (java, kotlin, scheme,
    lisp, clojure, rust, typescript, php, ruby, python) のサンプル
    プロジェクトに対して、モード登録・色付け・ビルドコマンド解決・
    エラージャンプ・LSP 登録・ツールチェーン有無を 1 チェック 1 行の
    構造化出力で採取し、Windows 実機のドライブパスと WSL (UNC) の
    2 コンテキストで実行できる。動いているエディタの実測でなければ
    分からない差 — たとえば clojure のエラー形式がドライブレター付き
    パスでパースできないことや、`etc/TypeScript` に `function` 等の
    基底キーワードが無いこと — は、このプローブが初めて機械的に
    示せた。再現方法は `docs/dev/dx-probe.md`。
    Wine/CI で動く部分は `unittest/dx-probe-tests.l` に固定した。

  * dx-probe の実機 Windows 証跡を修正込みの main で取り直し、
    `call-process` のバッファ捕捉・エラー解析・compile コマンド推定・
    typescript の LSP 登録の改善を windows / wsl 両コンテキストで確認した。
    初回実行時の回避策だったファイル経由捕捉をやめ、probe 自身も
    バッファ捕捉を使うようにした。あわせて `tools/win-xyzzy.sh` は
    `tools/x package` が実際に作る `_dist/<arch>` を staging に使い、
    古い `.lc` / `.wxp` を Windows 側コピーから消すようにした。
    `find_load_path` は `.l` より `.lc` を優先するため、前回実行の
    `.lc` が残っていると修正済みライブラリではなく古いライブラリを
    測ってしまうことがあった。

### 言語モード

  * `typescript-mode` で色付けがほとんど効かなかったのを直した。
    キーワードファイル `etc/TypeScript` には TypeScript 固有のキーワード
    (`interface`・`type`・`enum` など) しか載っておらず、TypeScript の
    コードに不可欠な JavaScript のキーワード (`function`・`const`・
    `return` など) が色付け対象になっていなかった。ファイル先頭の
    `;JavaScript` はキーワードファイル書式ではただのコメントで、
    JavaScript のキーワードを取り込む意図だったものが機能していなかった。
    書式に則った `;@include <JavaScript>` に直し、javascript-mode と
    同等のキーワードに加えて TypeScript 固有のキーワードが色付けされる
    ようにした。

### エージェント連携

  * CLI エージェントが入力待ちになったとき、または出力のまとまった
    ターンを終えたらしいときに、モード行へ `Agent!` を出すようにした。
    端末パーサは BEL と OSC 9 / 99 / 777 の通知シーケンスを数えるよう
    になり、agent バッファはそのカウンタをポーリングする。devin CLI は
    これらの明示通知を出すが、claude code は `preferredNotifChannel` を
    `terminal_bell` に設定した場合だけなので、明示通知だけに依存すると
    何も起きない環境が残る。そのため通知が無い場合は、Enter 相当の入力
    (submit) 後に一定量以上の出力が続き、`*agent-attention-idle-seconds*`
    (既定 5 秒) 止まったときをターン終了候補として扱う。起動時の描画や
    Enter の echo だけで誤爆しないよう、submit を済ませていることと
    出力が `*agent-attention-min-output-bytes*` (既定 64 バイト) 以上
    あることを要件にした。表示は今見ている agent バッファでは出さず、
    ユーザーがキーやマウスで応答し始めた時点で下げる。長時間無出力の
    tool 実行で一度止まって見えても、出力が再開したあとの最後の停止は
    再度検出する。この idle 判定は heuristic なので、無出力のまま
    5 秒を超える tool 実行中にも一度は点灯しうる。
  * `agent-diff` は agent 起動直前の作業ツリーを baseline として撮り、
    現在の作業ツリーとの差だけを出すようにした。起動前からあった
    未コミット変更や untracked ファイルが diff に混ざり、agent が直した
    行なのか元々あった行なのかをユーザーが頭の中で引き算する必要が
    あったためである。baseline は `GIT_INDEX_FILE` を一時ファイルへ向けた
    `git read-tree --empty` / `git add -A` / `git write-tree` で作る。
    これは HEAD・ユーザーの index・stash ref を一切書き換えず、ignore
    されていない untracked ファイルまで含む tree object を object
    database に残すだけなので、進行中の git 状態を壊さない。比較時にも
    同じ方法で現在の tree を撮り、2 つの tree object を diff する。
    diff バッファの `g` では current snapshot を撮り直すので、hunk を
    reverse した結果や agent の追加変更が残らない固定 diff に戻ることは
    ない。`C-u M-x agent-diff` は従来どおり HEAD との diff、git
    リポジトリでない場合や snapshot に失敗した場合は従来の作業ツリー
    diff へ下がる。ignore されるファイルは従来どおり対象外。
  * 同じ basename のプロジェクトを同時に開いたとき、agent バッファ名が
    衝突して別プロジェクトの agent へ接続するのを避けるようにした。
    これまでは `*Agent:<leaf>*` だけを見ていたため、`~/src/a/tool` と
    `~/src/b/tool` のような配置では root の違うプロセスを取り違えた。
    既存バッファが別 root に紐づいている場合だけ `*Agent:tool<2>*` の
    ような suffix を付け、同じ root の既存 agent には従来どおり再接続する。
  * 開いているファイルの外部変更をアイドル時にポーリングするようにした。
    これまではウィンドウへフォーカスが戻ったときとバッファを切り替えた
    ときだけ modtime を調べていたため、xyzzy の中で動かしている CLI
    エージェントがファイルを書き換えても、xyzzy にフォーカスがあり続ける
    限り誰も気付かなかった。未編集のバッファは Emacs の auto-revert-mode
    と同じく黙って読み直し、エディタ内でも編集中のバッファは内容を壊さず
    `DiskConflict` をモード行へ出してメッセージでも知らせる。ポーリングは
    打鍵が止まってから 5 秒ごとにファイルバッファ 1 つにつき stat 1 回だけ
    行う。WSL の UNC パスでは stat が 9P 越しになるので、バッファ数の多い
    環境では `*file-watch-interval*` を 15〜30 秒へ上げる。バッファ単位では
    `file-watch-mode`、あるいは tail-f と同じ
    `verify-visited-file-modtime` の nil で外せる。`agent-revert-changed`
    は同じ判定を手動で 1 周する入口になり、競合したバッファ名を第 2 値と
    メッセージで返す。ファイル削除と、まだ開いていない新規ファイルの検出は
    この仕組みの対象外。

### LSP

  * LSP の 3 つの欠陥を直した (Issue #451、いずれも typescript での
    実地検証で見つかった)。

    - `typescript-mode` に言語サーバーが登録されていなかった。
      `*lsp-default-servers*` は `javascript-mode` だけを
      typescript-language-server に対応付けていたので、`.ts` / `.tsx` を
      開いても「サーバーが設定されていない」と言われていた。
      languageId の対応表には typescript-mode があったので、登録の
      片方だけが抜けていた。
    - サーバーから返る URI の percent-encoding をデコードしていなかった。
      typescript-language-server は `file:///z%3A/...` のように
      ドライブレターのコロンまでエンコードして返すので、デコードしないと
      `[a-zA-Z]:' の判定をすり抜けて Linux パス扱いされ、
      `\\wsl.localhost\...\z%3A\...' という壊れたパスへ化け、
      定義ジャンプが開けなかった。受信側は `%XX' の連なりを UTF-8 として
      デコードし (`%' 単体や不正な並びはそのまま残す)、送信側もスペースや
      非 ASCII を percent-encode するようにした。エンコードを含まない
      素のパスは今までどおり何も変換されない。
    - `lsp-connect' がルートを `default-directory' 固定で決めていたのを、
      `project.l' のルートマーカー (`.git' / `package.json' /
      `Cargo.toml' など) から解決するようにした。カレントディレクトリと
      バッファの位置が違うと、サーバーはプロジェクトの外を rootUri にして
      起動し、シンボル解決も診断も効かなかった。ルートが違えば別
      プロジェクトなので、起動済みクライアントの再利用もコマンドだけで
      なくルートで照合する。

### Git

  * `git-diff` バッファで hunk 単位のレビュー操作ができるようにした。
    `n` / `p` で hunk を移動し、`RET` で hunk のあるソース行へ跳び、
    `r` で現在の hunk だけを working tree に逆適用する。CLI エージェントの
    出力を読むときの主要な操作は「この hunk だけ残す / 戻す」なので、
    ファイル全体や index を対象にする操作より先にこの粒度を用意した。
    逆適用は表示中の diff から 1 hunk だけを切り出し、ファイルヘッダを
    付け直して `git apply --reverse --unidiff-zero` の標準入力へ渡す。
    WSL プロジェクトでは従来どおり WSL 側の git が使われ、成功後は
    diff バッファを同じコマンドで更新する。ファイルを指定した diff の
    pathspec はプロジェクトルートからの相対パスに揃える。Windows/UNC の
    絶対パスは WSL 側の git の pathspec として解釈できないためで、あわせて
    区切りは git が受け付ける `/' に正規化する。diff 出力ではコンパイル
    ログ向けの Linux パス翻訳を止め、本文中に絶対パスらしい文字列を含む
    行や `/dev/null' を patch 素材のまま保つ。切り出した patch は
    BOM 無し UTF-8・LF の一時ファイルに書く。Windows の既定の CRLF 出力で
    書くと `git apply' が CR を行末の空白として扱い、正しい patch を
    拒否することがあるためである。new/deleted file の hunk は逆適用できる。
    binary や mode-only の entry には hunk が無く、rename/copy の entry は
    ファイル名まで戻ってしまうので拒否する。chmod と内容変更が混ざって
    いる entry では、hunk を戻す操作が無関係な chmod まで戻さないように
    mode 行は切り出す patch から外す。regular file と symlink のように
    オブジェクト種別が変わる typechange は chmod と区別して拒否する。
    stage/unstage-hunk は working tree のレビューとは別の index 操作なので
    今回は対象外。あわせて `git-status' で rename 行 (`R old -> new') を
    `old -> new' 全体がパスであるかのように開いていた問題を直し、移動先を
    開くようにした。

### WSL

  * Windows 版パッケージに `xyzzy-wsl` を同梱し、WSL 側で
    `xyzzy-wsl --install` を一度実行すれば `xyzzy` コマンドが
    ユーザー用の bin ディレクトリに入るようにした。VSCode の `code .` と
    同じく WSL のシェルが入口なので、ソースツリーからの手動コピーなしで
    `xyzzy .` へ到達できる必要があった。生成した `xyzzy` は見つけた
    `xyzzycli.exe` の場所を記録するので、ユーザー単位のインストール先や
    ZIP の展開先でも動く。あわせて、配列を使うスクリプトが
    `/bin/sh` (dash) では起動できない問題を避けるため、実行シェルを
    bash と明示した。
  * WSL の UNC プレフィックスを自動検出するようにした。`\\wsl.localhost` は
    Windows 11 にしかなく、Windows 10 では `*wsl-unc-prefix*` に `\\wsl$` を
    手で設定しないと構築される UNC パスがすべて存在しないパスになっていた。
    `*wsl-unc-prefix*` が `nil` (新しい既定) のときは UNC パスの構築時に
    `\\wsl.localhost\<ディストロ>` と `\\wsl$\<ディストロ>` の実在を順に調べ、
    使える方をキャッシュして使う (パース側は両方の形を元々受け付ける)。
    変数を設定していれば従来どおりそれが優先される。
  * WSL コンテキストのバッファがモード行に `[WSL:<ディストロ>]` を出すように
    した。build/git と同じ推論 (`build-wsl-p`) を使うリッチモード行の
    `:wsl` セグメントで、実際に WSL プロジェクトに属するバッファにだけ出る
    (Windows のバッファには何も出ない)。編集中のバッファがどちら側の
    環境か見えないままビルドやシェルを打つとコマンドが意味を持つ側を
    間違えるので、所属をモード行で確認できるようにした。
  * `M-x shell` が WSL プロジェクトのコンテキストでは暗黙に WSL 側のシェルを
    開くようにした。これまでは Windows 側の `*eshell*` が開き、WSL 側を
    使いたいときは `M-x wsl` を使い分ける必要があった。VSCode が WSL フォルダで
    ターミナルを自動的に WSL にするのと同じで、build/git/agent がすでに
    行っている推論 (`wsl-project-p` / `wsl-current-distro`) と同じ層
    (`wsl-implicit-shell-command-line`) でディスパッチする。
    従来の動作が欲しい場合は `*wsl-implicit-shell*` を `nil` にする。

### エラー解析

  * `next-error` が WSL の UNC パスと複数のツールの診断を開けない問題を
    修正した。ファイル名の `/` 正規化が UNC の先頭 `//` まで 1 個に潰し、
    実在する `//wsl.localhost/...` を存在しない `/wsl.localhost/...` へ
    変えていたため、WSL コンテキストではどのエラーにも跳べなかった
    (issue #448)。先頭の 2 個だけを保つようにし、kotlinc の出す
    `file:` URI も開くパスへ戻す。あわせて WSL ログ翻訳が URI の中の
    Linux パスを見落としていたのを修正し、`file://` を残したまま中身を
    UNC へ変える。
  * Maven の `[ERROR] Foo.java:[行,桁]`、kotlinc の
    `e: file:///Foo.kt:行:桁`、PHP の `in file.php on line 行`、
    clojure の `(C:/path/foo.clj:行:桁)` を `next-error` で読めるようにした
    (issue #450)。clojure 形式はファイル名に `:` を許さなかったため、
    Windows ドライブレター入りのパスが必ず読めなかった。桁はこれらの
    形式にもあるが、compilation のエラージャンプは行番号しか保持しない
    既存の構造なので、今回は行へ跳ぶ。
  * flymake の python チェッカ (`python -m pyflakes`) が pyflakes の
    `file.py:行:桁: F401 ...` 形式を読めず、常に診断なしになっていたのを
    修正した (issue #450)。gcc 形式は種別の後にもう 1 つ `:` があることを
    前提にしているので、pyflakes 専用の形式を登録して選ぶ。pyflakes の
    コードは原因を調べるときに必要なので、診断本文から削らない。
  * `grep` / `fgrep` / grep ダイアログ (`scan-files`) のあとに
    `next-error` すると、直前の compile のエラーへ飛んでしまう問題を
    修正した (issue #444)。xyzzy のエラージャンプはグローバルな
    `*error-list*` 1 本で、compile は終了時にリストを構築し直すが、
    grep 系は出力バッファ (`*compilation*` や `*grep*`) を上書きする
    だけでリストを触らなかった。エントリは古いマーカを指し続けるので、
    grep ヒットではなく前のコンパイルエラーが順に表示されていた。
    出力を出し終えた時点で `build-error-list` を呼ぶようにし、
    grep ダイアログは走査開始時点でリストを空にして
    `*error-buffer*` を出力バッファへ向ける (非同期 grep は走査中も
    `next-error` でき、そのときの遅延構築は `*error-buffer*` から
    行うようにした)。Emacs はバッファローカルの compilation 状態で
    grep と compile を分けるが、xyzzy はグローバル 1 本なので
    「新しい出力が出たら張り替える」がこの構造での正しい対応になる。

### プロセス

  * `call-process` の `:output` / `:error` にバッファを渡せるようにした。
    これまではファイル名しか受け付けず、バッファを渡すと黙って無視されて
    子プロセスは xyzzy 自身の標準ハンドルを引き継ぐため、実機 Windows では
    出力がどこにも残らなかった (issue #447。Wine で動くように見えるのは
    コンソールの扱いが違うだけ)。バッファが指定されたときはパイプを作って
    子の出力を読み取りスレッド (Win32) / `select` ループ (POSIX) で回収し、
    プロセス終了後に `*default-process-encoding*` でデコードしてバッファの
    末尾へ挿入する。`wsl.l` がやっていたテンポラリファイル経由の回避策が
    要らなくなる。
  * `make-process` の `:terminal t` で動かす子プロセスに、既定で
    `TERM=xterm-256color` と `COLORTERM=truecolor` を渡すようにした。
    xyzzy の端末エミュレータは xterm 系の 256 色と truecolor のシーケンスを
    解釈するが、親プロセスの `TERM` は xyzzy を包んでいる外側の端末の能力を
    表すもので、エミュレータ内の子にそのまま見せるべき値ではない。シェルや
    CLI エージェントが端末能力を問い合わせて色や alternate screen の使い方を
    決めるので、pty を端末として使う子にはエミュレータ側の能力を広告する。
    `:environ` で同じ名前を指定した場合は利用者の値が優先され、nil で消す
    指定も黙って上書きしない。
  * `:terminal t` の子プロセスが終わったあとも端末画面を残すようにした。
    これまでは端末の格子をプロセスオブジェクトが持っていたため、子の終了で
    プロセスが片付けられると `si:terminal-screen-line` などから最後の画面も
    見えなくなった。CLI エージェントでは終了直前の出力こそ結果の確認に必要
    なので、画面はバッファが持ち、プロセスの寿命と切り離した。POSIX 側では
    終了検知後に残りの出力を一時バッファへ読み捨てていたのも直し、最後の
    出力まで端末 / バッファへ流す。同じバッファで次のプロセスを始めたときは
    古い画面を畳み、終了済みの pty へのキー送出は成功したように見せず
    nil を返す。
  * xyzzy 自身の標準入出力がリダイレクトされているとき、ConPTY の子が
    それを引き継いで端末を迂回するのを防いだ。`xyzzy-batch` をパイプ越しに
    動かした場合などでは、子の本文が xyzzy 側の stdout にそのまま出て、
    端末画面には初期化シーケンスだけが残っていた。子には
    `STARTF_USESTDHANDLES` で空の標準ハンドルを指定し、pseudoconsole 側の
    ハンドルを作らせる。GUI の `xyzzy.exe` では普段リダイレクトが無いので
    見えにくいが、自動化した実機確認では必ずこの形になる。

### Windows

  * `xyzzy.exe` のマニフェストを現行 Windows 向けに更新した。`supportedOS`
    に Vista から Windows 10/11 までの GUID を並べ、DPI 認識は
    `PerMonitorV2`、`longPathAware` を有効にした。`supportedOS` が無いと
    Windows は古いアプリケーション向けの互換動作を選び、DPI 認識も
    システムスケーリングに倒されるため、高 DPI 環境では文字の大きさと
    ピクセル寸法がずれる。`longPathAware` はコアのパスバッファが既に
    1024 ワイド文字あることを根拠に有効化したが、全ての legacy path API を
    `\\?\` 対応へ書き換えたわけではないので、長いパス全体の保証ではなく
    Windows 側の 260 文字制限を外す宣言である。
