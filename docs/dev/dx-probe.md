dx-probe — 言語開発体験の実測プローブ
=====================================

xyzzy が 10 言語 (java, kotlin, scheme, lisp, clojure, rust, typescript,
php, ruby, python) で実際に何をできるかを、**実機の Windows 上で**機械的に
検証する仕組み。静的なコード調査ではなく、動いているエディタにサンプル
プロジェクトを開かせて結果を採る。

構造
----

    misc/dx-probe.l            プローブ本体。xyzzy-batch に -load させる。
    misc/dx-probe/samples/     言語ごとの最小サンプルプロジェクト。
                               1 ファイルに 1 つ意図的なエラーが入っている。
                               .xyzzy.d/build.l にそのエコシステムの
                               ビルドコマンドが書いてある。
    misc/dx-probe/fixtures/    実コンパイラの出力形式のフィクスチャ。
                               @FILE@ がソースの絶対パスに置き換わる。
    misc/dx-probe/evidence/    実行結果 (DXPROBE 行だけを抜いた .txt と
                               フルログの .log)。diff して変化を見る。
    tools/dx-probe-run.sh      Windows 実機ランナー (2 コンテキスト)。
    unittest/dx-probe-tests.l  ハーネスロジックのテスト (Wine/CI で動く側)。

検査する capability (1 言語 8 行)
---------------------------------

    mode              auto-mode-alist とモード関数の存在
    syntax            色付けの仕組み (keyword-hash-table / regexp-keyword-list)
                      がサンプル中のキーワードに実際に食いつくか。
                      core と同じ gethash / scan-buffer でなぞる。
    build             project-default-build-command が正しいエコシステムの
                      コマンドに解決されるか (evidence に出処: build.l 等)
    build-out-of-box  設定なしでモードだけが *compile-command* を立てるか
    error-jump        コンパイラ出力を errors.l のパーサに通し、
                      first-error/next-error の着地点が正しい行か
    lsp-registration  *lsp-default-servers* にモードの登録があるか
    toolchain         コンパイラがコンテキストのシェルから見えるか
    lsp-server        LSP サーバのバイナリがコンテキストから見えるか

出力は 1 チェック 1 行:

    DXPROBE|lang=java|cap=error-jump|ctx=windows|status=pass|evidence="..."

status は pass / fail / skip。fail は「xyzzy ができないこと」であって
プローブの異常ではない — それがマトリクスのデータそのもの。

再現方法
----

### Windows 実機 (WSL2 + interop が必要)

    tools/x package x86_64        # ビルドとパッケージが無ければ
    tools/dx-probe-run.sh         # windows と wsl の両コンテキスト

windows コンテキスト: サンプルを Windows ドライブパス
(%USERPROFILE%\xyzzy-verify 以下) に置き、そこで動く。
wsl コンテキスト: サンプルを WSL のファイルシステム
($HOME/dx-probe-samples) に置き、**Windows 上の xyzzy** が
//wsl.localhost/<distro>/... の UNC パスで開く。toolchain の判定は
wsl.exe 経由で Linux 側を見に行く — javac 等が Windows には無く WSL に
だけある非対称がそのまま出る。

結果は misc/dx-probe/evidence/<ctx>.txt に残る。前回との diff が
退行検出になる。

XYZZY_DX_LIVE=1 を付けると、コンテキストにコンパイラがある言語では
fixture ではなく実際にコンパイラを走らせた出力を error-jump の入力に
使う (evidence が "live:..." になる)。lisp のコンパイラは xyzzy 自身な
ので、lisp だけは常に live (byte-compile-file をプロセス内で実行する)。

### CI / Wine で動く部分

unittest/dx-probe-tests.l はフィクスチャとパーサの整合 (フィクスチャの
出力が正しい行に着地するか、php のように着地しない形式はそのことを)
をテストする。実機 Windows の実行そのものは CI ではなく手動/定期実行。

読み方の注意
------------

* toolchain / lsp-server はコンテキスト依存。windows コンテキストで
  fail なのに wsl コンテキストで pass なのは異常ではなく、**Windows に
  そのツールチェーンが無い** という実測。
* error-jump の evidence は fixture: か live: で始まる。fixture は出力
  形式が正しいことの検証であり、コンパイラの実出力そのものではない。
* UNC パス上のファイルを xyzzy が開けるかどうかもこのプローブの実測
  対象。wsl コンテキストで error-jump が file を開けなければそこに
  fail として出る。

実測で分かったこと (2026-12-11 初回実行)
----------------------------------------

ハーネスの初回実行そのものが、静的解析では出ない発見をいくつか生んだ。
詳細は evidence/ の行を見ること。

* **call-process のバッファ出力捕捉が実機 Windows で空を返す。**
  `where.exe cmd` は rc=0 なのにバッファに 1 バイトも入らない。
  Wine では正しく捕捉できる (CI が緑な理由)。`:output` にファイルを
  指定すると実機でも正しく書かれるので、probe はファイル経由で捕捉する。
  LSP クライアントや flymake など capture 依存の機能は、実機では
  影響を受けている可能性がある。
* **errors.l の find-errors-get-buffer が UNC パスを潰す。**
  `(substitute-string name "[/\\]+" "/")` が `//wsl.localhost/...` の
  先頭 2 つのスラッシュを 1 つに畳むので、wsl コンテキストでは
  エラージャンプが全言語でファイルを開けない (file-exist-p は
  畳む前の UNC なら t を返すことを実機で確認済み)。
* **clojure のエラー形式はドライブレター付きパスでパースできない。**
  `(file.clj:6:14)` の regexp はファイル名に `:` を許さないので
  `C:/...` `Z:/...` が乗らない。UNC パスなら colon が無いので
  通るはずだったが、上の UNC 潰しが先に効いてどちらにしても落ちる。
* **php の `in file on line N` 形式はパーサに無い。**
* **etc/TypeScript に基底キーワードが無い。** function/const/let/return
  等が色付けされない (typescript-mode は JavaScript の regexp 系を
  引くが、そちらは補助だけで本体系は keyword-hash-table)。
* **WSL 内のコンパイラが出すパスは Linux 形式で、Windows 側の xyzzy
  からは開けない。** live コンパイルが動いても、出力中の `/home/...`
  は Windows のファイルとしては存在しない。wsl.l のパス変換は
  エラーパーサには繋がっていない。

初回実行のマトリクス (evidence/windows.txt, evidence/wsl.txt から生成)
--------------------------------------------------------------------

| lang | cap | windows | wsl |
|---|---|---|---|
| clojure | mode | FAIL | FAIL |
| clojure | syntax | skip | skip |
| clojure | build | pass | pass |
| clojure | build-out-of-box | skip | skip |
| clojure | error-jump | FAIL | FAIL |
| clojure | lsp-registration | skip | skip |
| clojure | toolchain | FAIL | FAIL |
| clojure | lsp-server | FAIL | FAIL |
| java | mode | pass | pass |
| java | syntax | pass | pass |
| java | build | pass | pass |
| java | build-out-of-box | FAIL | FAIL |
| java | error-jump | pass | FAIL |
| java | lsp-registration | FAIL | FAIL |
| java | toolchain | FAIL | FAIL |
| java | lsp-server | FAIL | FAIL |
| kotlin | mode | FAIL | FAIL |
| kotlin | syntax | skip | skip |
| kotlin | build | pass | pass |
| kotlin | build-out-of-box | skip | skip |
| kotlin | error-jump | pass | FAIL |
| kotlin | lsp-registration | skip | skip |
| kotlin | toolchain | FAIL | FAIL |
| kotlin | lsp-server | FAIL | FAIL |
| lisp | mode | pass | pass |
| lisp | syntax | pass | pass |
| lisp | build | pass | pass |
| lisp | build-out-of-box | FAIL | FAIL |
| lisp | error-jump | pass | FAIL |
| lisp | lsp-registration | FAIL | FAIL |
| lisp | toolchain | pass | FAIL |
| lisp | lsp-server | skip | skip |
| php | mode | FAIL | FAIL |
| php | syntax | skip | skip |
| php | build | pass | pass |
| php | build-out-of-box | skip | skip |
| php | error-jump | FAIL | FAIL |
| php | lsp-registration | skip | skip |
| php | toolchain | FAIL | FAIL |
| php | lsp-server | FAIL | FAIL |
| python | mode | pass | pass |
| python | syntax | pass | pass |
| python | build | pass | pass |
| python | build-out-of-box | FAIL | FAIL |
| python | error-jump | pass | FAIL |
| python | lsp-registration | pass | pass |
| python | toolchain | pass | pass |
| python | lsp-server | pass | FAIL |
| ruby | mode | FAIL | FAIL |
| ruby | syntax | skip | skip |
| ruby | build | pass | pass |
| ruby | build-out-of-box | skip | skip |
| ruby | error-jump | pass | FAIL |
| ruby | lsp-registration | skip | skip |
| ruby | toolchain | FAIL | FAIL |
| ruby | lsp-server | FAIL | FAIL |
| rust | mode | pass | pass |
| rust | syntax | pass | pass |
| rust | build | pass | pass |
| rust | build-out-of-box | FAIL | FAIL |
| rust | error-jump | pass | FAIL |
| rust | lsp-registration | pass | pass |
| rust | toolchain | FAIL | FAIL |
| rust | lsp-server | FAIL | FAIL |
| scheme | mode | FAIL | FAIL |
| scheme | syntax | skip | skip |
| scheme | build | pass | pass |
| scheme | build-out-of-box | skip | skip |
| scheme | error-jump | pass | FAIL |
| scheme | lsp-registration | skip | skip |
| scheme | toolchain | FAIL | FAIL |
| scheme | lsp-server | skip | skip |
| typescript | mode | pass | pass |
| typescript | syntax | FAIL | FAIL |
| typescript | build | pass | pass |
| typescript | build-out-of-box | FAIL | FAIL |
| typescript | error-jump | pass | FAIL |
| typescript | lsp-registration | FAIL | FAIL |
| typescript | toolchain | pass | pass |
| typescript | lsp-server | FAIL | FAIL |
