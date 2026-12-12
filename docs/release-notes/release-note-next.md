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
