cockpit-probe — CLI エージェント端末ワークフローの実測プローブ
==============================================================

xyzzy の cockpit workflow (`lisp/agent.l` / `terminal.l` / `git.l` /
`diff.l`) が実機 Windows でどこまで動くかを測る仕組み。中心は
`make-process :terminal t` が作る ConPTY 端末で、Wine ではなく
**WSL interop 経由の実機 Windows** で `xyzzy-batch.exe` を走らせる。

構造
----

    misc/cockpit-probe.l          プローブ本体。CPPROBE 行を出す。
    misc/cockpit-probe/
      native-pty.ps1              Windows 側の対話端末ヘルパ。
      wsl-pty.sh                  WSL 側の対話端末ヘルパ。
      write-external.ps1/sh       エディタ外からファイルを書き換える helper。
      evidence/                   <ctx>.txt (CPPROBE 行) と <ctx>.log。
                                  <ctx>-redirected.* は stdin/stdout を
                                  継承する起動の比較証跡。
    tools/cockpit-probe-run.sh    実機 Windows ランナー (windows / wsl)。
    unittest/cockpit-probe-tests.l ハーネス自身の CI/Wine 側テスト。

出力は 1 チェック 1 行:

    CPPROBE|cap=pty-roundtrip|ctx=windows|status=pass|evidence="..."

`status` は `pass` / `fail` / `skip`。`fail` はプローブの異常ではなく
「実機でそのセルが動かなかった」という測定値。測れないセルは理由付きで
`skip` にする。

セル
----

    pty-console-attachment   CPATTACH を出して input を読まずに残る子の出力が
                             terminal emulator に届くか。child の生存と
                             出力到達を分けて見る診断セル
    pty-spawn                make-process :terminal t が対話 shell を起動し、
                             terminal API が process を terminal と認識する
    pty-lifetime             child が 0.5 秒後も interactive process として生きている
    pty-roundtrip            ASCII 入力が pty 経由で child に届き、child の
                             ECHO 出力が端末画面へ戻る
    terminal-key-input       process-send-string ではなく si:terminal-send-key
                             (terminal-self-insert と同じキー経路) で打った
                             文字列が child へ届く
    ansi-escape-state        CSI cursor positioning の結果 (XY の位置と
                             cursor=1,6) と application cursor keys mode が
                             terminal state から読める
    ansi-sgr-parser          SGR 色を Terminal parser test hook が解釈する
                             (parser-only。ConPTY roundtrip ではない)
    ansi-color-process       実プロセスの色セル検査。現在の
                             si:terminal-* API には cell attrs を読む口が無い
                             ので常に skip (測れないこと自体が情報)
    pty-resize               si:terminal-resize 直後に terminal emulator が
                             12x40 になり、child も 12x40 を観測する
    unicode-roundtrip        日本語 + BMP 外文字を入力し、child echo と
                             child-generated output の両方が画面へ戻る
    agent-command-line       agent.l の起動コマンド構築 (native / wsl)
    agent-file-reference     agent-send-file が使う @path 参照構築
    agent-send-text          live terminal に対して agent-send-text が
                             prompt input を送る
    agent-diff-buffer        変更済み fixture repo で agent-diff が git diff
                             buffer を作る
    external-change-detected エディタ外で変更されたファイルを
                             verify-visited-file-modtime が検知する
    agent-revert-changed     未編集の古いバッファを agent-revert-changed が
                             外部内容で再読み込みする

再現方法
--------

前提: WSL2 から `cmd.exe` / `wsl.exe` が実行でき、実機 Windows に
powershell.exe と git があること。まずビルドを staging 可能にする。

    tools/x configure x86_64
    tools/x build x86_64
    tools/x package x86_64
    tools/x bytecompile x86_64   # batch の実機起動を速くする。省略すると非常に遅い
    tools/cockpit-probe-run.sh            # windows と wsl
    tools/cockpit-probe-run.sh windows    # 片側だけ

結果は `misc/cockpit-probe/evidence/<ctx>.txt` に残る。前回との diff が
退行検出になる。fixture repo は Windows 側が `%USERPROFILE%\xyzzy-verify`
以下、WSL 側が `$HOME/cockpit-probe-run/repo-wsl` に毎回作り直される。

比較用に、stdin/stdout を runner から継承する起動も残してある:

    CP_PROBE_LAUNCH=redirected tools/cockpit-probe-run.sh windows wsl

こちらは `<ctx>-redirected.txt` / `.log` に書く。通常の cockpit 測定では
使わず、「stdio を捕捉する harness から起動すると ConPTY 子が汚染される」
という Windows 固有の起動条件を再現するためのもの。

batch と pty の建築上の要点
---------------------------

`xyzzy-batch.exe` は GUI 版と同じ WinMain に入り、非表示のトップレベル
ウィンドウを作る。`g_batch_mode` では Lisp startup が終わると GUI main loop
に入らず `ExitProcess` する (src/frontend/win32/init.cc)。一方 ConPTY の
reader thread は pty bytes を `Terminal` emulator へ独立に feed し、
`si:terminal-screen-line` / `si:terminal-screen-size` /
`si:terminal-cursor-position` はその emulator state を読む
(src/frontend/win32/process.cc, src/core/term-lisp.cc)。

したがって **batch でも startup hook の中で期限付きに待てば pty spawn、
input/output roundtrip、resize、terminal state の実機検証ができる**。
これは今回の detached 証跡で実測済みで、GUI xyzzy を手動操作する必要は
ない。画面再描画、マウス選択、OSC 52 clipboard、OS からの実キーボード入力
や人間操作そのもののような GUI message loop 依存部分だけはこの経路では
測らない。
キー列を端末バイト列へ変換する si:terminal-send-key 経路は Lisp から
駆動できるので測定対象に入っている。逆に複数行 paste の bracketed
paste byte 列そのもの、OSC 52、実ウィンドウ描画はまだ未測定であり、
このマトリクスの pass に含めて読んではいけない。測定中は
`kill-xyzzy` 前にすべて同期的に済ませる必要がある (batch は startup
終了 = プロセス終了)。

ただし **起動のさせ方が測定自体を壊す**。runner が xyzzy-batch の stdout
を pipe/file に捕まえると、xyzzy-batch は stdin/stdout/stderr として
console handle ではない handle を持つ。Windows の ConPTY は pseudoconsole
session を作っても、子へ自動継承された非 console std handle を全部は
剥がさない。結果として子の stdout は pseudoconsole ではなく xyzzy の
stdout 側へ出て、stdin は EOF または非 console handle のままになり、
多くの対話 shell はすぐ終了するか入力を正しく読めない。
このため runner は通常、PowerShell `Start-Process` で xyzzy-batch を
detached に起動し、probe 行を `CP_PROBE_ROW_FILE` へ書かせる。detached
起動でも batch/headless の terminal emulator は動く。つまり **GUI-only
ではなく、stdio を汚染しない起動が必要** というのが建築上の答え。

製品側の対応候補は、ConPTY spawn で `STARTF_USESTDHANDLES` を立てて
`hStdInput` / `hStdOutput` / `hStdError` を NULL にし、親の redirected
stdio を子へ漏らさないことだが、**このプローブでは製品修正を行わず、
測定だけを残す**。

実測で最初に分かったこと
------------------------

* bytecompile 無しの `xyzzy-batch` は実機 Windows で起動に数十秒かかり、
  timeout と見分けが付かない。`tools/x bytecompile x86_64` を先に走らせ、
  `.lc` を staging へコピーするのが実用的な前提。
* 端末の文字出力ではなく terminal emulator の画面内容を読む必要がある。
  ConPTY 経路では child output はバッファ text や process filter に入らず、
  `si:terminal-screen-line` / scrollback API が観測口になる。
* application cursor keys mode (DECCKM) は、Windows 側 helper が VT input
  mode を有効にしていないと ConPTY の selective passthrough から漏れ、
  xyzzy の terminal state には届かない。`native-pty.ps1` は実際の TUI
  agent に合わせて `ENABLE_VIRTUAL_TERMINAL_INPUT` を入れてから測る。
* terminal buffer が表示されていると、paint/refresh は terminal size を
  窓の文字数へ同期し直す (`src/frontend/win32/disp.cc` の
  `Window::sync_terminal_size`)。そのため `pty-resize` は
  `si:terminal-resize` 直後の emulator state と child 側観測を測り、
  window manager の幾何ポリシーとは分けている。GUI の実ウィンドウ resize
  end-to-end は batch probe の対象外。

2026-12-14 の実測 (detached launch)
-----------------------------------

`tools/cockpit-probe-run.sh` を実機 Windows (WSL2 interop) で実行し、
`misc/cockpit-probe/evidence/windows.txt` / `wsl.txt` を採取した。
windows / wsl とも pass 15, fail 0, skip 1。

| cap | windows | wsl |
|---|---|---|
| pty-console-attachment | pass | pass |
| pty-spawn | pass | pass |
| pty-lifetime | pass | pass |
| pty-roundtrip | pass | pass |
| terminal-key-input | pass | pass |
| ansi-escape-state | pass | pass |
| ansi-sgr-parser | pass | pass |
| ansi-color-process | skip | skip |
| pty-resize | pass | pass |
| unicode-roundtrip | pass | pass |
| agent-send-text | pass | pass |
| agent-command-line | pass | pass |
| agent-file-reference | pass | pass |
| agent-diff-buffer | pass | pass |
| external-change-detected | pass | pass |
| agent-revert-changed | pass | pass |

読み方:

* `xyzzy-batch` は ConPTY を host できる。ASCII input echo、cursor
  positioning + DECCKM、si:terminal-send-key の文字入力、Unicode
  (日本語 + BMP 外)、agent-send-text が windows / wsl の両方で terminal emulator 経由で通った。このマトリクスで
  fail が無いのは「実ウィンドウ描画や色 cell まで全部証明済み」という意味
  ではなく、batch で観測可能な cockpit core workflow が揃っているという
  意味である。
* native Windows でも WSL でも、`si:terminal-resize` 直後に emulator が
  12x40 になり、helper も 12x40 を返した。resize API ->
  ResizePseudoConsole -> child 観測の経路は両コンテキストで通る。
  なお WSL の `stty size` は `12 40` と空白区切りで返すので、helper は
  native PowerShell と同じ `12x40` へ正規化して測っている。
* `ansi-color-process` は API 欠落による skip。実プロセス terminal の
  text/cursor/mode は読めるが、cell colour attrs を読む口が無い。
  `ansi-sgr-parser` は parser test hook が通るだけで、ConPTY 実色の
  roundtrip を証明したことにはならない。
* agent.l の pure/非 pty 部分、git diff レビュー buffer、外部変更検知と
  revert は windows / wsl とも pass。WSL project に対する git dispatch と
  UNC file open は少なくとも fixture では動いている。

比較証跡: redirected launch
---------------------------

`CP_PROBE_LAUNCH=redirected` で採る `<ctx>-redirected.txt` では、
windows / wsl とも `pty-console-attachment` が fail になり、roundtrip /
ANSI / resize / terminal-key-input / Unicode / agent-send-text は通らない。
full log では native child の `CPATTACH` が xyzzy-batch の stdout へ素通りする。対話
child の寿命は shell と VT input mode の組合せで揺れる (今回の証跡では
native の `pty-lifetime` だけは pass、WSL は fail) が、端末へ出力が戻ら
ない時点で cockpit workflow は成立していない。これは xyzzy の ConPTY
実装が丸ごと GUI-only なのではなく、**redirected 親から起動した process
の非 console stdin/stdout/stderr が ConPTY child に残る** ことを示して
いる。cockpit 実測の既定を detached にしているのはこのため。
