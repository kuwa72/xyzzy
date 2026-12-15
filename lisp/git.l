;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Simple Git integration for xyzzy
;;;

(provide "git")

(in-package "editor")

(require "project")
(require "diff")

(export '(git-status
	  git-diff
	  git-log
	  git-blame
	  git-status-mode
	  git-diff-mode
	  git-diff-next-hunk
	  git-diff-previous-hunk
	  git-diff-goto-source
	  git-diff-revert-hunk
	  git-diff-refresh
	  *git-status-mode-map*
	  *git-diff-mode-map*))

(defvar *git-status-mode-map* nil)
(unless *git-status-mode-map*
  (setq *git-status-mode-map* (make-sparse-keymap))
  (define-key *git-status-mode-map* #\q 'kill-selected-buffer)
  (define-key *git-status-mode-map* #\g 'git-status)
  (define-key *git-status-mode-map* #\d 'git-diff)
  (define-key *git-status-mode-map* #\l 'git-log)
  (define-key *git-status-mode-map* #\RET 'git-status-open-file))

(defun git-status-mode ()
  (setq mode-name "Git-Status")
  (setq buffer-mode 'git-status-mode)
  (use-keymap *git-status-mode-map*)
  (setq need-not-save t)
  (setq auto-save nil)
  (setq kept-undo-information nil)
  (setq buffer-read-only t))

(defun git-run-command-to-buffer (buffer-name cmd-args &optional dir (translate-paths t))
  "指定ディレクトリで Git コマンドを実行し、出力をバッファに書き込む。
DIR (省略時はプロジェクトルート) が WSL プロジェクトなら
wsl.exe 経由で WSL 側の git を実行する。TRANSLATE-PATHS が non-nil なら
出力中の Linux パスを Windows パスに変換する。diff は本文中のパスらしい
文字列まで patch の一部として壊れてしまうので、呼び出し側で nil にする。"
  (let* ((work-dir (or dir (project-current-root)))
	 (wsl-dispatch (and (fboundp 'wsl-git-command-for)
			    (wsl-git-command-for cmd-args work-dir)))
	 (buf (get-buffer-create buffer-name)))
    (save-excursion
      (set-buffer buf)
      (let ((buffer-read-only nil))
	(erase-buffer buf)
	(if wsl-dispatch
	    (progn
	      ;; :output はファイル名しか取れないので一時ファイル経由
	      ;; で取り込むラッパを使う (wsl.l, issue #402)。
	      (wsl-call-process (car wsl-dispatch) buf)
	      (when translate-paths
		(let ((translated (wsl-translate-log-paths
				   (buffer-substring (point-min) (point-max))
				   (cdr wsl-dispatch))))
		  (erase-buffer buf)
		  (insert translated))))
	  (let ((default-dir (default-directory)))
	    (set-default-directory work-dir)
	    (call-process (format nil "git ~A" cmd-args) :output buf :show :hide)
	    (set-default-directory default-dir)))))
    buf))

(defun git-status (&optional dir)
  "プロジェクトルートで git status を実行し、一覧を表示する。"
  (interactive)
  (let* ((work-dir (or dir (project-current-root)))
	 (buf (git-run-command-to-buffer "*git status*" "status --short --branch" work-dir)))
    (pop-to-buffer buf)
    (git-status-mode)
    (goto-char (point-min))
    (message "Git status for ~A (q:quit, g:refresh, d:diff, l:log, RET:open)" work-dir)))

(defun git-strip-surrounding-quotes (path)
  "PATH の両端の引用符を外す。git が引用したパスの簡易処理。"
  (if (and (>= (length path) 2)
	   (char= (char path 0) #\")
	   (char= (char path (1- (length path))) #\"))
      (subseq path 1 (1- (length path)))
    path))

(defun git-status-path-from-line (line)
  "git status --short の行からパスを取り出す。
rename 行 (`R  old -> new') では移動先を返す。"
  (when (and line (> (length line) 3))
    (let* ((payload (string-trim " " (subseq line 3)))
	   (arrow (and (find #\R (subseq line 0 (min 2 (length line))))
		       (search " -> " payload)))
	   (path (if arrow
		     (subseq payload (+ arrow 4))
		   payload)))
      (git-strip-surrounding-quotes (string-trim " " path)))))

(defun git-relative-path (file root)
  "FILE が ROOT の下なら ROOT からの相対パスを返す。
WSL の git には Windows/UNC の絶対パスを渡せないので、git diff の
pathspec は必ずこの形に寄せる。ROOT 外なら FILE をそのまま返す。"
  (let* ((file-name (namestring file))
	 (root-name (namestring root))
	 (root-noend (if (and (> (length root-name) 0)
			      (member (char root-name (1- (length root-name)))
				      '(#\/ #\\)))
			 (subseq root-name 0 (1- (length root-name)))
		       root-name))
	 (root-len (length root-noend)))
    (substitute #\/ #\\
		(if (and (> (length file-name) root-len)
			 (string-equal root-noend (subseq file-name 0 root-len))
			 (member (char file-name root-len) '(#\/ #\\)))
		    (subseq file-name (1+ root-len))
		  file-name))))

(defun git-status-open-file ()
  "git-status バッファ内のカーソル行のファイルを開く。"
  (interactive)
  (let* ((line (buffer-substring (progn (goto-bol) (point))
				 (progn (goto-eol) (point))))
	 (root (project-current-root)))
    (let ((rel-file (git-status-path-from-line line)))
      (when (and rel-file (not (string= rel-file "")))
	(let ((full-path (merge-pathnames rel-file root)))
	  (when (file-exist-p full-path)
	    (find-file full-path)))))))

(defvar *git-diff-mode-map* nil)
(unless *git-diff-mode-map*
  (setq *git-diff-mode-map* (make-sparse-keymap))
  (define-key *git-diff-mode-map* #\q 'kill-selected-buffer)
  (define-key *git-diff-mode-map* #\n 'git-diff-next-hunk)
  (define-key *git-diff-mode-map* #\p 'git-diff-previous-hunk)
  (define-key *git-diff-mode-map* #\RET 'git-diff-goto-source)
  (define-key *git-diff-mode-map* #\r 'git-diff-revert-hunk)
  (define-key *git-diff-mode-map* #\g 'git-diff-refresh))

(defvar *git-diff-root* nil)
(defvar *git-diff-command-args* nil)
(defvar *git-diff-command-args-function* nil)

(defun git-diff-mode ()
  (setq mode-name "Git-Diff")
  (setq buffer-mode 'git-diff-mode)
  (use-keymap *git-diff-mode-map*)
  (setq need-not-save t)
  (setq auto-save nil)
  (setq kept-undo-information nil)
  (make-local-variable '*git-diff-root*)
  (make-local-variable '*git-diff-command-args*)
  (make-local-variable '*git-diff-command-args-function*)
  (setq buffer-read-only t))

;;; ------------------------------------------------------------------
;;; Hunk navigation, source jump, and single-hunk revert

(defun git-diff-prefix-p (prefix string)
  (and (<= (length prefix) (length string))
       (string= prefix (subseq string 0 (length prefix)))))

(defun git-diff-split-lines (text)
  "TEXT を (start end line) のリストに分ける。start/end は TEXT 内の位置。"
  (let ((lines nil)
	(start 0)
	(len (length text)))
    (dotimes (i len)
      (when (char= (char text i) #\LFD)
	(push (list start (1+ i) (subseq text start i)) lines)
	(setq start (1+ i))))
    (when (< start len)
      (push (list start len (subseq text start len)) lines))
    (nreverse lines)))

(defun git-diff-line-index-at-position (lines pos)
  (let ((result nil)
	(index 0))
    (dolist (line lines)
      (when (and (>= pos (first line)) (< pos (second line)))
	(setq result index))
      (incf index))
    (when (and (null result) lines
	       (>= pos (second (car (last lines)))))
      (setq result (1- (length lines))))
    result))

(defun git-diff-hunk-positions (text)
  "TEXT 中の hunk ヘッダ (`@@') の開始位置リストを返す。"
  (let ((positions nil))
    (dolist (line (git-diff-split-lines text))
      (when (git-diff-prefix-p "@@ " (third line))
	(push (first line) positions)))
    (nreverse positions)))

(defun git-diff-parse-hunk-header (line)
  "`@@ -old,count +new,count @@' を (old-start old-count new-start new-count) に分解する。"
  (when (string-match "^@@ -\\([0-9]+\\)\\(?:,\\([0-9]+\\)\\)? \\+\\([0-9]+\\)\\(?:,\\([0-9]+\\)\\)? @@" line)
    (list (parse-integer (match-string 1))
	  (if (match-string 2) (parse-integer (match-string 2)) 1)
	  (parse-integer (match-string 3))
	  (if (match-string 4) (parse-integer (match-string 4)) 1))))

(defun git-diff-hunk-context-at (text pos)
  "POS を含む hunk の構造を返す。hunk が無ければ nil。"
  (let* ((lines (git-diff-split-lines text))
	 (line-index (git-diff-line-index-at-position lines pos))
	 (line-count (length lines)))
    (when line-index
      (let ((hunk-start nil)
	    (blocked nil)
	    (i line-index))
	(while (and (>= i 0) (not hunk-start) (not blocked))
	  (let ((line (third (nth i lines))))
	    (cond ((git-diff-prefix-p "@@ " line)
		   (setq hunk-start i))
		  ((git-diff-prefix-p "diff --git " line)
		   (setq blocked t))
		  (t
		   (decf i)))))
	(when hunk-start
	  (let ((file-start nil)
		(j hunk-start))
	    (while (and (>= j 0) (not file-start))
	      (if (git-diff-prefix-p "diff --git " (third (nth j lines)))
		  (setq file-start j)
		(decf j)))
	    (when file-start
	      (let ((first-hunk nil)
		    (scan file-start))
		(while (and (< scan line-count) (not first-hunk))
		  (let ((line (third (nth scan lines))))
		    (cond ((git-diff-prefix-p "@@ " line)
			   (setq first-hunk scan))
			  ((and (> scan file-start)
				(git-diff-prefix-p "diff --git " line))
			   (setq scan line-count))
			  (t
			   (incf scan)))))
		(let ((hunk-end (1+ hunk-start))
		      (scan (1+ hunk-start)))
		  (while (< scan line-count)
		    (let ((line (third (nth scan lines))))
		      (if (or (git-diff-prefix-p " " line)
			      (git-diff-prefix-p "+" line)
			      (git-diff-prefix-p "-" line)
			      (git-diff-prefix-p "\\" line))
			  (progn
			    (incf scan)
			    (setq hunk-end scan))
			(setq scan line-count))))
		  (when (and first-hunk (> hunk-end (1+ hunk-start)))
		    (list :lines lines
			  :line-index line-index
			  :file-start file-start
			  :first-hunk first-hunk
			  :hunk-start hunk-start
			  :hunk-end hunk-end)))))))))))

(defun git-diff-irreversible-header-line-p (line)
  "rename/copy は単一 hunk だけを逆適用するとファイル名まで巻き戻すので拒否する。"
  (or (git-diff-prefix-p "rename from " line)
      (git-diff-prefix-p "rename to " line)
      (git-diff-prefix-p "copy from " line)
      (git-diff-prefix-p "copy to " line)
      (git-diff-prefix-p "similarity index " line)
      (git-diff-prefix-p "dissimilarity index " line)))

(defun git-diff-mode-header-line-p (line)
  (or (git-diff-prefix-p "old mode " line)
      (git-diff-prefix-p "new mode " line)))

(defun git-diff-mode-header-type (line prefix)
  "mode 行のオブジェクト種別 (100/120/160 等) を返す。"
  (when (and (git-diff-prefix-p prefix line)
	     (>= (length line) (+ (length prefix) 3)))
    (subseq line (length prefix) (+ (length prefix) 3))))

(defun git-diff-hunk-patch-at (text pos)
  "POS を含む hunk 1 つだけを適用できる unified diff 文字列を返す。
ファイルヘッダは必要なもの (`diff --git', `index', `---', `+++',
new/deleted file mode) を残し、内容 hunk と無関係な chmod だけは
巻き戻さないように old/new mode を外す。rename/copy と
typechange は逆適用の意味が hunk を越えるので nil を返す。"
  (let ((context (git-diff-hunk-context-at text pos)))
    (when context
      (let* ((lines (getf context :lines))
	     (file-start (getf context :file-start))
	     (first-hunk (getf context :first-hunk))
	     (hunk-start (getf context :hunk-start))
	     (hunk-end (getf context :hunk-end)))
	(let ((old-type nil)
	      (new-type nil))
	  (dotimes (offset (- first-hunk file-start))
	    (let ((line (third (nth (+ file-start offset) lines))))
	      (when (git-diff-irreversible-header-line-p line)
		(return-from git-diff-hunk-patch-at nil))
	      (let ((type (git-diff-mode-header-type line "old mode ")))
		(when type (setq old-type type)))
	      (let ((type (git-diff-mode-header-type line "new mode ")))
		(when type (setq new-type type)))))
	  ;; old/new mode は chmod なら削ってよいが、regular file ↔
	  ;; symlink のような typechange まで単一 hunk で戻すのは危険なので拒否する。
	  (when (and old-type new-type (not (string= old-type new-type)))
	    (return-from git-diff-hunk-patch-at nil)))
	(with-output-to-string (out)
	  (dotimes (offset (- first-hunk file-start))
	    (let* ((index (+ file-start offset))
		   (line (nth index lines)))
	      (unless (git-diff-mode-header-line-p (third line))
		(princ (subseq text (first line) (second line)) out))))
	  (dotimes (offset (- hunk-end hunk-start))
	    (let ((line (nth (+ hunk-start offset) lines)))
	      (princ (subseq text (first line) (second line)) out))))))))

(defun git-diff-clean-diff-path (path)
  (let* ((trimmed (string-trim " \t\r" path))
	 (unquoted (git-strip-surrounding-quotes trimmed))
	 (result (if (and (>= (length unquoted) 2)
			  (or (string= (subseq unquoted 0 2) "a/")
			      (string= (subseq unquoted 0 2) "b/")))
		     (subseq unquoted 2)
		   unquoted)))
    (unless (or (string= result "") (string= result "/dev/null"))
      result)))

(defun git-diff-header-path (line prefix)
  (when (git-diff-prefix-p prefix line)
    (git-diff-clean-diff-path (subseq line (length prefix)))))

(defun git-diff-source-location-at (text pos)
  "POS を含む hunk について (relative-file new-line) を返す。"
  (let ((context (git-diff-hunk-context-at text pos)))
    (when context
      (let* ((lines (getf context :lines))
	     (file-start (getf context :file-start))
	     (first-hunk (getf context :first-hunk))
	     (hunk-start (getf context :hunk-start))
	     (line-index (getf context :line-index))
	     (old-path nil)
	     (new-path nil))
	(dotimes (offset (- first-hunk file-start))
	  (let ((line (third (nth (+ file-start offset) lines))))
	    (when (git-diff-header-path line "--- ")
	      (setq old-path (git-diff-header-path line "--- ")))
	    (when (git-diff-header-path line "+++ ")
	      (setq new-path (git-diff-header-path line "+++ ")))))
	(let ((path (or new-path old-path))
	      (counts (git-diff-parse-hunk-header
		       (third (nth hunk-start lines)))))
	  (when (and path counts)
	    (let ((new-line (third counts))
		  (scan (1+ hunk-start)))
	      (while (< scan line-index)
		(let ((line (third (nth scan lines))))
		  (when (or (git-diff-prefix-p " " line)
			    (git-diff-prefix-p "+" line))
		    (incf new-line)))
		(incf scan))
	      (list path (max 1 new-line)))))))))

(defun git-diff-buffer-text ()
  (buffer-substring (point-min) (point-max)))

(defun git-diff-next-hunk ()
  "次の hunk ヘッダへ移動する。"
  (interactive)
  (let ((target nil)
	(pos (point)))
    (dolist (hunk (git-diff-hunk-positions (git-diff-buffer-text)))
      (when (and (null target) (> hunk pos))
	(setq target hunk)))
    (if target
	(goto-char target)
      (message "No next hunk"))))

(defun git-diff-previous-hunk ()
  "前の hunk ヘッダへ移動する。hunk 内ではまずその先頭へ移動する。"
  (interactive)
  (let ((target nil)
	(pos (point)))
    (dolist (hunk (git-diff-hunk-positions (git-diff-buffer-text)))
      (when (< hunk pos)
	(setq target hunk)))
    (if target
	(goto-char target)
      (message "No previous hunk"))))

(defun git-diff-goto-source ()
  "現在の hunk に対応するソースファイルと行へ移動する。"
  (interactive)
  (let ((location (git-diff-source-location-at (git-diff-buffer-text) (point))))
    (unless location
      (message "No source location for this hunk")
      (return-from git-diff-goto-source nil))
    (let* ((root (or *git-diff-root* (project-current-root)))
	   (full-path (merge-pathnames (first location) root))
	   (line (second location)))
      (if (file-exist-p full-path)
	  (progn
	    (find-file full-path)
	    (goto-line line))
	(message "Source file does not exist: ~A" full-path)))))

(defun git-diff-current-command-args ()
  "refresh で実行する diff 引数を返す。
動的な差分は function が現在値を作り、通常は固定文字列をそのまま返す。"
  (if *git-diff-command-args-function*
      (funcall *git-diff-command-args-function*)
    *git-diff-command-args*))

(defun git-diff-refresh ()
  "diff バッファを、作ったときと同じ git diff コマンドで更新する。
*git-diff-command-args-function* があれば毎回それへ聞く。agent の
baseline diff のように、同じ基準へ対する現在値を refresh のたびに
取り直す必要がある表示を、固定文字列へ潰さないためである。"
  (interactive)
  (let ((args (git-diff-current-command-args)))
    (unless (and *git-diff-root* args)
      (message "No git diff command is associated with this buffer")
      (return-from git-diff-refresh nil))
    (let ((pos (point)))
      (git-run-command-to-buffer (buffer-name (selected-buffer))
				 args
				 *git-diff-root*
				 nil)
      (git-diff-mode)
      (goto-char (min pos (point-max))))))

(defun git-diff-write-patch-file (patch)
  "PATCH を BOM 無し UTF-8・LF 改行の一時ファイルに書き、その名前を返す。
with-open-file の文字ストリームは Windows では LF を CRLF に写すので、
CR が patch の行末空白に見えて git apply が拒否する。write-region に
`*eol-lf*' を渡して変換を止める。"
  (let ((file (make-temp-file-name))
	(buf (create-new-buffer " *git apply patch*")))
    (unwind-protect
	(progn
	  (save-excursion
	    (set-buffer buf)
	    (insert patch)
	    (write-region (point-min) (point-max) file nil
			  *encoding-utf8n* *eol-lf*))
	  file)
      (delete-buffer buf))))

(defun git-diff-apply-patch-file (patch-file work-dir)
  "WORK-DIR で `git apply' に PATCH-FILE を標準入力から渡す。
(status . output) ではなく (status output) を返す。"
  (let ((buf (create-new-buffer " *git apply output*"))
	(status nil)
	(output nil)
	(args "apply --reverse --unidiff-zero"))
    (unwind-protect
	(progn
	  (let ((wsl-dispatch (and (fboundp 'wsl-git-command-for)
				   (wsl-git-command-for args work-dir))))
	    (setq status
		  (if wsl-dispatch
		      (wsl-call-process (car wsl-dispatch) buf patch-file)
		    (let ((default-dir (default-directory)))
		      (unwind-protect
			  (progn
			    (set-default-directory work-dir)
			    (call-process (format nil "git ~A" args)
					  :input patch-file
					  :output buf
					  :show :hide
					  :wait t))
			(set-default-directory default-dir))))))
	  (save-excursion
	    (set-buffer buf)
	    (setq output (buffer-substring (point-min) (point-max)))))
      (delete-buffer buf))
    (list status output)))

(defun git-diff-revert-hunk ()
  "現在の hunk だけを working tree で逆適用する。
binary や mode-only の entry には hunk が無いので対象外、rename/copy
entry はファイル名まで戻るため、typechange はファイル種別まで戻るため拒否する。
new/deleted file は逆適用できる。
`--unidiff-zero' を付けるので `git diff -U0' の hunk も対象にできる。

stage/unstage-hunk は index を書き換える操作であり、cockpit のレビュー
loop が見ている working tree とは別物なので、ここでは用意しない。"
  (interactive)
  (let ((patch (git-diff-hunk-patch-at (git-diff-buffer-text) (point))))
    (unless patch
      (message "No reversible text hunk here")
      (return-from git-diff-revert-hunk nil))
    (unless (yes-or-no-p "Revert this hunk in the working tree?")
      (return-from git-diff-revert-hunk nil))
    (let ((patch-file (git-diff-write-patch-file patch)))
      (unwind-protect
	  (let* ((result (git-diff-apply-patch-file
			  patch-file
			  (or *git-diff-root* (project-current-root))))
		 (status (first result))
		 (output (string-trim " \t\r\n" (or (second result) ""))))
	    (if (and status (zerop status))
		(progn
		  (git-diff-refresh)
		  (message "Hunk reverted"))
	      (message "git apply --reverse failed~A~A"
		       (if status (format nil " (~D)" status) "")
		       (if (plusp (length output))
			   (format nil ": ~A" output)
			 ""))))
	(ignore-errors (delete-file patch-file))))))

(defun git-diff (&optional file)
  "Git 差分を表示する。file が指定されていればそのファイル、なければプロジェクト全体。"
  (interactive)
  (let* ((target-file (or file (get-buffer-file-name)))
	 (root (project-current-root))
	 (pathspec (and target-file (git-relative-path target-file root)))
	 (args (if pathspec
		   (format nil "diff -- \"~A\"" pathspec)
		 "diff"))
	 (buf (git-run-command-to-buffer "*git diff*" args root nil)))
    (pop-to-buffer buf)
    (git-diff-mode)
    (setq *git-diff-root* root)
    (setq *git-diff-command-args* args)
    (setq *git-diff-command-args-function* nil)
    (goto-char (point-min))
    (message "Git diff for ~A (n/p:hunks, RET:source, r:revert hunk, g:refresh)"
	     (or target-file root))))

(defun git-log (&optional count)
  "直近のコミットログを表示する。"
  (interactive)
  (let* ((n (or count 50))
	 (root (project-current-root))
	 (buf (git-run-command-to-buffer "*git log*"
					(format nil "log --graph --oneline --decorate -n ~D" n)
					root)))
    (pop-to-buffer buf)
    (setq buffer-read-only t)
    (goto-char (point-min))
    (message "Git log for ~A" root)))

(defun git-blame (&optional file)
  "現在のファイルの git blame を表示する。"
  (interactive)
  (let ((target (or file (get-buffer-file-name))))
    (unless target
      (message "No file associated with current buffer.")
      (return-from git-blame nil))
    (let* ((root (project-current-root))
	   (buf (git-run-command-to-buffer "*git blame*"
					  (format nil "blame -- \"~A\"" target)
					  root)))
      (pop-to-buffer buf)
      (setq buffer-read-only t)
      (goto-char (point-min))
      (message "Git blame for ~A" target))))

;;;
;;; Leader Key への登録
;;;

(when (boundp '*leader-git-map*)
  (define-key *leader-git-map* #\s 'git-status)
  (define-key *leader-git-map* #\d 'git-diff)
  (define-key *leader-git-map* #\l 'git-log)
  (define-key *leader-git-map* #\b 'git-blame)

  (when (fboundp 'which-key-add-description)
    (which-key-add-description 'git-status "Status")
    (which-key-add-description 'git-diff "Diff")
    (which-key-add-description 'git-log "Log")
    (which-key-add-description 'git-blame "Blame")))
