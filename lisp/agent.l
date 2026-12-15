;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; CLI agent integration for xyzzy (issue #408)
;;;
;;; xyzzy の中で CLI エージェント (claude code など) を pty 端末として
;;; 起動し、編集中のコードからコンテキストを送り、変更差分の確認と
;;; ビルドまでを一連の流れで行うための層。
;;;
;;; 起動側の部品は既存のものを組み合わせる:
;;;   - pty 端末        make-process :terminal t + terminal.l のキーマップ
;;;   - WSL 起動        wsl-project-p / wsl-current-distro / windows-path-to-wsl
;;;   - 差分表示        git-run-command-to-buffer + git-diff-mode
;;;   - プロジェクト    project-current-root
;;;

(provide "agent")

(in-package "editor")

(require "terminal")
(require "project")
(require "git")
(require "wsl")
(require "file-watch")

(export '(*agent-command* *agent-command-list* *agent-file-reference-prefix*
	  *agent-mode-map* *agent-mode-hook*
	  *agent-project-root* *agent-distro* *agent-launched-command*
	  *agent-baseline-tree* *agent-attention*
	  *agent-attention-enabled* *agent-attention-idle-seconds*
	  *agent-attention-min-output-bytes* *agent-attention-poll-interval*
	  agent agent-mode agent-command-line agent-buffer-name
	  agent-buffer-name-for-root
	  agent-file-reference agent-default-command
	  agent-restart-needed-p agent-restart
	  agent-find-buffer agent-send-text agent-send-file
	  agent-send-region agent-send-error agent-diff
	  agent-attention-step agent-attention-tick agent-clear-attention
	  agent-git-snapshot-steps agent-capture-git-snapshot
	  agent-run-git-command agent-wsl-git-command-line
	  agent-baseline-diff-command-args
	  agent-revert-changed toggle-agent-drawer))

;;; ------------------------------------------------------------------
;;; 設定変数

(defvar *agent-command* nil
  "起動する CLI エージェントのコマンドライン文字列。
nil の場合は *agent-command-list* の先頭を使う。
\"claude\" のような単独コマンドのほか、ラッパ経由 (例: \"ax claude\")
もそのまま書ける。")

(defvar *agent-command-list* '("claude")
  "C-u M-x agent で選択できるエージェントコマンドの一覧。")

(defvar *agent-file-reference-prefix* "@"
  "agent-send-file がプロンプトに挿入するときのプレフィックス。
claude code 系の @path 参照に合わせた既定値。")

(defvar *agent-mode-hook* nil
  "agent-mode 起動時のフック")

(defvar *agent-mode-map* nil
  "agent-mode のキーマップ")

(defvar-local *agent-project-root* nil
  "この agent バッファが紐づくプロジェクトルート")

(defvar-local *agent-distro* nil
  "この agent バッファが動いている WSL ディストロ (ネイティブなら nil)")

(defvar-local *agent-launched-command* nil
  "この agent バッファを起動したコマンド文字列。
`agent' が再起動が要るか判断するのに使う (issue #412)")

(defvar-local *agent-baseline-tree* nil
  "agent 起動時の作業ツリーを写した git tree object。
一時 index から write-tree したもので、ユーザの index・HEAD・stash ref は
触らない。git リポジトリでない / 取得に失敗した場合は nil。")

(defvar-local *agent-attention* nil
  "agent が入力待ちか turn を終えた可能性があるとき non-nil。
モード行表示専用のフラグで、値の更新は agent-attention-tick が行う。")

(defvar-local *agent-attention-state* nil
  "agent-attention-step の前回状態。直接触らない。")

(defvar *agent-attention-enabled* t
  "non-nil なら agent バッファの端末出力をポーリングし、注意が要そうな
状態をモード行へ出す。")

(defvar *agent-attention-idle-seconds* 5.0
  "submit 後の出力がこの秒数止まったら turn 終了候補とみなす。
出力の少ない tool 実行中にも当たりうるので、これは heuristic である。")

(defvar *agent-attention-min-output-bytes* 64
  "output-idle 判定で turn とみなす最小出力バイト数。
Enter の echo やプロンプト再描画だけを除外するための閾値。")

(defvar *agent-attention-poll-interval* 1.0
  "agent バッファの端末カウンタを調べる間隔 (秒)。")

(unless *agent-mode-map*
  (setq *agent-mode-map* (make-sparse-keymap))
  (define-key *agent-mode-map* '(#\C-c #\C-c) 'terminal-send-ctrl-c)
  (define-key *agent-mode-map* #\C-v 'terminal-paste)
  (define-key *agent-mode-map* #\S-Insert 'terminal-paste)
  (define-key *agent-mode-map* '(#\C-c #\d) 'agent-diff)
  (define-key *agent-mode-map* '(#\C-c #\r) 'agent-revert-changed))

;; 素の mode-line-format も modeline.l も %M で minor-mode-alist を見るので、
;; ここへ載せるだけで「Agent!」を両方のモード行へ出せる。
(pushnew '(*agent-attention* . "Agent!") *minor-mode-alist* :key #'car)

;;; ------------------------------------------------------------------
;;; コマンドライン構築

(defun agent-default-command ()
  "既定のエージェントコマンドを返す。
*agent-command* が設定されていればそれ、なければ
*agent-command-list* の先頭。"
  (or *agent-command* (car *agent-command-list*)))

(defun agent-command-line (command &key distro dir windows-p)
  "COMMAND を起動するためのコマンドライン文字列を返す。
DISTRO が指定されていれば wsl.exe 経由で WSL 内の login shell
(nvm/fnm 系で ~/.profile 以降に PATH が入る CLI を拾うため) から
起動し、DIR をそのカレントディレクトリにする。
WINDOWS-P は Windows ネイティブ側で実行する場合に non-nil。
どちらでもなければ POSIX の sh から起動する。"
  (cond (distro
	 (format nil "~A -d ~A~A -- bash -lc ~S"
		 (if (boundp '*wsl-command*) *wsl-command* "wsl.exe")
		 distro
		 (if (and dir (plusp (length dir)))
		     (format nil " --cd ~A" dir) "")
		 command))
	(windows-p
	 (format nil "cmd.exe /c ~A" command))
	(t
	 (format nil "sh -lc ~S" command))))

;;; ------------------------------------------------------------------
;;; バッファ名 / プロジェクトとの対応付け

(defun agent-buffer-name (root)
  "プロジェクトルート ROOT に対応する agent バッファ名を返す。
ルートの末尾要素を使い、取れなければ汎用名 *Agent* にする。"
  (let* ((s (map-backslash-to-slash (or root "")))
	 (trimmed (if (and (> (length s) 1) (string-match "/$" s))
		      (subseq s 0 (1- (length s)))
		    s))
	 ;; file-namestring は空文字列にカレントディレクトリの
	 ;; 末尾要素を返すので、空のときは呼ばない。
	 (base (and (plusp (length trimmed))
		    (file-namestring trimmed))))
    (if (and (stringp base) (plusp (length base))
	     (not (string-match "/" base)))
	(format nil "*Agent:~A*" base)
      "*Agent*")))

(defun agent-buffer-name-with-instance (base n)
  "agent バッファ名 BASE に uniquify 風の <N> を付ける。
`*Agent:foo*' は `*Agent:foo<2>*'、`*Agent*' は `*Agent<2>*' にする。"
  (let ((len (length base)))
    (if (and (> len 1) (char= (char base (1- len)) #\*))
	(format nil "~A<~D>*" (subseq base 0 (1- len)) n)
      (format nil "~A<~D>" base n))))

(defun agent-buffer-project-root-p (buffer root)
  "BUFFER が ROOT の agent バッファとして既に紐づいているか。"
  (let ((value (and buffer (buffer-local-value buffer '*agent-project-root*))))
    (and value root (string-equal value root))))

(defun agent-buffer-name-for-root (root)
  "ROOT 用に実際に使う agent バッファ名を返す。
同じ basename の別プロジェクトが既に開かれていると、従来は同じ
`*Agent:<leaf>*' へ吸い込まれて root やプロセスが取り違えられた。衝突した
場合だけ `<2>' 以降を付け、同じ ROOT の既存バッファには従来名を返す。"
  (let ((base (agent-buffer-name root))
	(candidate nil)
	(n 1))
    (setq candidate base)
    (while (let ((buf (find-buffer candidate)))
	     (and buf (not (agent-buffer-project-root-p buf root))))
      (incf n)
      (setq candidate (agent-buffer-name-with-instance base n)))
    candidate))

;;; ------------------------------------------------------------------
;;; ファイル参照

(defun agent--slash-dir (dir)
  "DIR をスラッシュ区切り・末尾 / 付きのディレクトリパスに正規化する。"
  (let ((s (map-backslash-to-slash (or dir ""))))
    (if (or (zerop (length s)) (string-match "/$" s))
	s
      (concat s "/"))))

(defun agent-file-reference (filename root &key distro)
  "FILENAME をエージェントへ渡す参照文字列にする。
ROOT 配下ならルートからの相対パス、外なら絶対パスに
*agent-file-reference-prefix* を付ける。DISTRO が指定されていれば
エージェントは WSL 内にいるので、UNC パスを WSL 側パスへ変換する
(エージェントの cwd は ROOT に対応する WSL 側ディレクトリ)。"
  (let* ((convert (if (and distro (fboundp 'windows-path-to-wsl))
		      #'windows-path-to-wsl
		    #'identity))
	 (path (map-backslash-to-slash (funcall convert filename)))
	 (prefix (agent--slash-dir (funcall convert root)))
	 (ref (if (and (plusp (length prefix))
		       (<= (length prefix) (length path))
		       (string-equal (subseq path 0 (length prefix)) prefix))
		  (subseq path (length prefix))
		path)))
    (concat *agent-file-reference-prefix* ref)))

;;; ------------------------------------------------------------------
;;; git baseline snapshot

(defun agent-command-quote (string)
  "コマンドライン引数を、空白や引用符があるときだけ二重引用符で囲む。
WSL 起動コマンドは shell ではなく wsl.exe の引数列なので、ここでは
Windows 側の最低限の quoting だけを行う。"
  (if (not (string-match "[ \t\"]" string))
      string
    (with-output-to-string (out)
      (write-char #\" out)
      (dotimes (i (length string))
	(let ((ch (char string i)))
	  (when (char= ch #\")
	    (write-char #\\ out))
	  (write-char ch out)))
      (write-char #\" out))))

(defun agent-git-snapshot-steps ()
  "作業ツリー snapshot を作る git 手順 (引数列だけ)。
GIT_INDEX_FILE を一時ファイルへ向けて実行する前提。空 index へ
`add -A' すると、tracked・未 commit・untracked (ignore 以外) を全部含む
その時点の作業ツリーが tree object になる。HEAD や本物の index は読まず、
ユーザの git 状態へも書き込まない (書かれるのは unreachable object だけ)。"
  '("read-tree --empty" "add -A" "write-tree"))

(defun agent-temporary-index-file (distro)
  "GIT_INDEX_FILE に使う一時ファイル名を返す。
WSL 側の git から見える必要があるので、WSL では /tmp 配下の一意名にする。
ネイティブ側は OS の一時ディレクトリへ作る。"
  (if distro
      ;; /tmp は xyzzy プロセス間で共有される。秒と乱数だけだと、同時に
      ;; 起動した 2 プロセスが同じ乱数列の先頭を踏みうるので pid も入れる。
      (format nil "/tmp/xyzzy-agent-index-~D-~D-~D"
	      (si:getpid) (get-universal-time) (random 1000000))
    ;; make-temp-file-name の prefix は 10 文字制限。
    (namestring (make-temp-file-name "xyzzy-ag"))))

(defun agent-wsl-git-command-line (distro linux-root args index-file)
  "WSL 内で git を一時 index 付きで実行するコマンドラインを返す。
shell を挟まず `env' 経由で GIT_INDEX_FILE を渡す。"
  (format nil "~A~A --cd ~A -- env GIT_INDEX_FILE=~A git ~A"
	  (if (boundp '*wsl-command*) *wsl-command* "wsl.exe")
	  (if distro
	      (format nil " -d ~A" (agent-command-quote distro))
	    "")
	  (agent-command-quote linux-root)
	  index-file
	  args))

(defun agent-run-git-command (args root distro index-file)
  "ROOT で git ARGS を 1 回実行し (status output) を返す。
失敗・起動不能も Lisp エラーへせず nil を返す。DISTRO があれば WSL 内の
git を使い、どちらでも GIT_INDEX_FILE は INDEX-FILE に向く。"
  (ignore-errors
    (let ((buf (create-new-buffer " *agent git output*"))
	  (status nil))
      (unwind-protect
	  (progn
	    (setq status
		  (if distro
		      (let ((linux-root (and (fboundp 'windows-path-to-wsl)
					     (windows-path-to-wsl root))))
			(if (not (and linux-root (plusp (length linux-root))))
			    1
			  (wsl-call-process
			   (agent-wsl-git-command-line distro linux-root
						       args index-file)
			   buf)))
		    (call-process (format nil "git ~A" args)
				  :output buf
				  :exec-directory root
				  :environ (list (cons "GIT_INDEX_FILE" index-file))
				  :show :hide
				  :wait t)))
	    (list status
		  (save-excursion
		    (set-buffer buf)
		    (buffer-substring (point-min) (point-max)))))
	(delete-buffer buf)))))

(defun agent-cleanup-git-index-file (index-file distro)
  "一時 index を消す。失敗しても snapshot 処理自体には影響させない。"
  (ignore-errors
    (if distro
	(call-process (format nil "~A~A -- rm -f ~A"
			      (if (boundp '*wsl-command*) *wsl-command* "wsl.exe")
			      (format nil " -d ~A" (agent-command-quote distro))
			      index-file)
		      :output nil :show :hide :wait t)
      (delete-file index-file)))
  nil)

(defun agent-capture-git-snapshot (root distro &key
				       (runner #'agent-run-git-command)
				       (index-file nil index-file-p))
  "ROOT の現在の作業ツリーを git tree object として写し、その object 名を返す。
一時 index へ `read-tree --empty' / `add -A' / `write-tree' を行うので、
HEAD・index・stash ref を変えずに、agent 開始前に既にあった dirty/untracked
の内容まで baseline に含められる。git リポジトリでなければ nil。"
  (let ((index-file (or index-file (agent-temporary-index-file distro)))
	(tree nil)
	(ok t))
    (unwind-protect
	(progn
	  (dolist (args (agent-git-snapshot-steps))
	    (when ok
	      (let ((result (funcall runner args root distro index-file)))
		(if (and result (integerp (first result))
			 (zerop (first result)))
		    (when (string= args "write-tree")
		      (setq tree (string-trim " \t\r\n" (or (second result) ""))))
		  (setq ok nil)))))
	  (and ok
	       tree
	       (plusp (length tree))
	       (string-match "^[0-9A-Fa-f]+$" tree)
	       tree))
      ;; 呼び出し側が index-file を指定したときは、その所有者なので消さない。
      (unless index-file-p
	(agent-cleanup-git-index-file index-file distro)))))

(defun agent-capture-git-snapshot-quietly (root distro)
  "snapshot を取り、失敗時はエラーにせず nil で degrade する。"
  (ignore-errors
    (agent-capture-git-snapshot root distro)))

(defun agent-baseline-diff-command-args (baseline-tree current-tree)
  "2 つの tree object を比較する git diff 引数を返す。
tree 同士なので untracked だったファイルも snapshot に含められ、
起動前からあった内容は agent-era diff に出ない。"
  (format nil "diff --no-ext-diff ~A ~A" baseline-tree current-tree))

;;; ------------------------------------------------------------------
;;; agent の注意状態検出

(defun agent-attention-initial-state (activity)
  "ACTIVITY (output-serial bytes attention input submit) の初期状態を作る。
起動直前・直後に既にあった出力は turn の一部とみなさない。"
  (list :last-output-serial (first activity)
	:last-output-bytes (second activity)
	:last-attention-serial (third activity)
	:last-input-serial (fourth activity)
	:last-submit-serial (fifth activity)
	:tracking-output nil
	:output-burst-bytes 0
	:last-output-time nil
	:attention nil
	:attention-reason nil))

(defun agent-attention-step (state activity now)
  "端末カウンタ ACTIVITY と時刻 NOW から注意状態を 1 歩進める。
ACTIVITY は (output-serial output-bytes attention-serial input-serial
submit-serial)。返り値は plist で、タイマ駆動や端末を持たない batch test
から同じ遷移を確認できるよう副作用は持たない。

明示通知 (BEL / OSC 9/99/777) は入力待ち・完了の意味なので直ちに
:notification にする。それが無い agent 向けには、submit のあと
*agent-attention-min-output-bytes* 以上の出力が続き、
*agent-attention-idle-seconds* 止まったときだけ :idle にする。submit を
要件にするのは、起動時の描画や単なるプロンプト編集で誤爆しないため。"
  (unless state
    (return-from agent-attention-step
      (agent-attention-initial-state activity)))
  (let ((next (copy-list state))
	(output-serial (first activity))
	(output-bytes (second activity))
	(attention-serial (third activity))
	(input-serial (fourth activity))
	(submit-serial (fifth activity)))
    (let ((output-changed
	   (or (/= output-serial (or (getf next :last-output-serial) 0))
	       (/= output-bytes (or (getf next :last-output-bytes) 0))))
	  (input-changed
	   (/= input-serial (or (getf next :last-input-serial) 0)))
	  (submit-changed
	   (/= submit-serial (or (getf next :last-submit-serial) 0)))
	  (notification-changed
	   (/= attention-serial (or (getf next :last-attention-serial) 0))))

      ;; 明示通知は高精度なので idle より優先する。devin は BEL+OSC9+OSC777 を
      ;; 一括で出すため serial は一度に複数進みうるが、状態としては 1 回でよい。
      (when notification-changed
	(setf (getf next :last-attention-serial) attention-serial)
	(setf (getf next :attention) t)
	(setf (getf next :attention-reason) :notification))

      ;; 利用者が何か入力したら、少なくとも通知は見て対応し始めたとみなす。
      ;; submit したときだけ output-idle の追跡を始める。通知と入力が同じ
      ;; poll へ乗ったときは入力を後処理にする。BEL へ 1 秒未満で応答した
      ;; だけなのに通知が残り続ける方が害なので、同時なら「もう見ている」
      ;; 側へ倒す。
      (when input-changed
	(setf (getf next :last-input-serial) input-serial)
	(setf (getf next :last-submit-serial) submit-serial)
	(setf (getf next :attention) nil)
	(setf (getf next :attention-reason) nil)
	;; Enter でない入力 (回答の1文字目や permission prompt の選択) では
	;; 直前の idle 判定へ即座に戻ってはいけない。戻ると、利用者が
	;; 応答を打っている間もモード行が消えず、入力で通知を下げる意味が
	;; 無くなる。新しい turn の追跡は submit が来たときだけ開き直す。
	(setf (getf next :tracking-output) (and submit-changed t))
	(setf (getf next :output-burst-bytes) 0))

      (when output-changed
	(let ((delta (- output-bytes (or (getf next :last-output-bytes) 0))))
	  (when (and (getf next :tracking-output) (plusp delta))
	    (incf (getf next :output-burst-bytes) delta)))
	;; idle 完了と思ったあとで出力が再開したなら、あれは turn の終わり
	;; ではなく無出力時間だった。明示通知は利用者入力か選択まで残す。
	(when (eq (getf next :attention-reason) :idle)
	  (setf (getf next :attention) nil)
	  (setf (getf next :attention-reason) nil))
	(setf (getf next :last-output-serial) output-serial)
	(setf (getf next :last-output-bytes) output-bytes)
	(setf (getf next :last-output-time) now))

      ;; submit 後の出力バーストが止まったときだけ idle 完了候補にする。
      ;; 小さいまま止まったものは echo/再描画として追跡を終える。
      (when (and (getf next :tracking-output)
		 (not output-changed)
		 (getf next :last-output-time)
		 (>= (- now (getf next :last-output-time))
		     *agent-attention-idle-seconds*))
	(if (>= (getf next :output-burst-bytes)
		*agent-attention-min-output-bytes*)
	    (progn
	      (setf (getf next :attention) t)
	      (setf (getf next :attention-reason) :idle)
	      ;; 無出力時間が長い tool 実行では、一度 idle と出したあと
	      ;; 出力が再開し、本当の終了で再び止まる。tracking を残して
	      ;; おかないと、その最後の停止は二度と検出できない。
	      (setf (getf next :tracking-output) t))
	  (progn
	    (setf (getf next :attention) nil)
	    (setf (getf next :tracking-output) nil))))
      next)))

(defun agent-terminal-activity (proc)
  "PROC の端末カウンタをリストで返す。端末でなければ nil。"
  (when (and proc (si:process-terminal-p proc))
    (multiple-value-list (si:terminal-activity proc))))

(defun agent-clear-attention (&optional buffer)
  "BUFFER (省略時はカレント) の agent 注意表示を下げる。"
  (let ((target (or buffer (selected-buffer))))
    (save-excursion
      (set-buffer target)
      (setq *agent-attention* nil)
      (when *agent-attention-state*
	(setf (getf *agent-attention-state* :attention) nil)
	(setf (getf *agent-attention-state* :attention-reason) nil))
      (update-mode-line target)))
  nil)

(defun agent-attention-scan-buffer (buffer)
  "BUFFER の端末カウンタを 1 回調べ、モード行の注意表示を更新する。"
  ;; selected-buffer は先に取る。set-buffer 後に読むと、走査中の
  ;; BUFFER 自身へ変わって「常に選択中」と誤判定する実装がありうるため。
  (let ((visible-buffer (selected-buffer)))
    (save-excursion
      (set-buffer buffer)
      (when (eq buffer-mode 'agent-mode)
	(let* ((proc (buffer-process buffer))
	       (activity (and proc (agent-terminal-activity proc))))
	  (when activity
	    (let ((next (agent-attention-step *agent-attention-state*
					      activity
					      (get-universal-time)))
		  (old *agent-attention*))
	      (setq *agent-attention-state* next)
	      ;; いま見ているバッファでは、わざわざ注意喚起を残さない。
	      ;; 別バッファで作業しているときだけ残るので、通知の主目的
	      ;; (見ていない agent へ戻る) を外さない。
	      (when (and (eq buffer visible-buffer)
			 (getf next :attention))
		(setf (getf next :attention) nil)
		(setf (getf next :attention-reason) nil))
	      (setq *agent-attention* (getf next :attention))
	      (unless (eq old *agent-attention*)
		(update-mode-line buffer))
	      (when (and *agent-attention* (not old))
		(message "~A: agent needs attention (~A)"
			 (buffer-name buffer)
			 (if (eq (getf next :attention-reason) :notification)
			     "notification"
			   "output idle")))))))))
  nil)

(defun agent-attention-tick ()
  "すべての agent バッファの注意状態を 1 周調べる。
1 バッファの端末が壊れていてもタイマ全体を止めない。"
  (when *agent-attention-enabled*
    (dolist (buffer (buffer-list))
      (ignore-errors
	(agent-attention-scan-buffer buffer))))
  nil)

(defun agent-attention-start ()
  "agent 注意状態ポーリングを始める。繰り返し呼んでも timer は 1 つにする。"
  (while (stop-timer 'agent-attention-tick))
  (when *agent-attention-enabled*
    (start-timer *agent-attention-poll-interval* 'agent-attention-tick nil))
  t)

;;; ------------------------------------------------------------------
;;; agent-mode / 起動

(defun agent-mode ()
  "CLI エージェント用のメジャーモード。
端末としてのキー操作は *terminal-map* (マイナーモード) に任せ、
ここには差分確認やバッファ反映への入口だけを置く。"
  (setq mode-name "Agent")
  (setq buffer-mode 'agent-mode)
  (use-keymap *agent-mode-map*)
  (setq need-not-save t)
  (setq auto-save nil)
  (setq kept-undo-information nil)
  (set-buffer-fold-width 80)
  (run-hooks '*agent-mode-hook*))

(defun agent-restart-needed-p (launched requested)
  "LAUNCHED (起動中のコマンド) と REQUESTED (要求されたコマンド) が
異なるときだけ t を返す。どちらかが nil (未起動・コマンド未指定)
なら nil。"
  (and launched requested (not (string-equal launched requested))))

(defun agent (&optional command restart)
  "プロジェクトルートで CLI エージェントを pty 端末として起動する。
WSL プロジェクトでは wsl.exe 経由で WSL 内に、そうでなければ
カレント側で起動する。プレフィックス引数を与えると
*agent-command-list* から起動コマンドを選択できる。
既に agent が動いている場合は、要求コマンドが起動時と同じなら
そのバッファへ接続し、違うなら再起動するか確認する
\(issue #412 -- 以前は要求を見ずに再接続するだけで、
*agent-command* を変えても反映されなかった)。
RESTART が non-nil なら確認せず再起動する。"
  (interactive "P")
  (when (and (interactive-p) command)
    (setq command (completing-read "Agent command: " *agent-command-list*
				   :default (agent-default-command))))
  (let* ((cmd (or command (agent-default-command)))
	 (root (project-current-root))
	 (distro (and (fboundp 'wsl-project-p) (wsl-project-p root)
		      (fboundp 'wsl-current-distro) (wsl-current-distro root)))
	 (buf (get-buffer-create (agent-buffer-name-for-root root))))
    (set-buffer buf)
    (let ((proc (buffer-process buf)))
      (when (and proc (eq (process-status proc) :run))
	(let ((needed (agent-restart-needed-p *agent-launched-command* cmd)))
	  (cond
	   ;; 同じコマンド: 明示 restart でなければ接続するだけ
	   ((and (not needed) (not restart))
	    (switch-to-buffer buf)
	    (return-from agent buf))
	   ;; 別コマンド: restart 指定か対話確認が無ければ接続に留める
	   ((and needed (not restart)
		 (or (not (interactive-p))
		     (not (yes-or-no-p
			   (format nil "~A を実行中です。~A で起動しなおしますか? "
				   *agent-launched-command* cmd)))))
	    (switch-to-buffer buf)
	    (return-from agent buf))
	   ;; ここに来たら再起動が確定なので古いプロセスを止める
	   (t
	    (kill-process proc)
	    (sit-for 0)))))
      (let ((cmdline (agent-command-line
		      cmd :distro distro
		      :dir (and distro (fboundp 'windows-path-to-wsl)
				(windows-path-to-wsl root))
		      :windows-p (featurep :windows-nt))))
	(goto-char (point-max))
	(agent-mode)
	(setq *agent-project-root* root
	      *agent-distro* distro
	      *agent-launched-command* cmd
	      ;; 起動前に取る。agent を先に動かしてからでは、最初の編集が
	      ;; baseline に紛れて review から消えることがある。git 以外では
	      ;; nil に下がるだけで起動自体は止めない。
	      *agent-baseline-tree* (agent-capture-git-snapshot-quietly root distro)
	      *agent-attention* nil
	      *agent-attention-state* nil)
	;; wsl() と同じく :terminal t が要る (issue #250)。
	;; TUI のエージェントは画面を持つ子なので、渡さないと出力が
	;; 素のテキストとしてバッファに入ってしまう。
	(make-process cmdline :output (selected-buffer) :terminal t)
	(let ((new-proc (buffer-process (selected-buffer))))
	  (when (and new-proc (si:process-terminal-p new-proc))
	    (set-minor-mode-map *terminal-map*)))
	(switch-to-buffer buf)))
    buf))

(defun agent-restart ()
  "agent バッファのプロセスを止めて、現在の *agent-command* で
起動しなおす。起動中のバッファまたはプロジェクトの agent
バッファに対して行う。"
  (interactive)
  (let ((buf (agent-find-buffer)))
    (if buf
	(save-excursion
	  (set-buffer buf)
	  (agent nil t))
      (agent))))

;;; ------------------------------------------------------------------
;;; コンテキスト送信 (コードバッファ側から呼ぶ)

(defun agent-find-buffer (&optional root)
  "現在のプロジェクトに対応する agent-mode のバッファを返す。
ルートが一致するものを優先し、なければ agent-mode のバッファの
うち最初に見つかったものを返す。ひとつも無ければ nil。"
  (let ((target (or root (ignore-errors (project-current-root))))
	(fallback nil))
    (dolist (buf (buffer-list))
      (save-excursion
	(set-buffer buf)
	(when (eq buffer-mode 'agent-mode)
	  (if (and *agent-project-root*
		   (string-equal *agent-project-root* target))
	      (return-from agent-find-buffer buf)
	    (unless fallback
	      (setq fallback buf))))))
    fallback))

(defun agent-send-text (text &optional paste)
  "agent バッファのプロセスへ TEXT を送る。
改行を含むか PASTE が non-nil のときは bracketed-paste で送る
(対応している TUI では一塊の入力として扱われる)。それ以外は
プロンプトへのタイプ入力として送るだけで、実行まではしない。"
  (let ((buf (agent-find-buffer)))
    (unless buf
      (error "agent バッファがありません (M-x agent で起動してください)"))
    (let ((proc (buffer-process buf)))
      (unless (and proc (eq (process-status proc) :run))
	(error "agent プロセスが動作していません"))
      ;; Lisp 側からプロンプトへ送った入力は端末のキー forward を通らない。
      ;; 通知を見て操作し始めたことは確かなので、ここで表示を下げる。
      (agent-clear-attention buf)
      (if (and (si:process-terminal-p proc)
	       (or paste (string-match "\n" text)))
	  (si:terminal-paste-string proc text)
	(process-send-string proc text))
      buf)))

(defun agent-send-file (&optional filename)
  "現在のファイルを @path 参照として agent のプロンプトへ挿入する。
プロジェクト内なら相対パス、WSL 上のエージェントには WSL 側パスを送る。"
  (interactive)
  (let* ((file (or filename (get-buffer-file-name)
		   (error "ファイルに関連づいたバッファではありません")))
	 (buf (agent-find-buffer))
	 (distro (and buf (save-excursion
			    (set-buffer buf) *agent-distro*)))
	 (ref (agent-file-reference file
				    (or (and buf (save-excursion
						   (set-buffer buf)
						   *agent-project-root*))
					(project-current-root))
				    :distro distro)))
    (agent-send-text (concat ref " "))
    (message "Sent: ~A" ref)))

(defun agent-send-region (start end)
  "リージョンの内容を agent のプロンプトへ貼り付ける。
複数行でも一塊として扱われるよう bracketed-paste で送る。"
  (interactive "r")
  (agent-send-text (buffer-substring start end) t))

(defun agent-send-error ()
  "カーソルのある行 (compilation や grep のエラー行など) を
agent のプロンプトへ貼り付ける。"
  (interactive)
  (let ((line (save-excursion
		(goto-bol)
		(skip-chars-forward " \t")
		(buffer-substring (point) (progn (goto-eol) (point))))))
    (unless (plusp (length line))
      (error "送信できる行がありません"))
    (agent-send-text line t)
    (message "Sent: ~A" line)))

;;; ------------------------------------------------------------------
;;; 変更のレビュー

(defun agent-diff (&optional arg)
  "agent が加えた変更を git diff で確認する。
agent バッファに baseline がある既定では、起動時 snapshot と今の snapshot
を比較するので、起動前からあった dirty/untracked な変更は混ざらない
(ignore されるファイルは従来どおり対象外)。C-u で baseline を使わず
HEAD との差分、baseline が取れない git 以外/失敗時は従来の作業ツリー diff
へ下がる。"
  (interactive "P")
  (let* ((current-agent-p (eq buffer-mode 'agent-mode))
	 (agent-buf (or (and current-agent-p (selected-buffer))
			(agent-find-buffer)))
	 (root (or (and agent-buf
			(buffer-local-value agent-buf '*agent-project-root*))
		   (project-current-root)))
	 (distro (and agent-buf
		      (buffer-local-value agent-buf '*agent-distro*)))
	 (baseline (and agent-buf
			(buffer-local-value agent-buf '*agent-baseline-tree*)))
	 (current (and (not arg) baseline
		       (agent-capture-git-snapshot-quietly root distro)))
	 (args (cond ((and baseline current)
		      (agent-baseline-diff-command-args baseline current))
		     (arg "diff HEAD")
		     (t "diff")))
	 (buf (git-run-command-to-buffer "*Agent-Diff*" args root nil)))
    (pop-to-buffer buf)
    (git-diff-mode)
    (setq *git-diff-root* root)
    (setq *git-diff-command-args* args)
    ;; tree object は immutable なので、最初の baseline/current 2 つを固定
    ;; コマンドへ閉じると g で更新しても revert 後の状態へ進まない。
    ;; baseline だけを捕捉し、current snapshot は refresh のたびに取り直す。
    (setq *git-diff-command-args-function*
	  (and baseline current
	       (let ((baseline baseline) (root root) (distro distro))
		 #'(lambda ()
		     (let ((now (agent-capture-git-snapshot-quietly root distro)))
		       (and now
			    (agent-baseline-diff-command-args baseline now)))))))
    (goto-char (point-min))
    (when (interactive-p)
      (message (if (and baseline current)
		   "Agent-era diff (baseline snapshot)"
		 "Agent diff (no baseline; pre-existing changes are included)")))
    buf))

(defun agent-revert-changed ()
  "ディスク上で変更されたバッファをいま一度だけ調べる。
通常は file-watch のアイドルポーリングが先に未編集バッファを読み直すので、
このコマンドはタイマを待たずに確かめたいときの手動トリガーとして残す。
編集中 (buffer-modified-p) のものは内容を壊さないよう読み直さず、
黙って飛ばさずに競合一覧へ入れる。

戻り値は読み直したバッファ名のリスト、第 2 値は競合したバッファ名の
リスト。"
  (interactive)
  (multiple-value-bind (reverted conflicts) (file-watch-check-all)
    (when (interactive-p)
      (cond ((and conflicts reverted)
	     (message "reverted: ~{~A~^, ~}; disk conflict (not reverted): ~{~A~^, ~}"
		      reverted conflicts))
	    (conflicts
	     (message "disk conflict (not reverted): ~{~A~^, ~}" conflicts))
	    (reverted
	     (message "reverted: ~{~A~^, ~}" reverted))
	    (t
	     (message "変更されたバッファはありません"))))
    (values reverted conflicts)))

;;; ------------------------------------------------------------------
;;; ドロワー

(defun toggle-agent-drawer ()
  "画面下部のドロワーに agent バッファをトグル表示する。
まだ起動していなければ M-x agent と同じく起動する。"
  (interactive)
  (let* ((existing (agent-find-buffer))
	 (name (or (and existing (buffer-name existing))
		   (agent-buffer-name-for-root
		    (ignore-errors (project-current-root))))))
    (toggle-buffer-drawer
     name
     #'(lambda ()
	 (if existing
	     (switch-to-buffer existing)
	   (agent))))))

;;; ------------------------------------------------------------------
;;; Leader キーへの登録 (leader.l が読み込まれているとき)

(agent-attention-start)

(when (boundp '*leader-map*)
  (defvar *leader-agent-map* (make-sparse-keymap))
  (define-key *leader-agent-map* #\a 'agent)
  (define-key *leader-agent-map* #\A 'agent-restart)
  (define-key *leader-agent-map* #\t 'toggle-agent-drawer)
  (define-key *leader-agent-map* #\f 'agent-send-file)
  (define-key *leader-agent-map* #\r 'agent-send-region)
  (define-key *leader-agent-map* #\e 'agent-send-error)
  (define-key *leader-agent-map* #\d 'agent-diff)
  (define-key *leader-agent-map* #\v 'agent-revert-changed)
  (define-key *leader-agent-map* #\b 'build)
  (define-key *leader-map* #\a *leader-agent-map*)
  (when (fboundp 'which-key-add-description)
    (which-key-add-description *leader-agent-map* "Agent")
    (which-key-add-description 'agent "Start")
    (which-key-add-description 'agent-restart "Restart")
    (which-key-add-description 'toggle-agent-drawer "Drawer")
    (which-key-add-description 'agent-send-file "SendFile")
    (which-key-add-description 'agent-send-region "SendRegion")
    (which-key-add-description 'agent-send-error "SendError")
    (which-key-add-description 'agent-diff "Diff")
    (which-key-add-description 'agent-revert-changed "Revert")
    (which-key-add-description 'build "Build")))
