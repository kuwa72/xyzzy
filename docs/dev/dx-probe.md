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
    tools/x bytecompile x86_64    # 無くても動くが、あると実機側の起動が速い
    XYZZY_DX_LIVE=1 tools/dx-probe-run.sh  # windows と wsl の両コンテキスト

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

実測で分かったこと
------------------

### 2026-12-13 再測 (#452–#455 反映後)

call-process のバッファ捕捉、errors.l のパース、compile のプロジェクト
認識、LSP 登録の修正を含む main で、`XYZZY_DX_LIVE=1` を付けて
windows / wsl 両コンテキストを再測した。初回実行からの変化は
windows で 8 セル、wsl で 16 セルの fail→pass。pass→fail の退行は
無かった。

* windows: pass 33→41 / fail 30→22 / skip 17→17
* wsl: pass 23→39 / fail 40→24 / skip 17→17

改善の内訳:

* error-jump: clojure / php が windows と wsl の両方で pass。wsl では
  UNC の先頭 `//` を潰さなくなった効果で、10 言語すべて pass。
* build-out-of-box: java / lisp / rust / typescript / python が pass。
  プロジェクトマーカまたは単一ファイル向けのコマンドをモードが立てる。
* lsp-registration: typescript-mode が
  `typescript-language-server --stdio` に解決される。

probe 自身も `call-process` のバッファ捕捉を直接使うようにした
(初回実行時は実機 Windows で捕捉できなかったためファイル経由だった)。
したがって toolchain / lsp-server / live compile の行は issue #447 の
修正済み経路を実機 Windows で通っている。

初回実行 (2026-12-11) で見つかった主な問題の状態:

* `call-process` のバッファ捕捉が空 — issue #447 / PR #452 で修正。
  今回の probe がその経路を使って pass している。
* errors.l が UNC の先頭 `//` を潰す — issue #448 / PR #453 で修正。
  wsl の error-jump は全言語 pass。
* clojure のドライブレター付きパスと php の `in file on line N` が
  パースできない — issue #450 / PR #453 で修正。両コンテキストで pass。
* compile がプロジェクトに合ったコマンドを選ばない — issue #449 /
  PR #454 で修正。java/lisp/rust/typescript/python の build-out-of-box
  が pass。
* typescript-mode の LSP 登録漏れ — issue #451 / PR #455 で修正。pass。

残っている問題 / コンテキスト差:

* kotlin / scheme / clojure / php / ruby にはそもそもモードが無い。
  このため mode は fail、syntax / build-out-of-box / lsp-registration
  は skip のまま。
* `etc/TypeScript` の基底キーワード不足は残っていて、typescript の
  syntax は fail。
* java-mode と lisp-mode は `*lsp-default-servers*` に無い。
* toolchain / lsp-server は環境依存。javac/mvn/kotlinc/rustc 等はこの
  Windows/WSL 環境には無く、python は両側にある、という実測値。
* WSL 内コンパイラの live 出力に含まれる Linux パスを Windows 側で
  開けるかは、該当コンパイラがこの WSL 環境に不足している言語が多く、
  今回の行列では fixture 中心。lisp と windows 側 python は live。

現在のマトリクス (2026-12-13, evidence/windows.txt, evidence/wsl.txt)
---------------------------------------------------------------------

| lang | cap | windows | wsl |
|---|---|---|---|
| clojure | mode | FAIL | FAIL |
| clojure | syntax | skip | skip |
| clojure | build | pass | pass |
| clojure | build-out-of-box | skip | skip |
| clojure | error-jump | pass | pass |
| clojure | lsp-registration | skip | skip |
| clojure | toolchain | FAIL | FAIL |
| clojure | lsp-server | FAIL | FAIL |
| java | mode | pass | pass |
| java | syntax | pass | pass |
| java | build | pass | pass |
| java | build-out-of-box | pass | pass |
| java | error-jump | pass | pass |
| java | lsp-registration | FAIL | FAIL |
| java | toolchain | FAIL | FAIL |
| java | lsp-server | FAIL | FAIL |
| kotlin | mode | FAIL | FAIL |
| kotlin | syntax | skip | skip |
| kotlin | build | pass | pass |
| kotlin | build-out-of-box | skip | skip |
| kotlin | error-jump | pass | pass |
| kotlin | lsp-registration | skip | skip |
| kotlin | toolchain | FAIL | FAIL |
| kotlin | lsp-server | FAIL | FAIL |
| lisp | mode | pass | pass |
| lisp | syntax | pass | pass |
| lisp | build | pass | pass |
| lisp | build-out-of-box | pass | pass |
| lisp | error-jump | pass | pass |
| lisp | lsp-registration | FAIL | FAIL |
| lisp | toolchain | pass | FAIL |
| lisp | lsp-server | skip | skip |
| php | mode | FAIL | FAIL |
| php | syntax | skip | skip |
| php | build | pass | pass |
| php | build-out-of-box | skip | skip |
| php | error-jump | pass | pass |
| php | lsp-registration | skip | skip |
| php | toolchain | FAIL | FAIL |
| php | lsp-server | FAIL | FAIL |
| python | mode | pass | pass |
| python | syntax | pass | pass |
| python | build | pass | pass |
| python | build-out-of-box | pass | pass |
| python | error-jump | pass | pass |
| python | lsp-registration | pass | pass |
| python | toolchain | pass | pass |
| python | lsp-server | pass | FAIL |
| ruby | mode | FAIL | FAIL |
| ruby | syntax | skip | skip |
| ruby | build | pass | pass |
| ruby | build-out-of-box | skip | skip |
| ruby | error-jump | pass | pass |
| ruby | lsp-registration | skip | skip |
| ruby | toolchain | FAIL | FAIL |
| ruby | lsp-server | FAIL | FAIL |
| rust | mode | pass | pass |
| rust | syntax | pass | pass |
| rust | build | pass | pass |
| rust | build-out-of-box | pass | pass |
| rust | error-jump | pass | pass |
| rust | lsp-registration | pass | pass |
| rust | toolchain | FAIL | FAIL |
| rust | lsp-server | FAIL | FAIL |
| scheme | mode | FAIL | FAIL |
| scheme | syntax | skip | skip |
| scheme | build | pass | pass |
| scheme | build-out-of-box | skip | skip |
| scheme | error-jump | pass | pass |
| scheme | lsp-registration | skip | skip |
| scheme | toolchain | FAIL | FAIL |
| scheme | lsp-server | skip | skip |
| typescript | mode | pass | pass |
| typescript | syntax | FAIL | FAIL |
| typescript | build | pass | pass |
| typescript | build-out-of-box | pass | pass |
| typescript | error-jump | pass | pass |
| typescript | lsp-registration | pass | pass |
| typescript | toolchain | pass | pass |
| typescript | lsp-server | FAIL | FAIL |
