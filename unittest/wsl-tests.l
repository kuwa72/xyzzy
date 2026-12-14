;;; -*- Mode: Lisp; Package: USER; Encoding: utf-8 -*-
;;;
;;; Tests for WSL integration (lisp/wsl.l)
;;;

(require "wsl")
;; テスト本文が読まれる前にロードしておく。本文中のシンボルは読み込み時に
;; インターンされるので、後からロードすると user:: の別シンボルに
;; なって export 衝突・undefined-function になる。
(require "shell")
(require "modeline")

(use-package "editor")

;;; ------------------------------------------------------------------
;;; 1. パス相互変換 (wsl-path-to-windows / windows-path-to-wsl)

(deftest wsl-path-to-windows-drive ()
  "Linux の /mnt/<drive>/... を Windows ドライブパスに変換する"
  (list (wsl-path-to-windows "/mnt/c/Users/user/file.txt")
        (wsl-path-to-windows "/mnt/d/work/project")
        (wsl-path-to-windows "/mnt/c/")
        (wsl-path-to-windows "/mnt/c"))
  => ("C:/Users/user/file.txt" "D:/work/project" "C:/" "C:/"))

(deftest wsl-path-to-windows-unc ()
  "Linux の /home/... などを WSL UNC パスに変換する"
  (let ((*wsl-distribution* "Ubuntu")
        (*wsl-unc-prefix* "\\\\wsl.localhost"))
    (list (wsl-path-to-windows "/home/user/project")
          (wsl-path-to-windows "/etc/hosts")
          (wsl-path-to-windows "/home/user" "Debian")
          (let ((*wsl-unc-prefix* "\\\\wsl$"))
            (wsl-path-to-windows "/home/user" "Ubuntu"))))
  => ("\\\\wsl.localhost\\Ubuntu\\home\\user\\project"
      "\\\\wsl.localhost\\Ubuntu\\etc\\hosts"
      "\\\\wsl.localhost\\Debian\\home\\user"
      "\\\\wsl$\\Ubuntu\\home\\user"))

(deftest wsl-path-to-windows-passthrough ()
  "既に Windows パスになっている場合はそのまま返す"
  (list (wsl-path-to-windows "C:/Users/user")
        (wsl-path-to-windows "\\\\wsl.localhost\\Ubuntu\\home\\user"))
  => ("C:/Users/user" "\\\\wsl.localhost\\Ubuntu\\home\\user"))

(deftest windows-path-to-wsl-drive ()
  "Windows ドライブパス (C:/...) を Linux の /mnt/c/... に変換する"
  (list (windows-path-to-wsl "C:/Users/user/file.txt")
        (windows-path-to-wsl "c:\\Users\\user\\file.txt")
        (windows-path-to-wsl "D:/work")
        (windows-path-to-wsl "d:\\")
        (windows-path-to-wsl "D:"))
  => ("/mnt/c/Users/user/file.txt"
      "/mnt/c/Users/user/file.txt"
      "/mnt/d/work"
      "/mnt/d/"
      "/mnt/d"))

(deftest windows-path-to-wsl-unc ()
  "WSL UNC パス (\\\\wsl.localhost\\... や \\\\wsl$\\...) を Linux パスに変換する"
  (list (windows-path-to-wsl "\\\\wsl.localhost\\Ubuntu\\home\\user\\project")
        (windows-path-to-wsl "\\\\wsl.localhost\\Ubuntu")
        (windows-path-to-wsl "\\\\wsl$\\Debian\\etc\\nginx")
        (windows-path-to-wsl "//wsl.localhost/Ubuntu/home/user")
        (windows-path-to-wsl "//wsl$/Debian/etc/nginx"))
  => ("/home/user/project"
      "/"
      "/etc/nginx"
      "/home/user"
      "/etc/nginx"))

(deftest windows-path-to-wsl-passthrough ()
  "既に Linux パスになっている場合はそのまま返す"
  (list (windows-path-to-wsl "/mnt/c/Users/user")
        (windows-path-to-wsl "/home/user"))
  => ("/mnt/c/Users/user" "/home/user"))

;;; ------------------------------------------------------------------
;;; 2. ディストリビューション名パース (wsl-parse-distributions)

(deftest wsl-parse-distributions-plain ()
  "改行区切りのディストリビューション一覧をパースする"
  (wsl-parse-distributions "Ubuntu\nDebian\nkali-linux\n")
  => ("Ubuntu" "Debian" "kali-linux"))

(deftest wsl-parse-distributions-crlf-and-whitespace ()
  "CRLF や余分な空白・空行を適切に処理する"
  (wsl-parse-distributions "  Ubuntu  \r\n\r\nDebian\r\n  \r\n")
  => ("Ubuntu" "Debian"))

(deftest wsl-parse-distributions-utf16le-nulls ()
  "wsl.exe の UTF-16LE 出力に含まれる NUL 文字を除去してパースする"
  (wsl-parse-distributions "U\0b\0u\0n\0t\0u\0\r\0\n\0D\0e\0b\0i\0a\0n\0\r\0\n\0")
  => ("Ubuntu" "Debian"))

(deftest wsl-list-distributions-callable ()
  "wsl-list-distributions が未定義関数エラー (generate-new-buffer 等) を起こさず呼べる"
  (let ((res (ignore-errors (wsl-list-distributions))))
    (or (null res) (listp res)))
  => t)

;;; ------------------------------------------------------------------
;;; 3. クリップボード連携 / OSC 52

(deftest wsl-osc-52-sequence-generation ()
  "OSC 52 エスケープシーケンスを生成できる"
  (string= (wsl-osc-52-sequence "hello")
           (format nil "~C]52;c;aGVsbG8=~C" (code-char #x1b) (code-char 7)))
  => t)

(deftest wsl-clipboard-round-trip ()
  "wsl-copy-string と wsl-paste-string でクリップボード経由の読み書きができる"
  (let ((orig (get-clipboard-data)))
    (unwind-protect
        (progn
          (wsl-copy-string "wsl-test-string")
          (wsl-paste-string))
      (when orig
        (copy-to-clipboard orig))))
  => "wsl-test-string")

;;; ------------------------------------------------------------------
;;; 4. コマンド定義とキーマップ

(deftest wsl-commands-and-mode-exist ()
  "wsl コマンドおよび wsl-mode が定義されている"
  (list (fboundp 'wsl)
        (fboundp 'wsl-mode)
        (boundp '*wsl-distribution*)
        (boundp '*wsl-unc-prefix*))
  => (t t t t))

(deftest wsl-shell-is-removed ()
  "wsl-shell は削除済み (#390)。M-x wsl に統合された"
  (fboundp 'wsl-shell)
  => nil)

;;; ------------------------------------------------------------------
;;; 5. WSL プロジェクト判定・ディストリビューション抽出 (Issue #343)

(deftest wsl-extract-distro-test ()
  "WSL UNC パスからディストリビューション名を抽出する"
  (list (wsl-extract-distro "\\\\wsl.localhost\\Ubuntu\\home\\user")
        (wsl-extract-distro "//wsl.localhost/Debian/etc")
        (wsl-extract-distro "\\\\wsl$\\arch\\home")
        (wsl-extract-distro "//wsl$/kali-linux/opt")
        (wsl-extract-distro "C:/Users/user"))
  => ("Ubuntu" "Debian" "arch" "kali-linux" nil))

(deftest wsl-project-p-test ()
  "パスが WSL プロジェクト内かどうかを判定する"
  (list (wsl-project-p "\\\\wsl.localhost\\Ubuntu\\home\\user")
        (wsl-project-p "//wsl$/Debian/var")
        (wsl-project-p "C:/Users/user/project"))
  => (t t nil))

;;; ------------------------------------------------------------------
;;; 6. WSL コマンドライン構築とコンパイル・git連携 (Issue #343)

(deftest wsl-build-command-line-test ()
  "WSL 実行コマンドラインを正しく構築する"
  (list (wsl-build-command-line "make" "Ubuntu" "/home/user/proj")
        (wsl-build-command-line "cargo build" nil "/mnt/c/work"))
  => ("wsl.exe -d Ubuntu --cd /home/user/proj -- sh -c \"make\""
      "wsl.exe --cd /mnt/c/work -- sh -c \"cargo build\""))

(deftest wsl-git-command-line-test ()
  "WSL 上で git を実行するコマンドラインを構築する"
  (wsl-git-command-line "status --short" "Ubuntu" "/home/user/proj")
  => "wsl.exe -d Ubuntu --cd /home/user/proj -- sh -c \"git status --short\"")

(deftest wsl-translate-log-paths-test ()
  "コンパイルログのエラー行の Linux パスを Windows パスに変換する"
  (let ((*wsl-unc-prefix* "\\\\wsl.localhost"))
    (list (wsl-translate-log-paths "/home/user/main.c:10:5: error: syntax error" "Ubuntu")
          (wsl-translate-log-paths "/mnt/c/Users/user/proj/test.c(20): warning C4000" "Ubuntu")
          (wsl-translate-log-paths "make[1]: Entering directory '/home/user/proj'" "Ubuntu")
          (wsl-translate-log-paths "Building target all" "Ubuntu")))
  => ("\\\\wsl.localhost\\Ubuntu\\home\\user\\main.c:10:5: error: syntax error"
      "C:/Users/user/proj/test.c(20): warning C4000"
      "make[1]: Entering directory '\\\\wsl.localhost\\Ubuntu\\home\\user\\proj'"
      "Building target all"))

;;; ------------------------------------------------------------------
;;; 6.5 ログ翻訳の境界条件と wsl.exe 出力の取り込み (Issue #402)
;;;
;;; `wsl-translate-log-paths' はコンパイルログ中の Linux パスを
;;; Windows パスに戻すためにあるが、`/' で始まる並びを無条件にパスと
;;; みなすと、ログ中の Windows パスや相対パスまで壊れて next-error の
;;; ジャンプ先が嘘になる。

(deftest wsl-translate-log-paths-keeps-windows-paths ()
  "ログ中の Windows パス (C:/...)、相対パス (src/foo.c)、URL を壊さない
`/' が `:' やトークンの途中に来るものはパス先頭ではない (#402)"
  (let ((*wsl-unc-prefix* "\\\\wsl.localhost"))
    (list (wsl-translate-log-paths "gcc -o C:/Users/u/a.o -I C:/Users/u/inc" "Ubuntu")
          (wsl-translate-log-paths "src/foo.c:10:2: error: nope" "Ubuntu")
          (wsl-translate-log-paths "see http://example.com/a/b" "Ubuntu")
          (wsl-translate-log-paths "default-directory: \"C:/Users/u/proj/\"" "Ubuntu")))
  => ("gcc -o C:/Users/u/a.o -I C:/Users/u/inc"
      "src/foo.c:10:2: error: nope"
      "see http://example.com/a/b"
      "default-directory: \"C:/Users/u/proj/\""))

(deftest wsl-translate-log-paths-boundary ()
  "トークン境界にある Linux パスは従来どおり翻訳する (#402)"
  (let ((*wsl-unc-prefix* "\\\\wsl.localhost"))
    (list (wsl-translate-log-paths "/home/user/main.c:10:5: error: x" "Ubuntu")
          (wsl-translate-log-paths "gcc -I /home/user/inc /home/user/a.c" "Ubuntu")
          (wsl-translate-log-paths "make[1]: Entering directory '/home/user/proj'" "Ubuntu")
          (wsl-translate-log-paths "(/home/user/a.o): undefined ref" "Ubuntu")))
  => ("\\\\wsl.localhost\\Ubuntu\\home\\user\\main.c:10:5: error: x"
      "gcc -I \\\\wsl.localhost\\Ubuntu\\home\\user\\inc \\\\wsl.localhost\\Ubuntu\\home\\user\\a.c"
      "make[1]: Entering directory '\\\\wsl.localhost\\Ubuntu\\home\\user\\proj'"
      "(\\\\wsl.localhost\\Ubuntu\\home\\user\\a.o): undefined ref"))

(deftest wsl-translate-log-paths-keeps-dev-null ()
  "diff の /dev/null は Linux ファイルではなくパッチ文法なので翻訳しない"
  (let ((*wsl-unc-prefix* "\\\\wsl.localhost"))
    (list (wsl-translate-log-paths "--- /dev/null" "Ubuntu")
          (wsl-translate-log-paths "+++ /dev/null" "Ubuntu")))
  => ("--- /dev/null"
      "+++ /dev/null"))

(deftest wsl-translate-log-paths-file-uri ()
  "file: URI の中の Linux パスも翻訳する (#450)

kotlinc は `e: file:///home/...:行:桁' と出す。URI の先頭
`file://' を残して、その後ろの絶対パスだけを UNC へ写さないと、
errors.l が URI を剥がしたときに Linux 側のパスへ戻って開けない。"
  (let ((*wsl-unc-prefix* "\\\\wsl.localhost"))
    (wsl-translate-log-paths
     "e: file:///home/user/File.kt:5:12 unresolved reference: x" "Ubuntu"))
  => "e: file://\\\\wsl.localhost\\Ubuntu\\home\\user\\File.kt:5:12 unresolved reference: x")

(deftest wsl-utf16le-string-p-test ()
  "バイト列文字列が UTF-16LE かどうかの判定 (#402)"
  (list (wsl-utf16le-string-p "U\0b\0u\0n\0t\0u\0\r\0\n\0")
        (wsl-utf16le-string-p "\xff\xfeU\0b\0")
        (wsl-utf16le-string-p "plain ascii output\n")
        (wsl-utf16le-string-p "")
        (wsl-utf16le-string-p nil))
  => (t t nil nil nil))

(deftest wsl-decode-utf16le-string-test ()
  "UTF-16LE のバイト列文字列をデコードする (#402)"
  ;; キリル文字 (U+0416 = Ж) や非 ASCII を含む
  (list (wsl-decode-utf16le-string "U\0b\0u\0n\0t\0u\0")
        (wsl-decode-utf16le-string "\x16\x04\x38\x04")  ; Ж и
        (wsl-decode-utf16le-string ""))
  => ("Ubuntu" "Жи" ""))

(deftest wsl-call-process-captures-output ()
  "call-process の :output はファイル名しか取れないので、
wsl-call-process は一時ファイル経由でバッファへ出力を取り込む (#402)"
  (let* ((buf (create-new-buffer " *wsl-callproc-test*"))
         (cmd (if (featurep :unix) "echo hello-xyzzy" "cmd /c echo hello-xyzzy"))
         (rc (wsl-call-process cmd buf)))
    (prog1 (list (and rc (zerop rc) t)
                 (and (string-match "hello-xyzzy"
                                    (save-excursion
                                      (set-buffer buf)
                                      (buffer-substring (point-min) (point-max))))
                      t))
      (ignore-errors (delete-buffer buf))))
  => (t t))

;;; ------------------------------------------------------------------
;;; WSL ディレクトリオープン (Issue #391)

(defun wslt-make-temp-dir ()
  "テスト用に実在する一時ディレクトリを返す ( obligation: 実在する唯一の手段)。"
  (let* ((root (directory-namestring (make-temp-file-name)))
         (dir (merge-pathnames "wslt-opendir/" root)))
    (create-directory dir)
    dir))

(defun wslt-cleanup (dir)
  (when (file-directory-p dir)
    (dolist (f (directory dir :absolute t))
      (ignore-errors
       (if (file-directory-p f)
           (delete-directory f)
         (delete-file f))))
    (ignore-errors (delete-directory dir))))

(deftest wsl-open-directory-test ()
  "wsl-open-directory がディストリビューションとパスから Windows UNC パスを設定し、開ける画面にする"
  (let ((dir (wsl-open-directory "Ubuntu" "/home/user/project")))
    (list (and (string-matchp "Ubuntu" dir) t)
          (and (string-matchp "home/user/project" dir) t)
          *wsl-project-distro*
          (stringp (buffer-name (selected-buffer)))))
  => (t t "Ubuntu" t))

(deftest wsl-open-directory-opens-an-interactive-view ()
  "説明テキストの代わりにディレクトリのエントリ一覧を載せたバッファを開く (#391)

次の操作が進められることは (1) 既定ディレクトリが指定パスに写る
(2) バッファにヘッダ以外に実在するエントリが並ぶ、の 2 点で見る
(既定ディレクトリが動けば C-x C-f が同じ場所から始まり、並んだ名前は
そのまま find-file に渡せる)。静的な説明文字列は載せない。

**POSIX では (1) を期待しない。** 既定ディレクトリに指定するのは WSL の
UNC パス (`\\\\\\\\wsl.localhost\\\\...`) で、Windows 上の xyzzy では実在する
ディレクトリだが POSIX では開けない (`set-default-directory' が
\"指定されたパスはディレクトリではありません\" で失敗)。UNC が実在できる
プラットフォームだけ意味がある検査なので、Windows でのみ見る。"
  (let* ((dir (wslt-make-temp-dir))
         (fname "a.txt")
         (hdr (format nil "*WSL: Ubuntu:~A*" (namestring dir)))
         (unixp (featurep :unix)))
    (unwind-protect
        (progn
          (with-open-file (s (merge-pathnames fname dir)
                             :direction :output :if-exists :supersede)
            (princ "x" s))
          (let ((returned (ignore-errors
                            (wsl-open-directory "Ubuntu" (namestring dir)))))
            (list (and returned (string-matchp "wslt-opendir" returned) t)
                  ;; **POSIX では既定ディレクトリは移らない。** 既定ディレ
                  ;; クトリに指定するのは WSL の UNC パス (`\\\\wsl.localhost\\...`)
                  ;; で、Windows では実在するが POSIX では開けない。UNC が
                  ;; 実在できるプラットフォームだけ意味がある検査なので、
                  ;; POSIX では (1) の検査そのものをスキップする (=> 期待値
                  ;; はリテラル評価なので、期待値側で分岐できない)。
                  (or (and unixp t)
                      (string= (default-directory)
                               (concat (map-backslash-to-slash
                                        (namestring dir)) "/")))
                  (save-excursion
                    (set-buffer hdr)
                    (and (string-match fname
                                       (buffer-substring (point-min) (point-max)))
                         t)))))
      (wslt-cleanup dir)))
  => (t t t))

(deftest wsl-find-file-defined ()
  "wsl-find-file コマンドが定義されている"
  (fboundp 'wsl-find-file)
  => t)

(deftest wsl-directory-to-unc-test ()
  "wsl-directory-to-unc が WSL ディレクトリパスを UNC ディレクトリ
\(スラッシュ区切り・末尾 / 付き) に正規化する (#406)
Linux パス・チルダ・UNC 入力を受け取り、project-find-file の
ルートと *wsl-project-list* のキーにそのまま使える形にする。
/mnt/<drive> は Windows ドライブパスになる"
  (let ((*wsl-unc-prefix* "\\\\wsl.localhost"))
    (list (wsl-directory-to-unc "/home/user/proj" "Ubuntu")
	  (wsl-directory-to-unc "/home/user/proj/" "Ubuntu")
	  (wsl-directory-to-unc "~" "Ubuntu")
	  (wsl-directory-to-unc "~/proj" "Debian")
	  ;; UNC 入力に含まれるディストロ名は Linux パスへの解決で
	  ;; 落ち、プロンプトの DISTRO が優先される
	  ;; (wsl-open-directory と同じ扱い)
	  (wsl-directory-to-unc "\\\\wsl.localhost\\Ubuntu\\home\\user" "Debian")
	  (wsl-directory-to-unc "/mnt/c/work" "Ubuntu")))
  => ("//wsl.localhost/Ubuntu/home/user/proj/"
      "//wsl.localhost/Ubuntu/home/user/proj/"
      "//wsl.localhost/Ubuntu/home/"
      "//wsl.localhost/Debian/home/proj/"
      "//wsl.localhost/Debian/home/user/"
      "C:/work/"))

(deftest wsl-find-file-inside-project-uses-project-find-file ()
  "WSL プロジェクト内では project-find-file をそのディレクトリで呼ぶ (従来動作の維持)"
  (let ((pff-root nil)
	(orig-pff (symbol-function 'project-find-file)))
    (unwind-protect
	(progn
	  (setf (symbol-function 'project-find-file)
		(lambda (&optional root) (setq pff-root root) :opened))
	  (list (wsl-find-file "//wsl.localhost/Ubuntu/home/user/proj/")
		pff-root))
      (setf (symbol-function 'project-find-file) orig-pff)))
  => (:opened "//wsl.localhost/Ubuntu/home/user/proj/"))

(deftest wsl-find-file-outside-project-picks-wsl-dir ()
  "WSL プロジェクト外で対話呼び出ししたときは、ディストロと WSL
ディレクトリを聞いて選んだフォルダの UNC ルートで project-find-file
を呼び、*wsl-project-list* に登録する (#406)
これまでは無条件に Windows 側 find-file に落ち、GUI ファイラが
xyzzy の起動ディレクトリを開くだけで WSL フォルダを選べなかった"
  ;; 前のテスト (wsl-open-directory-*) が残したバッファローカルの
  ;; *wsl-project-distro* を遮断するため、クリーンな一時バッファで
  ;; 実行する。残っていると Windows パスでも wsl-project-p が t に
  ;; なり、ここで見たい分岐に入らない (let ではバッファローカル
  ;; 値は隠せない)。
  (save-excursion
    (set-buffer (get-buffer-create " *wsl-ff-outside*"))
    (let ((*wsl-project-list* nil)
	  ;; UNC プレフィックスは自動検出になったので、環境に左右されない
	  ;; よう明示する (\\\\wsl$ しか無い環境でも同じ期待値で測れる)
	  (*wsl-unc-prefix* "\\\\wsl.localhost")
	  ;; project-remember-project が触る *project-list* も退避して
	  ;; テスト側の副作用を残さない
	  (*project-list* nil)
	  (read-dir-args nil)
	  (pff-root nil)
	  (orig-read-distro (symbol-function 'wsl-read-distro-or-current))
	  (orig-read-dir (symbol-function 'wsl-read-directory))
	  (orig-pff (symbol-function 'project-find-file)))
      (unwind-protect
	  (progn
	    (setf (symbol-function 'wsl-read-distro-or-current)
		  (lambda (&rest args) "Debian"))
	    (setf (symbol-function 'wsl-read-directory)
		  (lambda (&rest args) (setq read-dir-args args) "/home/user/proj"))
	    (setf (symbol-function 'project-find-file)
		  (lambda (&optional root) (setq pff-root root) :opened))
	    (list (call-interactively 'wsl-find-file)
		  pff-root
		  (cdr (assoc "//wsl.localhost/Debian/home/user/proj"
			      *wsl-project-list* :test #'string-equal))
		  (cadr read-dir-args)))
	(setf (symbol-function 'wsl-read-distro-or-current) orig-read-distro)
	(setf (symbol-function 'wsl-read-directory) orig-read-dir)
	(setf (symbol-function 'project-find-file) orig-pff)
	(ignore-errors (kill-buffer " *wsl-ff-outside*")))))
  => (:opened "//wsl.localhost/Debian/home/user/proj/" "Debian" "Debian"))

(deftest wsl-read-directory-defined ()
  "wsl-read-directory 関数が定義されている"
  (fboundp 'wsl-read-directory)
  => t)

;;; ------------------------------------------------------------------
;;; 7. プロジェクトコンテキスト (レジストリ・ディストロ解決)

(deftest wsl-remember-project-test ()
  "wsl-remember-project がルートとディストロの対応を登録・更新する
末尾の区切りの違いは正規化されて同じルートになる"
  (let ((*wsl-project-list* nil))
    (wsl-remember-project "Ubuntu" "//wsl.localhost/Ubuntu/home/user/proj/")
    (wsl-remember-project "Debian" "//wsl.localhost/Debian/home/user/proj")
    ;; 同じルートを再登録すると上書きされ、リストの先頭に来る
    (wsl-remember-project "Debian" "//wsl.localhost/Ubuntu/home/user/proj")
    (list (length *wsl-project-list*)
          (cdr (assoc "//wsl.localhost/Ubuntu/home/user/proj"
                      *wsl-project-list* :test #'string-equal))
          (cdr (assoc "//wsl.localhost/Debian/home/user/proj"
                      *wsl-project-list* :test #'string-equal))
          (car (car *wsl-project-list*))))
  => (2 "Debian" "Debian" "//wsl.localhost/Ubuntu/home/user/proj"))

(deftest wsl-project-distro-for-test ()
  "wsl-project-distro-for がルート以下のパスからディストロを解決する
ルートの途中まで一致するだけのパス (proj と project2) は別物として扱う"
  (let ((*wsl-project-list*
         (list (cons "//wsl.localhost/Ubuntu/home/user/proj" "Ubuntu")
               (cons "//wsl.localhost/Debian/home/other" "Debian"))))
    (list (wsl-project-distro-for "//wsl.localhost/Ubuntu/home/user/proj")
          (wsl-project-distro-for "//wsl.localhost/Ubuntu/home/user/proj/src")
          (wsl-project-distro-for "//wsl.localhost/Debian/home/other/lib")
          (wsl-project-distro-for "//wsl.localhost/Ubuntu/home/user/project2")
          (wsl-project-distro-for "C:/Users/user/proj")))
  => ("Ubuntu" "Ubuntu" "Debian" nil nil))

(deftest wsl-project-distro-for-longest-match ()
  "重なり合うルートでは最長のものを採用する"
  (let ((*wsl-project-list*
         (list (cons "//wsl.localhost/Ubuntu/home" "Ubuntu")
               (cons "//wsl.localhost/Ubuntu/home/user/proj" "Debian"))))
    (list (wsl-project-distro-for "//wsl.localhost/Ubuntu/home/user/proj/src")
          (wsl-project-distro-for "//wsl.localhost/Ubuntu/home/other")))
  => ("Debian" "Ubuntu"))

(deftest wsl-project-distro-for-backslash ()
  "バックスラッシュ区切りの Windows パスでも解決する"
  (let ((*wsl-project-list*
         (list (cons "//wsl.localhost/Ubuntu/home/user/proj" "Ubuntu"))))
    (wsl-project-distro-for "\\\\wsl.localhost\\Ubuntu\\home\\user\\proj\\src"))
  => "Ubuntu")

(deftest wsl-current-distro-precedence ()
  "ディストロ解決の優先順位: バッファローカル > レジストリ > UNC パス > *wsl-distribution*"
  (let* ((*wsl-project-list*
          (list (cons "//wsl.localhost/Ubuntu/home/user/proj" "Ubuntu")))
         (*wsl-distribution* "GlobalDistro")
         (buf (get-buffer-create " *wsl-ctx-precedence*"))
         (other (get-buffer-create " *wsl-ctx-plain*")))
    (unwind-protect
        (progn
          (save-excursion
            (set-buffer other)
            (setq *wsl-project-distro* nil))
          (save-excursion
            (set-buffer buf)
            (list (wsl-current-distro "//wsl.localhost/Ubuntu/home/user/proj/src")
                  (wsl-current-distro "//wsl.localhost/Debian/var")
                  (wsl-current-distro "C:/Users/user")
                  (progn
                    (setq *wsl-project-distro* "LocalDistro")
                    (wsl-current-distro "C:/Users/user")))))
      (ignore-errors (kill-buffer buf))
      (ignore-errors (kill-buffer other))))
  => ("Ubuntu" "Debian" "GlobalDistro" "LocalDistro"))

(deftest wsl-current-distro-unknown-is-nil ()
  "何もディストロを決められないときは nil を返す (Ubuntu を暗黙に仮定しない)"
  (let ((*wsl-project-list* nil)
        (*wsl-distribution* nil)
        (buf (get-buffer-create " *wsl-ctx-nil*")))
    (unwind-protect
        (save-excursion
          (set-buffer buf)
          (setq *wsl-project-distro* nil)
          (wsl-current-distro "C:/Users/user/project"))
      (ignore-errors (kill-buffer buf))))
  => nil)

(deftest wsl-open-directory-keeps-distro-buffer-local ()
  "wsl-open-directory のディストロ設定が他バッファに漏れない
setq-default で既定値を書き換えていた事故 (全バッファ汚染) の回帰試験"
  (let* ((hdr (format nil "*WSL: Ubuntu:/home/user/project*"))
         (other (get-buffer-create " *wsl-ctx-keep*")))
    (unwind-protect
        (progn
          (wsl-open-directory "Ubuntu" "/home/user/project")
          (list (save-excursion
                  (set-buffer other)
                  *wsl-project-distro*)
                (save-excursion
                  (set-buffer hdr)
                  *wsl-project-distro*)))
      (ignore-errors (kill-buffer other))
      (ignore-errors (kill-buffer hdr))))
  => (nil "Ubuntu"))

(deftest wsl-git-command-for-test ()
  "wsl-git-command-for が WSL プロジェクトなら wsl.exe 経由の
(コマンドライン . ディストロ) を返し、Windows 側なら nil"
  (let ((*wsl-project-distro* nil))
    (list (wsl-git-command-for "status --short"
                               "//wsl.localhost/Ubuntu/home/user/proj")
          (wsl-git-command-for "status --short" "C:/Users/user/proj")))
  => (("wsl.exe -d Ubuntu --cd /home/user/proj -- sh -c \"git status --short\""
       . "Ubuntu")
      nil))

(deftest build-wsl-p-test ()
  "build-wsl-p が WSL プロジェクトのディストロを返し、Windows 側では nil"
  (let ((*wsl-project-distro* nil))
    (list (build-wsl-p "//wsl.localhost/Ubuntu/home/user/proj")
          (build-wsl-p "C:/Users/user/proj")))
  => ("Ubuntu" nil))

(deftest build-defined ()
  "build コマンドが定義されている"
  (fboundp 'build)
  => t)

(deftest wsl-resolve-directory-path-test ()
  "wsl-resolve-directory-path がチルダや UNC パスを正しく Linux パスに解決する"
  (list (wsl-resolve-directory-path "~" "Ubuntu")
        (wsl-resolve-directory-path "~/work" "Ubuntu")
        (wsl-resolve-directory-path "/home/user/test" "Ubuntu")
        (wsl-resolve-directory-path "\\\\wsl.localhost\\Ubuntu\\home\\user" "Ubuntu")
        (wsl-resolve-directory-path "//wsl.localhost/Ubuntu/home/user/dir/" "Ubuntu"))
  => ("/home" "/home/work" "/home/user/test" "/home/user" "/home/user/dir/"))

;;; ------------------------------------------------------------------
;;; 8. UNC プレフィックス自動検出 (\\\\wsl.localhost / \\\\wsl$)
;;;
;;; \\\\wsl.localhost は Windows 11 だけにある。Windows 10 では \\\\wsl$ しか
;;; ないので、構築側も両方を試して使える方を選ぶ (パース側は両方受け付ける
;;; のが元々)。*wsl-unc-prefix* は明示指定として残し、nil なら自動検出。

(defun wslt-mock-unc-probe (existing-prefixes thunk)
  "wsl-unc-share-exists-p を、EXISTING-PREFIXES にあるプレフィックスだけ
実在するように差し替えて THUNK を呼ぶ。"
  (let ((orig (and (fboundp 'wsl-unc-share-exists-p)
		   (symbol-function 'wsl-unc-share-exists-p))))
    (unwind-protect
	(progn
	  (setf (symbol-function 'wsl-unc-share-exists-p)
		(lambda (prefix &optional distro)
		  (and (member prefix existing-prefixes :test #'string-equal) t)))
	  (funcall thunk))
      (if orig
	  (setf (symbol-function 'wsl-unc-share-exists-p) orig)
	(fmakunbound 'wsl-unc-share-exists-p)))))

(deftest wsl-unc-prefix-explicit-override ()
  "*wsl-unc-prefix* を明示設定していれば検出せずそれを返す"
  (let ((*wsl-unc-prefix* "\\\\wsl$"))
    (wsl-unc-prefix "Ubuntu"))
  => "\\\\wsl$")

(deftest wsl-unc-prefix-auto-detect-win11 ()
  "自動検出: \\\\wsl.localhost が使えるならそちらを返す (Windows 11)"
  (let ((*wsl-unc-prefix* nil)
	(ed::*wsl-unc-prefix-detected* nil))
    (wslt-mock-unc-probe
     '("\\\\wsl.localhost" "\\\\wsl$")
     (lambda () (wsl-unc-prefix "Ubuntu"))))
  => "\\\\wsl.localhost")

(deftest wsl-unc-prefix-auto-detect-win10 ()
  "自動検出: \\\\wsl.localhost が無く \\\\wsl$ だけあれば \\\\wsl$ を返す (Windows 10)
これまでは *wsl-unc-prefix* を手で設定しないと Windows 10 では
構築される UNC パスが全て存在しない \\\\wsl.localhost になっていた"
  (let ((*wsl-unc-prefix* nil)
	(ed::*wsl-unc-prefix-detected* nil))
    (wslt-mock-unc-probe
     '("\\\\wsl$")
     (lambda () (wsl-unc-prefix "Ubuntu"))))
  => "\\\\wsl$")

(deftest wsl-unc-prefix-auto-detect-fallback ()
  "自動検出: どちらも無ければ Windows 11 側の既定 \\\\wsl.localhost に倒す"
  (let ((*wsl-unc-prefix* nil)
	(ed::*wsl-unc-prefix-detected* nil))
    (wslt-mock-unc-probe
     '()
     (lambda () (wsl-unc-prefix "Ubuntu"))))
  => "\\\\wsl.localhost")

(deftest wsl-unc-prefix-caches-positive-detection ()
  "一度見つけたプレフィックスはキャッシュし、プローブを繰り返さない"
  (let ((*wsl-unc-prefix* nil)
	(ed::*wsl-unc-prefix-detected* nil)
	(calls 0))
    (wslt-mock-unc-probe
     '("\\\\wsl.localhost")
     (lambda ()
       ;; 呼び出し回数を数えるためさらに薄く包む
       (let ((inner (symbol-function 'wsl-unc-share-exists-p)))
	 (setf (symbol-function 'wsl-unc-share-exists-p)
	       (lambda (prefix &optional distro)
		 (incf calls)
		 (funcall inner prefix distro)))
	 (unwind-protect
	     (list (wsl-unc-prefix "Ubuntu")
		   (wsl-unc-prefix "Ubuntu")
		   calls)
	   (setf (symbol-function 'wsl-unc-share-exists-p) inner))))))
  => ("\\\\wsl.localhost" "\\\\wsl.localhost" 1))

(deftest wsl-path-to-windows-auto-prefix ()
  "wsl-path-to-windows は *wsl-unc-prefix* が nil なら検出結果で構築する
Win10 では \\\\wsl$\\Ubuntu\\... が生成される"
  (let ((*wsl-unc-prefix* nil)
	(ed::*wsl-unc-prefix-detected* nil))
    (wslt-mock-unc-probe
     '("\\\\wsl$")
     (lambda () (wsl-path-to-windows "/home/user" "Ubuntu"))))
  => "\\\\wsl$\\Ubuntu\\home\\user")

(deftest wsl-path-to-windows-explicit-prefix-still-wins ()
  "unc-prefix 引数や *wsl-unc-prefix* の明示指定は自動検出に優先する"
  (let ((*wsl-unc-prefix* nil)
	(ed::*wsl-unc-prefix-detected* nil))
    (wslt-mock-unc-probe
     '("\\\\wsl$")
     (lambda ()
       (list (wsl-path-to-windows "/home/user" "Ubuntu" "\\\\wsl.localhost")
	     (let ((*wsl-unc-prefix* "\\\\wsl.localhost"))
	       (wsl-path-to-windows "/home/user" "Ubuntu"))))))
  => ("\\\\wsl.localhost\\Ubuntu\\home\\user"
      "\\\\wsl.localhost\\Ubuntu\\home\\user"))

;;; ------------------------------------------------------------------
;;; 9. モード行の WSL 表示 (modeline セグメント)

(deftest wsl-modeline-segment-shows-distro ()
  "WSL コンテキストのバッファではモード行セグメントが [WSL:<distro>] を返す"
  (let ((buf (get-buffer-create " *wsl-ml-seg*")))
    (unwind-protect
	(save-excursion
	  (set-buffer buf)
	  (setq *wsl-project-distro* "Ubuntu")
	  (ed::modeline-segment-wsl buf))
      (ignore-errors (kill-buffer buf))))
  => "[WSL:Ubuntu]")

(deftest wsl-modeline-segment-nil-on-windows ()
  "Windows コンテキストのバッファでは nil (モード行に何も出ない)"
  (let ((*wsl-project-list* nil)
	(*wsl-distribution* nil)
	(buf (get-buffer-create " *wsl-ml-plain*")))
    (unwind-protect
	(save-excursion
	  (set-buffer buf)
	  (setq *wsl-project-distro* nil)
	  (ed::modeline-segment-wsl buf))
      (ignore-errors (kill-buffer buf))))
  => nil)

(deftest wsl-modeline-segment-registered ()
  ":wsl セグメントが *modeline-segment-alist* と既定の *modeline-segments* に登録されている"
  (list (and (assoc :wsl ed::*modeline-segment-alist*) t)
	(and (member :wsl ed::*modeline-segments*) t))
  => (t t))

;;; ------------------------------------------------------------------
;;; 10. 暗黙の WSL シェルディスパッチ

(deftest wsl-implicit-shell-command-line-wsl ()
  "WSL プロジェクトでは WSL 側シェルを開く wsl.exe コマンドラインを返す"
  (let ((*wsl-project-distro* nil))
    (list (wsl-implicit-shell-command-line "//wsl.localhost/Ubuntu/home/user/proj")
	  (wsl-implicit-shell-command-line "//wsl$/Debian/home/user")))
  => ("wsl.exe -d Ubuntu --cd /home/user/proj"
      "wsl.exe -d Debian --cd /home/user"))

(deftest wsl-implicit-shell-command-line-windows ()
  "Windows 側のディレクトリでは nil (従来どおり *eshell* が使われる)"
  (let ((*wsl-project-distro* nil))
    (wsl-implicit-shell-command-line "C:/Users/user/proj"))
  => nil)

(deftest wsl-implicit-shell-command-line-opt-out ()
  "*wsl-implicit-shell* を nil にすると WSL プロジェクトでも nil (従来の明示動作)"
  (let ((*wsl-implicit-shell* nil)
	(*wsl-project-distro* nil))
    (wsl-implicit-shell-command-line "//wsl.localhost/Ubuntu/home/user/proj"))
  => nil)

(deftest shell-command-for-context-test ()
  "shell-command-for-context は WSL コンテキストでは wsl.exe 行を、
Windows コンテキストでは *eshell* を返す。shell が起動コマンドを
決める唯一の箇所で、build/git と同じ推論 (wsl-project-p) を使う"
  (let ((*wsl-project-list* nil)
	(*wsl-distribution* nil)
	(buf (get-buffer-create " *wsl-shell-ctx*")))
    (unwind-protect
	(save-excursion
	  (set-buffer buf)
	  (setq *wsl-project-distro* nil)
	  (let ((win (shell-command-for-context)))
	    (setq *wsl-project-distro* "Ubuntu")
	    (list (string= win *eshell*)
		  (and (string-matchp "^wsl\\.exe -d Ubuntu"
				      (shell-command-for-context)) t))))
      (ignore-errors (kill-buffer buf))))
  => (t t))

