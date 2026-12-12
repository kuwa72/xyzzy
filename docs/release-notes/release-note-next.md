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
