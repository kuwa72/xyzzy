;;; -*- Mode: Lisp; Package: USER; Encoding: utf-8 -*-
;;;
;;; dx-probe.l -- developer-experience capability probe.
;;;
;;; 10 言語のサンプルプロジェクト (misc/dx-probe/samples/) に対して、
;;; xyzzy が実際に何をできるかを機械的に調べ、1 チェック 1 行の構造化
;;; 出力を出す:
;;;
;;;   DXPROBE|lang=java|cap=error-jump|ctx=windows|status=pass|evidence="..."
;;;
;;; status は pass / fail / skip。evidence は短い根拠 (着地点の行番号、
;;; 解決されたビルドコマンド、見つかったツール等)。出力は diff 可能な
;;; 固定順なので、実行ごとの変化がそのまま regressoin 検出になる。
;;;
;;; 環境変数:
;;;   DX_PROBE_CTX         コンテキスト名 ("windows" / "wsl" / 省略時 "local")
;;;   DX_PROBE_ROOT        samples/ の xyzzy から開ける絶対パス
;;;                        (省略時は cwd からの相対で misc/dx-probe/samples)
;;;   DX_PROBE_LINUX_ROOT  同じ場所の Linux パス (wsl コンテキストで
;;;                        wsl.exe 経由のコマンドを組み立てるのに使う)
;;;   DX_PROBE_DISTRO      wsl.exe -d に渡すディストロ名 (既定 Ubuntu)
;;;   DX_PROBE_LIVE        "1" ならコンパイラがあれば実際に走らせ、
;;;                        その出力を error-jump の入力に使う
;;;
;;; 使い方:
;;;   xyzzy-batch -q -load misc/dx-probe.l          (XYZZYHOME から)
;;;   tools/dx-probe-run.sh                          (Windows 実機 2 コンテキスト)
;;;
;;; DX_PROBE_CTX がセットされているときだけ probe を実行して終了する。
;;; 未セットで load した場合は関数定義だけ行う (unittest から使うため)。

(require "errors")
(require "project")
(require "lsp")

(use-package "editor")

;;; ------------------------------------------------------------------
;;; 言語テーブル
;;;
;;; :subdir     samples/ 以下のプロジェクトディレクトリ
;;; :srcfile    プロジェクト内のエラー入りソース (相対)
;;; :ext        拡張子 (auto-mode-alist の照合に使う)
;;; :mode       期待されるメジャーモードシンボル
;;; :mode-require  mode の autoload が無い場合に require するファイル名
;;; :keywords   ソース内にあり、色付け対象であるべきトークン
;;; :fixture    fixtures/ 内のコンパイラ出力 (@FILE@ はソースの絶対パス)
;;; :expect-line 上の出力が示す行番号 (= ジャンプ後にいるべき行)
;;; :tools      ツールチェーンの実行ファイル名
;;; :build      このエコシステムの正しいビルドコマンドの prefix
;;; :live       live コンパイルのコマンドテンプレート
;;;             (@FILE@ = ソース絶対パス, @DIR@ = プロジェクト dir)
;;; :lsp        この言語の一般的な LSP サーバの実行ファイル名

(defvar *dx-langs*
  '((java
     :subdir "java" :srcfile "src/main/java/demo/Main.java" :ext "java"
     :mode java-mode :keywords ("public" "class" "static")
     :fixture "java.txt" :expect-line 5
     :tools ("javac" "mvn") :build "mvn"
     :live "javac -d out @FILE@"
     :lsp "jdtls")
    (kotlin
     :subdir "kotlin" :srcfile "src/main/kotlin/Main.kt" :ext "kt"
     :mode kotlin-mode :keywords ("fun" "val")
     :fixture "kotlin.txt" :expect-line 2
     :tools ("kotlinc" "gradle") :build "gradle"
     :live "kotlinc @FILE@ -d out"
     :lsp "kotlin-language-server")
    (scheme
     :subdir "scheme" :srcfile "hello.ss" :ext "ss"
     :mode scheme-mode :keywords ("define")
     :fixture "scheme.txt" :expect-line 5
     :tools ("scheme" "chez") :build "scheme"
     :lsp nil)
    (lisp
     :subdir "lisp" :srcfile "sample.l" :ext "l"
     :mode lisp-mode :keywords ("defun")
     :fixture nil :expect-line 4       ; エラー出力は live (xyzzy 自身) のみ
     :tools ("xyzzy") :build "xyzzy"
     :lsp nil)
    (clojure
     :subdir "clojure" :srcfile "src/demo.clj" :ext "clj"
     :mode clojure-mode :keywords ("defn" "ns")
     :fixture "clojure.txt" :expect-line 6
     :tools ("clojure" "lein") :build "lein"
     :lsp "clojure-lsp")
    (rust
     :subdir "rust" :srcfile "src/main.rs" :ext "rs"
     :mode rust-mode :keywords ("fn" "let")
     :fixture "rust.txt" :expect-line 4
     :tools ("rustc" "cargo") :build "cargo"
     :live "rustc @FILE@ -o out.exe"
     :lsp "rust-analyzer")
    (typescript
     :subdir "typescript" :srcfile "src/index.ts" :ext "ts"
     :mode typescript-mode :keywords ("function")
     :fixture "typescript.txt" :expect-line 4
     :tools ("tsc" "npm") :build "npm"
     :live "tsc @FILE@ --noEmit"
     :lsp "typescript-language-server")
    (php
     :subdir "php" :srcfile "hello.php" :ext "php"
     :mode php-mode :keywords ("function" "echo")
     :fixture "php.txt" :expect-line 4
     :tools ("php") :build "php"
     :live "php -l @FILE@"
     :lsp "intelephense")
    (ruby
     :subdir "ruby" :srcfile "hello.rb" :ext "rb"
     :mode ruby-mode :keywords ("def" "end")
     :fixture "ruby.txt" :expect-line 4
     :tools ("ruby") :build "ruby"
     :live "ruby @FILE@"
     :lsp "solargraph")
    (python
     :subdir "python" :srcfile "hello.py" :ext "py"
     :mode python-mode :keywords ("def" "print")
     :fixture "python.txt" :expect-line 4
     :tools ("python" "python3") :build "python"
     :live "python @FILE@"
     :lsp "pylsp")))

;;; ------------------------------------------------------------------
;;; 小道具

(defun dx-env (name)
  (let ((v (si:getenv name)))
    (and v (plusp (length v)) v)))

(defun dx-samples-root ()
  (or (dx-env "DX_PROBE_ROOT")
      (merge-pathnames "misc/dx-probe/samples" (cwd))))

(defun dx-join (&rest parts)
  (let ((s (car parts)))
    (dolist (p (cdr parts))
      (setq s (concatenate 'string
			   (if (and (plusp (length s))
				    (not (member (char s (1- (length s))) '(#\/ #\\))))
			       (concatenate 'string s "/")
			     s)
			   p)))
    s))

(defun dx-read-file (path)
  (with-open-file (in path :direction :input)
    (let ((lines nil))
      (loop
	(let ((l (read-line in nil nil)))
	  (unless l (return))
	  (push l lines)))
      ;; CR を落とす。Windows 上で fixture を読むと CR が残る。
      (mapcar #'(lambda (l) (string-trim " \t\r" l)) (nreverse lines)))))

(defun dx-read-file-text (path)
  (let ((s ""))
    (dolist (l (dx-read-file path))
      (setq s (concatenate 'string s l "\n")))
    s))

(defun dx-file (path)
  "path を forward slash 形式に正規化する。
substitute-string は置換回数を第 2 値で返すので、let で第 1 値だけに
絞る (複数値がそのまま返ると => 比較のテストが壊れる)。"
  (let ((s (substitute-string path "\\\\" "/")))
    s))

;;; ------------------------------------------------------------------
;;; 出力

(defvar *dx-rows* nil)

(defun dx-row (lang cap status evidence)
  (let ((ctx (or (dx-env "DX_PROBE_CTX") "local")))
    (push (list lang cap ctx status evidence) *dx-rows*)
    (format *standard-output* "DXPROBE|lang=~A|cap=~A|ctx=~A|status=~A|evidence=\"~A\"~%"
	    lang cap ctx status evidence)))

;;; ------------------------------------------------------------------
;;; cap: mode -- auto-mode-alist とモード関数の存在

(defun dx-probe-mode (lang spec)
  (let* ((ext (getf (cdr spec) :ext))
	 (mode (getf (cdr spec) :mode))
	 (entry (find ext *auto-mode-alist*
		      :key #'car
		      :test #'(lambda (ext re)
				(and (string-match re (concatenate 'string "x." ext))
				     t)))))
    (require-mode-safely spec)
    (cond ((and entry (fboundp mode))
	   (dx-row lang "mode" "pass"
		   (format nil "~A -> ~A" ext (cdr entry))))
	  ((fboundp mode)
	   (dx-row lang "mode" "fail"
		   (format nil "~A defined but no auto-mode-alist entry for .~A" mode ext)))
	  (entry
	   (dx-row lang "mode" "fail"
		   (format nil "auto-mode-alist says ~A but it is not defined" (cdr entry))))
	  (t
	   (dx-row lang "mode" "fail"
		   (format nil "no mode and no auto-mode-alist entry for .~A" ext))))))

(defun require-mode-safely (spec)
  "モードの autoload は lisp/defs.l にあるものだけ。無い言語は
fboundp が nil のまま返る = probe の結果そのもの。"
  spec
  nil)

;;; ------------------------------------------------------------------
;;; cap: syntax -- 色付けの仕組みが実際にソースのトークンに食いつくか
;;;
;;; 描画結果は Lisp から読めないので、core が色付けに使うのと同じ判定を
;;; こちらでなぞる:
;;;   regexp-keyword-list  -> scan-buffer が hit するか
;;;   keyword-hash-table   -> gethash-region が hit するか
;;;   tree-sitter          -> 文法が登録され dll があるか

(defun dx-syntax-regexp-hit-p ()
  "regexp-keyword-list のどれかがバッファのどこかに hit するか。
javascript-mode のように regexp 側が補助 (矢印関数や template literal
だけ) で本体系は keyword-hash-table、というモードがあるので、これは
あくまで並列の片方として使う。"
  (if (not (and (boundp 'regexp-keyword-list)
		regexp-keyword-list))
      nil
    (let ((hit nil))
      (dolist (k regexp-keyword-list)
	(save-excursion
	  (goto-char (point-min))
	  (when (ignore-errors (scan-buffer (car k) :regexp t))
	    (setq hit t)
	    (return))))
      hit)))

(defun dx-syntax-keyword-hit-p (keyword)
  "バッファの中の KEYWORD が色付け対象になるか。
keyword-hash-table 方式: core が色付けに使うのと同じ gethash で引く
(etc/ のキーワードファイルは小写)。regexp-keyword-list 方式はトークン
単位の granularity を持たないので、バッファのどこかに hit すれば
色が付くものとして並列で判定する。"
  (or (and (boundp 'keyword-hash-table)
	   keyword-hash-table
	   (or (ignore-errors (gethash keyword keyword-hash-table))
	       (ignore-errors (gethash (string-downcase keyword)
				       keyword-hash-table))))
      (dx-syntax-regexp-hit-p)))

(defun dx-probe-syntax (lang spec project-dir)
  (let* ((src (dx-join project-dir (getf (cdr spec) :srcfile)))
	 (mode (getf (cdr spec) :mode))
	 (keywords (getf (cdr spec) :keywords)))
    (if (not (fboundp mode))
	(dx-row lang "syntax" "skip" "no mode")
      (let ((buf (create-new-buffer " *dx-probe-syntax*")))
	(unwind-protect
	    (save-excursion
	      (set-buffer buf)
	      (insert-file-contents src)
	      (funcall mode)
	      (let* ((mech (cond ((and (and (boundp 'regexp-keyword-list)
					    regexp-keyword-list)
				       (and (boundp 'keyword-hash-table)
					    keyword-hash-table))
				  "regexp-keyword-list+keyword-hash-table")
				 ((and (boundp 'regexp-keyword-list)
				       regexp-keyword-list)
				  "regexp-keyword-list")
				 ((and (boundp 'keyword-hash-table)
				       keyword-hash-table)
				  "keyword-hash-table")
				 (t nil)))
		     (hits nil)
		     (misses nil))
		(if (null mech)
		    (dx-row lang "syntax" "fail"
			    (format nil "~A active but neither keyword mechanism armed"
				    mode))
		  (progn
		    (dolist (kw keywords)
		      (goto-char (point-min))
		      (if (scan-buffer kw)
			  (if (dx-syntax-keyword-hit-p kw)
			      (push kw hits)
			    (push kw misses))
			(push (concatenate 'string "absent:" kw) misses)))
		    (cond ((and hits (null misses))
			   (dx-row lang "syntax" "pass"
				   (format nil "~A decorates ~{~A~^,~}" mech (reverse hits))))
			  (hits
			   (dx-row lang "syntax" "pass"
				   (format nil "~A decorates ~{~A~^,~} but not ~{~A~^,~}"
					   mech (reverse hits) (reverse misses))))
			  (t
			   (dx-row lang "syntax" "fail"
				   (format nil "~A armed but no keyword decorated (~{~A~^,~})"
					   mech (reverse misses)))))))))
	  (ignore-errors
	    (set-buffer-modified-p nil buf)
	    (delete-buffer buf)))))))

;;; ------------------------------------------------------------------
;;; cap: build / build-out-of-box

(defun dx-probe-build (lang spec project-dir)
  (let* ((expect (getf (cdr spec) :build))
	 (cmd (project-default-build-command project-dir))
	 (config (project-read-build-config project-dir))
	 (source (cond ((find "*compile-command*" config
			      :key #'(lambda (c) (symbol-name (car c)))
			      :test #'string=)
			"build.l")
		       ((string= cmd "make") "fallback")
		       (t "compile-command"))))
    (if (and (plusp (length cmd))
	     (string-match (concatenate 'string "^" expect) cmd))
	(dx-row lang "build" "pass"
		(format nil "~A (via ~A)" cmd source))
      (dx-row lang "build" "fail"
	      (format nil "resolves to '~A' (via ~A), want '~A'" cmd source expect)))))

(defun dx-probe-build-out-of-box (lang spec project-dir)
  "モード起動だけで *compile-command* が正しくなるか (build.l 無しの DX)。"
  (let* ((src (dx-join project-dir (getf (cdr spec) :srcfile)))
	 (mode (getf (cdr spec) :mode))
	 (expect (getf (cdr spec) :build)))
    (if (not (fboundp mode))
	(dx-row lang "build-out-of-box" "skip" "no mode")
      (let ((buf (create-new-buffer " *dx-probe-build*")))
	(unwind-protect
	    (save-excursion
	      (set-buffer buf)
	      (insert-file-contents src)
	      ;; バッファにファイル名を持たせる。実際の利用では
	      ;; find-file 経由で必ずファイル名があるのに、ここで
	      ;; 名無しバッファにするとモードがプロジェクトマーカ
	      ;; (Cargo.toml 等) を見に行けず、実機と違う結果になる
	      ;; (issue #449)。
	      (set-buffer-file-name src)
	      (funcall mode)
	      (let ((cmd (and (boundp 'ed::*compile-command*)
			      ed::*compile-command*)))
		(cond ((and (stringp cmd)
			    (string-match (concatenate 'string "^" expect) cmd))
		       (dx-row lang "build-out-of-box" "pass" cmd))
		      (cmd
		       (dx-row lang "build-out-of-box" "fail"
			       (format nil "mode sets '~A', want '~A'" cmd expect)))
		      (t
		       (dx-row lang "build-out-of-box" "fail"
			       "mode does not set *compile-command*")))))
	  (ignore-errors
	    (set-buffer-modified-p nil buf)
	    (delete-buffer buf)))))))

;;; ------------------------------------------------------------------
;;; cap: error-jump -- コンパイラ出力を errors.l に食わせて着地点を見る

(defun dx-fixture-text (spec abs-src)
  (let* ((fname (getf (cdr spec) :fixture))
	 (root (dx-samples-root))
	 (path (and fname (dx-join root ".." "fixtures" fname))))
    ;; samples の隣の fixtures。root 末尾が samples なので ".." で一つ上。
    (when (and path (file-exist-p path))
      (substitute-string (dx-read-file-text path) "@FILE@" (dx-file abs-src)))))

(defun dx-parse-error-text (text)
  "TEXT を *compilation* に入れて build-error-list し、最初のエラーを
visit する。(buffer-name line) か nil を返す。

**cwd を保存・復元する。** xyzzy は find-file で開いたファイルの
ディレクトリへプロセスの cwd を同期するので、エラーを visit すると
cwd がサンプルプロジェクトの中に残る。このままだと後続のテストが
spawn する子プロセスがそこから起動して壊れる。"
  (let ((comp (get-buffer-create " *dx-compilation*"))
	(saved-cwd (cwd))
	(saved-buffer (selected-buffer)))
    (unwind-protect
	(progn
	  ;; build-error-list は save-excursion の動的スコープではなく
	  ;; **selected-buffer** を見る (errors.l)。バッチではウィンドウが
	  ;; 1 つなので、素の set-buffer で切り替えると selected になる
	  ;; (errors-tests.l と同じやり方)。
	  (set-buffer comp)
	  (setq buffer-read-only nil)
	  (erase-buffer comp)
	  (insert text)
	  (goto-char (point-min))
	  (setq ed::*error-list* nil
		ed::*rerror-list* nil
		ed::*error-buffer* nil
		ed::*last-error* nil)
	  (ed::build-error-list)
	  (when (ed::next-error)
	    (list (buffer-name (selected-buffer))
		  (current-line-number)
		  (and (get-buffer-file-name (selected-buffer))
		       (dx-file (get-buffer-file-name (selected-buffer)))))))
      ;; 掃除のどれかがエラーで死んでも cwd だけは戻す。バッチでは
      ;; delete-other-windows が通らないことがあり、これが後に来ると
      ;; chdir まで届かない (unittest で実際に起きた)。
      ;; **バッファも戻す。** 子プロセスの cwd はプロセスの cwd ではなく
      ;; カレントバッファのディレクトリから取られるので、cwd だけ戻しても
      ;; エラーを visit したバッファが残っていると子はそこから起動する
      ;; (process-command-line--* が 16 件落ちた)。
      (ignore-errors
	(when (and saved-buffer (not (deleted-buffer-p saved-buffer)))
	  (set-buffer saved-buffer)))
      (ignore-errors (chdir saved-cwd))
      (ignore-errors
	(setq ed::*error-list* nil
	      ed::*rerror-list* nil
	      ed::*error-buffer* nil
	      ed::*last-error* nil)
	(delete-other-windows)
	(delete-buffer comp))
      (ignore-errors (chdir saved-cwd)))))

(defun dx-live-compile (spec project-dir abs-src)
  "コンパイラがあれば実際に走らせてその出力を返す。なければ nil。"
  (when (dx-env "DX_PROBE_LIVE")
    (let ((tmpl (getf (cdr spec) :live))
	  (tool (car (getf (cdr spec) :tools))))
      (when (and tmpl tool (dx-tool-available-p tool))
	(let* ((ctx (or (dx-env "DX_PROBE_CTX") "local"))
	       (linux-root (dx-env "DX_PROBE_LINUX_ROOT"))
	       (cmd (substitute-string
		     (substitute-string tmpl "@FILE@" (dx-file abs-src))
		     "@DIR@" (dx-file project-dir)))
	       (full (if (and (equal ctx "wsl") linux-root)
			 ;; wsl コンテキスト: ファイルは Linux 側にあるので
			 ;; コマンドも wsl.exe 経由で Linux パスに読み替える。
			 (format nil "wsl.exe -d ~A -- sh -c \"cd ~A && ~A\""
				 (or (dx-env "DX_PROBE_DISTRO") "Ubuntu")
				 (dx-wsl-linux-path project-dir linux-root)
				 (dx-wsl-linux-command cmd linux-root))
		       cmd))
	       )
	  (multiple-value-bind (rc out) (dx-call-process-capture full)
	    rc
	    (or out "")))))))

(defun dx-wsl-linux-path (win-path linux-root)
  "wsl コンテキストで xyzzy 向けの UNC パスから Linux パスを引き直す。
DX_PROBE_ROOT (xyzzy 形式) の部分を DX_PROBE_LINUX_ROOT で置き換える。"
  (let ((root (dx-file (dx-samples-root))))
    (if (and (>= (length win-path) (length root))
	     (string= (subseq win-path 0 (length root)) root))
	(concatenate 'string linux-root (subseq win-path (length root)))
      win-path)))

(defun dx-wsl-linux-command (cmd linux-root)
  ;; コマンド文字列の途中にパスが来るので、先頭マッチではなく全置換。
  (substitute-string (dx-file cmd) (dx-file (dx-samples-root)) linux-root))

(defun dx-lisp-self-compile (abs-src)
  "lisp のコンパイラは xyzzy 自身: byte-compile-file を実際に走らせ、
エラーメッセージを返す。これは DX_PROBE_LIVE に関係なく常に live
(ツールチェーンがプロセス内にいる)。コンパイルが通ってしまったら nil。
エラーの行番号が実測できるよう、ファイル名は絶対パスで渡す。"
  (require "compile")
  (handler-case
      (progn
	(byte-compile-file abs-src)
	;; 通ってしまった。汚さないよう .lc を消す。
	(ignore-errors (delete-file (concatenate 'string abs-src "c")))
	nil)
    (condition (e)
      (format nil "~A" e))))

(defun dx-probe-error-jump (lang spec project-dir)
  (let* ((abs-src (dx-join project-dir (getf (cdr spec) :srcfile)))
	 (expect-line (getf (cdr spec) :expect-line))
	 (live (ignore-errors
		 (if (eq lang 'lisp)
		     (dx-lisp-self-compile abs-src)
		   (dx-live-compile spec project-dir abs-src))))
	 (text (if (and live (plusp (length live)))
		   live
		 (dx-fixture-text spec abs-src)))
	 (origin (cond ((and live (plusp (length live))) "live")
		       (live "fixture(live-empty)")
		       (t "fixture"))))
    (cond ((null text)
	   (dx-row lang "error-jump" "skip" "no fixture and no live output"))
	  (t
	   (let ((landing (dx-parse-error-text text)))
	     (cond ((null landing)
		    (dx-row lang "error-jump" "fail"
			    (format nil "~A: no error parsed from output" origin)))
		   ((and (eql (cadr landing) expect-line)
			 (caddr landing)
			 (string-match (getf (cdr spec) :srcfile) (caddr landing)))
		    (dx-row lang "error-jump" "pass"
			    (format nil "~A: lands on line ~A of ~A"
				    origin (cadr landing) (car landing))))
		   (t
		    (dx-row lang "error-jump" "fail"
			    (format nil "~A: lands on ~A line ~A, want line ~A"
				    origin (car landing) (cadr landing) expect-line)))))))))

;;; ------------------------------------------------------------------
;;; cap: lsp-registration / lsp-server / toolchain

(defun dx-mode-name-string (mode)
  (string-downcase (symbol-name mode)))

(defun dx-probe-lsp-registration (lang spec)
  (let* ((mode (getf (cdr spec) :mode)))
    (if (not (fboundp mode))
	(dx-row lang "lsp-registration" "skip" "no mode")
      ;; *lsp-default-servers* のキーはモード名文字列 ("python-mode" 等)
      (let ((entry (assoc (dx-mode-name-string mode) *lsp-default-servers*
			  :test #'string-equal)))
	(if entry
	    (dx-row lang "lsp-registration" "pass" (cdr entry))
	  (dx-row lang "lsp-registration" "fail"
		  (format nil "~A not in *lsp-default-servers*" (dx-mode-name-string mode))))))))

(defun dx-capture-file ()
  "コマンド出力の退避先。実機 Windows では call-process のバッファ捕捉が
**空を返す** (Wine では動く。 rc は正しいのに出力パイプが届かない)。
ファイル捕捉は正しく動くので、一時ファイル経由にする。"
  (let ((tmp (or (dx-env "TEMP") (dx-env "TMP"))))
    (dx-join (if (and tmp (file-exist-p tmp)) tmp (cwd)) "dx-probe-capture.out")))

(defun dx-call-process-capture (cmd)
  "CMD を実行し、(values 終了コード 出力文字列) を返す。
出力はファイル経由 (上記の Windows 実機問題の回避)。"
  (let ((f (dx-capture-file)))
    (ignore-errors (delete-file f))
    (let ((rc (ignore-errors
		(call-process cmd :output f :error f :wait t :show :hide))))
      (values rc
	      (and (file-exist-p f)
		   (ignore-errors (dx-read-file-text f)))))))

(defun dx-tool-available-p (tool)
  "コンテキストに応じたシェルで TOOL を探す。
windows コンテキストでは xyzzy 自身が Windows なので call-process その
まま (where)。wsl コンテキストでも xyzzy は Windows 上にいるので、
Linux 側のツールは wsl.exe 経由で探す。"
  (let* ((ctx (or (dx-env "DX_PROBE_CTX") "local"))
	 (cmd (if (equal ctx "wsl")
		  ;; call-process はシェルを通さないのでリダイレクトは
		  ;; 書けない (書くと which の引数になり、見つからない
		  ;; プログラム扱いで終了コードが落ちる)。
		  (format nil "wsl.exe -d ~A -- which ~A"
			  (or (dx-env "DX_PROBE_DISTRO") "Ubuntu") tool)
		(format nil "where ~A" tool)))
	 )
    (multiple-value-bind (rc out) (dx-call-process-capture cmd)
      (and (integerp rc) (zerop rc)
	   ;; where.exe は見つからなくても 0 を返すことがある
	   ;; (Wine)。パスが出力されていなければ無いものとする。
	   (stringp out) (plusp (length out))))))

(defun dx-probe-toolchain (lang spec)
  (let ((found nil) (missing nil))
    (dolist (tool (getf (cdr spec) :tools))
      (if (dx-tool-available-p tool)
	  (push tool found)
	(push tool missing)))
    (cond ((null (getf (cdr spec) :tools))
	   (dx-row lang "toolchain" "skip" "no tools defined"))
	  ((and found (null missing))
	   (dx-row lang "toolchain" "pass"
		   (format nil "found: ~{~A~^,~}" (reverse found))))
	  (found
	   (dx-row lang "toolchain" "pass"
		   (format nil "found: ~{~A~^,~} missing: ~{~A~^,~}"
			   (reverse found) (reverse missing))))
	  (t
	   (dx-row lang "toolchain" "fail"
		   (format nil "missing: ~{~A~^,~}" (reverse missing)))))))

(defun dx-probe-lsp-server (lang spec)
  (let ((server (getf (cdr spec) :lsp)))
    (cond ((null server)
	   (dx-row lang "lsp-server" "skip" "no canonical server defined"))
	  ((dx-tool-available-p server)
	   (dx-row lang "lsp-server" "pass" (format nil "~A found" server)))
	  (t
	   (dx-row lang "lsp-server" "fail" (format nil "~A not on PATH" server))))))

;;; ------------------------------------------------------------------
;;; ドライバ

(defun dx-probe-language (spec)
  (let* ((lang (car spec))
	 (project-dir (dx-join (dx-samples-root) (getf (cdr spec) :subdir))))
    (format *standard-output* "=== dx-probe ~A in ~A ===~%" lang project-dir)
    (handler-case (dx-probe-mode lang spec)
      (condition (e) (dx-row lang "mode" "fail" (format nil "probe error: ~A" e))))
    (handler-case (dx-probe-syntax lang spec project-dir)
      (condition (e) (dx-row lang "syntax" "fail" (format nil "probe error: ~A" e))))
    (handler-case (dx-probe-build lang spec project-dir)
      (condition (e) (dx-row lang "build" "fail" (format nil "probe error: ~A" e))))
    (handler-case (dx-probe-build-out-of-box lang spec project-dir)
      (condition (e) (dx-row lang "build-out-of-box" "fail" (format nil "probe error: ~A" e))))
    (handler-case (dx-probe-error-jump lang spec project-dir)
      (condition (e) (dx-row lang "error-jump" "fail" (format nil "probe error: ~A" e))))
    (handler-case (dx-probe-lsp-registration lang spec)
      (condition (e) (dx-row lang "lsp-registration" "fail" (format nil "probe error: ~A" e))))
    (handler-case (dx-probe-toolchain lang spec)
      (condition (e) (dx-row lang "toolchain" "fail" (format nil "probe error: ~A" e))))
    (handler-case (dx-probe-lsp-server lang spec)
      (condition (e) (dx-row lang "lsp-server" "fail" (format nil "probe error: ~A" e))))))

(defun dx-probe-run ()
  (dolist (spec *dx-langs*)
    (dx-probe-language spec))
  (format *standard-output* "=== dx-probe done ===~%"))

;;; エントリポイント。DX_PROBE_CTX があるときだけ実行する
;;; (unittest は関数だけ使う)。
(setq *post-startup-hook*
      #'(lambda ()
	  (setq *standard-output* *terminal-io*)
	  (when (dx-env "DX_PROBE_CTX")
	    (dx-probe-run)
	    (kill-xyzzy 0))))
