;;; -*- Mode: Lisp; Package: USER; Encoding: utf-8 -*-
;;;
;;; Tests for CLI agent integration (lisp/agent.l, issue #408)
;;;

(require "agent")

(use-package "editor")

;;; ------------------------------------------------------------------
;;; コマンドライン構築 (agent-command-line)

(deftest agent-command-line-wsl ()
  "WSL ディストロ指定時は wsl.exe 経由で login shell から起動する"
  (list (agent-command-line "claude" :distro "Ubuntu"
			    :dir "/home/user/xyzzy")
	(agent-command-line "ax claude" :distro "Debian" :dir "/home/u/p"))
  => ("wsl.exe -d Ubuntu --cd /home/user/xyzzy -- bash -lc \"claude\""
      "wsl.exe -d Debian --cd /home/u/p -- bash -lc \"ax claude\""))

(deftest agent-command-line-wsl-no-dir ()
  "ディレクトリが無い WSL 起動は --cd を付けない"
  (agent-command-line "claude" :distro "Ubuntu" :dir nil)
  => "wsl.exe -d Ubuntu -- bash -lc \"claude\"")

(deftest agent-command-line-windows ()
  "Windows ネイティブ側は cmd.exe /c 経由"
  (agent-command-line "claude" :windows-p t)
  => "cmd.exe /c claude")

(deftest agent-command-line-posix ()
  "POSIX 側は sh -lc 経由"
  (agent-command-line "claude")
  => "sh -lc \"claude\"")

;;; ------------------------------------------------------------------
;;; バッファ名 (agent-buffer-name)

(deftest agent-buffer-name-project ()
  "プロジェクトルートの末尾要素をバッファ名に使う"
  (list (agent-buffer-name "C:/ghq/xyzzy/")
	(agent-buffer-name "C:/ghq/xyzzy")
	(agent-buffer-name "\\\\wsl.localhost\\Ubuntu\\home\\u\\repo\\"))
  => ("*Agent:xyzzy*" "*Agent:xyzzy*" "*Agent:repo*"))

(deftest agent-buffer-name-root ()
  "ルート直下や空なら汎用名にする"
  (list (agent-buffer-name "/")
	(agent-buffer-name ""))
  => ("*Agent*" "*Agent*"))

;;; ------------------------------------------------------------------
;;; ファイル参照 (agent-file-reference)

(deftest agent-file-reference-relative ()
  "プロジェクト内のファイルはルートからの相対パスに @ を付ける"
  (list (agent-file-reference "C:/ghq/xyzzy/lisp/agent.l" "C:/ghq/xyzzy/")
	(agent-file-reference "C:/ghq/xyzzy/lisp/agent.l" "C:/ghq/xyzzy"))
  => ("@lisp/agent.l" "@lisp/agent.l"))

(deftest agent-file-reference-boundary ()
  "ルート名が前方一致するだけの別プロジェクトは相対化しない"
  (agent-file-reference "C:/ghq/xyzzy2/foo.c" "C:/ghq/xyzzy/")
  => "@C:/ghq/xyzzy2/foo.c")

(deftest agent-file-reference-wsl ()
  "WSL 側のエージェントには UNC パスを WSL パスへ変換して渡す"
  (list (agent-file-reference "//wsl.localhost/Ubuntu/home/u/repo/src/a.c"
			      "//wsl.localhost/Ubuntu/home/u/repo/"
			      :distro "Ubuntu")
	(agent-file-reference "//wsl.localhost/Ubuntu/home/u/other/b.c"
			      "//wsl.localhost/Ubuntu/home/u/repo/"
			      :distro "Ubuntu"))
  => ("@src/a.c" "@/home/u/other/b.c"))

(deftest agent-file-reference-prefix ()
  "参照プレフィックスは *agent-file-reference-prefix* で変えられる"
  (let ((*agent-file-reference-prefix* "file:"))
    (agent-file-reference "C:/p/a.c" "C:/p/"))
  => "file:a.c")

;;; ------------------------------------------------------------------
;;; コマンド既定値

(deftest agent-default-command ()
  "既定は *agent-command*、未設定なら *agent-command-list* の先頭"
  (let ((*agent-command* nil)
	(*agent-command-list* '("claude" "devin")))
    (list (agent-default-command)
	  (let ((*agent-command* "ax codex"))
	    (agent-default-command))))
  => ("claude" "ax codex"))

;;; ------------------------------------------------------------------
;;; 定義の存在確認

(deftest agent-definitions-exist ()
  "agent 関連コマンドが定義されている"
  (list (fboundp 'agent)
	(fboundp 'agent-mode)
	(fboundp 'agent-send-file)
	(fboundp 'agent-send-region)
	(fboundp 'agent-send-error)
	(fboundp 'agent-diff)
	(fboundp 'agent-revert-changed)
	(fboundp 'toggle-agent-drawer)
	(fboundp 'agent-find-buffer)
	;; xyzzy の keymapp は keymap そのものを返す (t ではない)
	(and (keymapp *agent-mode-map*) t)
	(boundp '*agent-command*)
	(boundp '*agent-command-list*))
  => (t t t t t t t t t t t t))

;;; ------------------------------------------------------------------
;;; 起動コマンドとの不一致判定 (agent-restart-needed-p, issue #412)

(deftest agent-restart-needed-p-test ()
  "起動中コマンドと要求コマンドが違うときだけ再起動が要る"
  (list (agent-restart-needed-p "claude" "claude")
	(agent-restart-needed-p "claude" "agy")
	(agent-restart-needed-p nil "agy")
	(agent-restart-needed-p "claude" nil)
	(agent-restart-needed-p nil nil))
  => (nil t nil nil nil))

(deftest agent-launched-command-var ()
  "起動コマンド記録用のバッファローカル変数が定義されている。
バッファごとに別の値を持ち、他バッファに漏れないことを確認する。"
  (let ((b1 (create-new-buffer " *agent-lc-1*"))
	(b2 (create-new-buffer " *agent-lc-2*")))
    (unwind-protect
	(progn
	  (save-excursion
	    (set-buffer b1)
	    (setq *agent-launched-command* "claude"))
	  (list (save-excursion (set-buffer b1) *agent-launched-command*)
		(save-excursion (set-buffer b2) *agent-launched-command*)
		(fboundp 'agent-restart)))
      (delete-buffer b1)
      (delete-buffer b2)))
  => ("claude" nil t))

;;; ------------------------------------------------------------------
;;; バッファ名 collision の回避

(deftest agent-buffer-name-for-root-reuses-plain-name ()
  "衝突していないときは従来の *Agent:<leaf>* を使う"
  (let ((buf nil))
    (unwind-protect
	(progn
	  (setq buf (get-buffer-create " *agent-collision-unused*"))
	  (agent-buffer-name-for-root "C:/work/new-project"))
      (when buf (delete-buffer buf))))
  => "*Agent:new-project*")

(deftest agent-buffer-name-for-root-collision ()
  "同名 leaf の別プロジェクトがいるときは <2> 風の suffix で衝突を避ける。
同じプロジェクトの既存バッファには suffix を付けず再接続できる名前を返す。"
  (let ((b1 nil) (b2 nil) (result nil))
    (unwind-protect
	(progn
	  (setq b1 (get-buffer-create "*Agent:repo*"))
	  (save-excursion
	    (set-buffer b1)
	    (setq *agent-project-root* "C:/one/repo"))
	  (setq b2 (get-buffer-create "*Agent:repo<2>*"))
	  (save-excursion
	    (set-buffer b2)
	    (setq *agent-project-root* "C:/two/repo"))
	  (setq result
		(list (agent-buffer-name-for-root "C:/one/repo")
		      (agent-buffer-name-for-root "C:/three/repo"))))
      (when b1 (delete-buffer b1))
      (when b2 (delete-buffer b2)))
    result)
  => ("*Agent:repo*" "*Agent:repo<3>*"))

;;; ------------------------------------------------------------------
;;; agent の注意状態 (output-idle + 明示通知) の状態機械

(defun agent-test-activity (output-serial output-bytes attention-serial
			    input-serial submit-serial)
  (list output-serial output-bytes attention-serial input-serial submit-serial))

(deftest agent-attention-step-initializes-without-attention ()
  "最初の観測は起動前後の出力を基数にするだけで注意状態にしない"
  (let ((state (agent-attention-step nil (agent-test-activity 10 100 0 0 0) 100)))
    (list (getf state :attention)
	  (getf state :last-output-serial)
	  (getf state :last-output-bytes)))
  => (nil 10 100))

(deftest agent-attention-step-explicit-notification ()
  "BEL / OSC 通知は確度が高いので即座に注意状態にし、入力で下げる"
  (let* ((s0 (agent-attention-step nil (agent-test-activity 10 100 0 0 0) 100))
	 (s1 (agent-attention-step s0 (agent-test-activity 10 100 1 0 0) 101))
	 (s2 (agent-attention-step s1 (agent-test-activity 10 100 1 1 0) 102)))
    (list (getf s1 :attention)
	  (getf s1 :attention-reason)
	  (getf s2 :attention)))
  => (t :notification nil))

(deftest agent-attention-step-input-wins-same-poll-notification ()
  "通知と入力が同じ poll に乗ったときは入力済みとみなす。
ポーリングでは順序が分からず、BEL へ素早く応答しただけで通知が残り続ける
方が害なので、同時なら利用者が既に見ている側へ倒す。"
  (let* ((s0 (agent-attention-step nil (agent-test-activity 10 100 0 0 0) 100))
	 (s1 (agent-attention-step s0 (agent-test-activity 10 100 1 1 0) 101)))
    (list (getf s1 :attention)
	  (getf s1 :last-attention-serial)
	  (getf s1 :last-input-serial)))
  => (nil 1 1))

(deftest agent-attention-step-output-idle-after-submit ()
  "submit 後の十分な出力が止まると turn 終了候補になる。
閾値未満の echo だけではならない。"
  (let ((*agent-attention-idle-seconds* 5)
	(*agent-attention-min-output-bytes* 64))
    (let* ((s0 (agent-attention-step nil (agent-test-activity 1 10 0 0 0) 100))
	   (s1 (agent-attention-step s0 (agent-test-activity 1 10 0 1 1) 101))
	   (s2 (agent-attention-step s1 (agent-test-activity 2 200 0 1 1) 102))
	   (s3 (agent-attention-step s2 (agent-test-activity 2 200 0 1 1) 106))
	   (s4 (agent-attention-step s3 (agent-test-activity 2 200 0 1 1) 108)))
      (list (getf s2 :attention)
	    (getf s3 :attention)
	    (getf s4 :attention)
	    (getf s4 :attention-reason))))
  => (nil nil t :idle))

(deftest agent-attention-step-small-output-is-not-a-turn ()
  "submit 直後の小さな echo やプロンプト再描画だけでは完了表示しない"
  (let ((*agent-attention-idle-seconds* 5)
	(*agent-attention-min-output-bytes* 64))
    (let* ((s0 (agent-attention-step nil (agent-test-activity 1 10 0 0 0) 100))
	   (s1 (agent-attention-step s0 (agent-test-activity 1 10 0 1 1) 101))
	   (s2 (agent-attention-step s1 (agent-test-activity 2 30 0 1 1) 102))
	   (s3 (agent-attention-step s2 (agent-test-activity 2 30 0 1 1) 108)))
      (list (getf s3 :attention)
	    (getf s3 :tracking-output))))
  => (nil nil))

(deftest agent-attention-step-requires-submit ()
  "submit を見ていない出力だけではアイドル完了とみなさない。
これで起動時の描画や shell っぽい出力量の誤爆を抑える。"
  (let ((*agent-attention-idle-seconds* 5)
	(*agent-attention-min-output-bytes* 64))
    (let* ((s0 (agent-attention-step nil (agent-test-activity 1 10 0 0 0) 100))
	   (s1 (agent-attention-step s0 (agent-test-activity 2 500 0 0 0) 101))
	   (s2 (agent-attention-step s1 (agent-test-activity 2 500 0 0 0) 108)))
      (getf s2 :attention)))
  => nil)

(deftest agent-attention-step-new-output-cancels-idle-attention ()
  "idle 判定後に出力が再開したら、それは未完だったので表示を下げる"
  (let ((*agent-attention-idle-seconds* 5)
	(*agent-attention-min-output-bytes* 64))
    (let* ((s0 (agent-attention-step nil (agent-test-activity 1 10 0 0 0) 100))
	   (s1 (agent-attention-step s0 (agent-test-activity 1 10 0 1 1) 101))
	   (s2 (agent-attention-step s1 (agent-test-activity 2 200 0 1 1) 102))
	   (s3 (agent-attention-step s2 (agent-test-activity 2 200 0 1 1) 108))
	   (s4 (agent-attention-step s3 (agent-test-activity 3 260 0 1 1) 109)))
      (list (getf s3 :attention)
	    (getf s4 :attention))))
  => (t nil))

(deftest agent-attention-step-second-idle-after-resumed-output ()
  "長い無出力時間で一度 idle と出ても、出力再開後の最後の停止を拾える。
拾えないと、時間のかかる tool 実行がある turn ほど完了表示が残らない。"
  (let ((*agent-attention-idle-seconds* 5)
	(*agent-attention-min-output-bytes* 64))
    (let* ((s0 (agent-attention-step nil (agent-test-activity 1 10 0 0 0) 100))
	   (s1 (agent-attention-step s0 (agent-test-activity 1 10 0 1 1) 101))
	   (s2 (agent-attention-step s1 (agent-test-activity 2 200 0 1 1) 102))
	   (s3 (agent-attention-step s2 (agent-test-activity 2 200 0 1 1) 108))
	   (s4 (agent-attention-step s3 (agent-test-activity 3 260 0 1 1) 109))
	   (s5 (agent-attention-step s4 (agent-test-activity 3 260 0 1 1) 115)))
      (list (getf s3 :attention)
	    (getf s4 :attention)
	    (getf s5 :attention))))
  => (t nil t))

(deftest agent-attention-step-non-submit-input-does-not-rearm-idle ()
  "idle 表示を入力で下げたあと、submit 無しの入力では同じ停止へ即座に戻らない。
戻ると回答を打ち始めてもモード行が消えず、入力で通知を下げる意味が無い。"
  (let ((*agent-attention-idle-seconds* 5)
	(*agent-attention-min-output-bytes* 64))
    (let* ((s0 (agent-attention-step nil (agent-test-activity 1 10 0 0 0) 100))
	   (s1 (agent-attention-step s0 (agent-test-activity 1 10 0 1 1) 101))
	   (s2 (agent-attention-step s1 (agent-test-activity 2 200 0 1 1) 102))
	   (s3 (agent-attention-step s2 (agent-test-activity 2 200 0 1 1) 108))
	   (s4 (agent-attention-step s3 (agent-test-activity 2 200 0 2 1) 109))
	   (s5 (agent-attention-step s4 (agent-test-activity 2 200 0 2 1) 120)))
      (list (getf s3 :attention)
	    (getf s4 :attention)
	    (getf s5 :attention))))
  => (t nil nil))

;;; ------------------------------------------------------------------
;;; git baseline snapshot

(deftest agent-temporary-index-file-test ()
  "snapshot 用一時 index 名を実際に作れる。
WSL 側は /tmp の一意名、ネイティブ側は OS 一時ディレクトリの実ファイル。"
  (let ((wsl-name (editor::agent-temporary-index-file "Ubuntu"))
	(native-name (editor::agent-temporary-index-file nil)))
    (unwind-protect
	(list (and (string-match "^/tmp/xyzzy-agent-index-[0-9]+-[0-9]+-[0-9]+$"
				 wsl-name)
		   t)
	      (and (file-exist-p native-name) t))
      (ignore-errors (delete-file native-name))))
  => (t t))

(deftest agent-git-snapshot-steps-order ()
  "snapshot は空の temporary index から全作業ツリーを書き込む。
HEAD や index を触らず、未コミット/未追跡の既存内容も baseline に含める。"
  (agent-git-snapshot-steps)
  => ("read-tree --empty" "add -A" "write-tree"))

(deftest agent-capture-git-snapshot-with-fake-runner ()
  "snapshot 手順を順に実行し、write-tree の tree object 名を返す"
  (let ((calls nil))
    (flet ((runner (args root distro index-file)
	     (push (list args root distro index-file) calls)
	     (list 0 (if (string= args "write-tree") "abc123\n" ""))))
      (list (agent-capture-git-snapshot "C:/repo" nil
					:runner #'runner
					:index-file "IDX")
	    (reverse calls))))
  => ("abc123"
      (("read-tree --empty" "C:/repo" nil "IDX")
       ("add -A" "C:/repo" nil "IDX")
       ("write-tree" "C:/repo" nil "IDX"))))

(deftest agent-capture-git-snapshot-stops-on-failure ()
  "git リポジトリでない / git add が失敗した場合は nil に degrade する"
  (let ((calls nil))
    (flet ((runner (args root distro index-file)
	     (push args calls)
	     (if (string= args "add -A")
		 (list 128 "not a git repository")
	       (list 0 ""))))
      (list (agent-capture-git-snapshot "C:/repo" nil
					:runner #'runner
					:index-file "IDX")
	    (reverse calls))))
  => (nil ("read-tree --empty" "add -A")))

(deftest agent-baseline-diff-command-args-test ()
  "baseline tree と現在 snapshot tree を直接比較する diff 引数を作る"
  (agent-baseline-diff-command-args "111aaa" "222bbb")
  => "diff --no-ext-diff 111aaa 222bbb")

(deftest agent-wsl-git-command-line-test ()
  "WSL では一時 index を env で渡し、WSL 内 git をプロジェクトで実行する"
  (let ((*wsl-command* "wsl.exe"))
    (agent-wsl-git-command-line "Ubuntu" "/home/u/repo"
				"write-tree" "/tmp/xyzzy-agent-test-index"))
  => "wsl.exe -d Ubuntu --cd /home/u/repo -- env GIT_INDEX_FILE=/tmp/xyzzy-agent-test-index git write-tree")

;;; ------------------------------------------------------------------
;;; 変更済みバッファの revert (agent-revert-changed)

(deftest agent-revert-changed ()
  "ディスク上で変更された未編集バッファが再読み込みされる"
  ;; make-temp-file-name はファイル自体を作成するのでそのまま使う
  (let* ((file (make-temp-file-name))
	 (buf nil)
	 (result nil))
    (unwind-protect
	(progn
	  (with-open-file (s file :direction :output :if-exists :supersede)
	    (princ "version-1\n" s))
	  (find-file file)
	  (setq buf (get-file-buffer file))
	  ;; エージェントが外部で書き換えた状況を再現する。
	  ;; modtime 比較なので確実に未来の時刻を置く。
	  (with-open-file (s file :direction :output :if-exists :supersede)
	    (princ "version-2\n" s))
	  (set-file-write-time file (+ (get-universal-time) 60))
	  (agent-revert-changed)
	  (save-excursion
	    (set-buffer buf)
	    (setq result (buffer-substring (point-min) (point-max)))))
      (when buf (delete-buffer buf))
      (ignore-errors (delete-file file)))
    result)
  => "version-2\n")

(deftest agent-revert-changed-surfaces-conflicts ()
  "編集中バッファは黙って飛ばさず、競合一覧に入れて返す"
  (let* ((file (make-temp-file-name))
	 (buf nil)
	 (result nil))
    (unwind-protect
	(progn
	  (with-open-file (s file :direction :output :if-exists :supersede)
	    (princ "version-1\n" s))
	  (find-file file)
	  (setq buf (get-file-buffer file))
	  (with-open-file (s file :direction :output :if-exists :supersede)
	    (princ "version-2\n" s))
	  (set-file-write-time file (+ (get-universal-time) 60))
	  (save-excursion
	    (set-buffer buf)
	    (goto-char (point-min))
	    (insert "local\n"))
	  (multiple-value-bind (reverted conflicts) (agent-revert-changed)
	    (setq result
		  (list (not (and (member (buffer-name buf) reverted
					  :test #'string=) t))
			(and (member (buffer-name buf) conflicts
				     :test #'string=) t)
			(save-excursion
			  (set-buffer buf)
			  (string= (buffer-substring (point-min) (point-max))
				   "local\nversion-1\n"))))))
      (when buf (delete-buffer buf))
      (ignore-errors (delete-file file)))
    result)
  => (t t t))
