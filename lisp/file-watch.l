;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; ファイルの外部変更をアイドル時にポーリングする。
;;;
;;; xyzzy には OS のファイル監視が無く、外部変更はウィンドウへフォーカスが
;;; 戻ったときとバッファを切り替えたときだけ `verify-visited-file-modtime'
;;; で調べていた。エージェントが端末の中でファイルを書き換える間は xyzzy
;;; 自身にフォーカスがあるのが普通なので、この 2 つだけでは何も起きない。
;;;
;;; ここでは OS 依存の watcher を足さず、既存の modtime 比較を間欠的に
;;; 呼ぶ。1 回のチェックはファイルバッファ 1 つにつき stat 1 回で、
;;; 再帰的なディレクトリ走査はしない。既定間隔は Emacs の auto-revert と
;;; 同じ 5 秒。WSL の UNC パスでは stat が 9P 越しになるので、開いている
;;; バッファが多い環境では *file-watch-interval* を 15〜30 秒へ上げる。
;;; 逆に間隔を短くすると 9P へ意味もなく負荷を掛けるので、既定より下げる
;;; 必要があるかは計測してからにする。
;;;
;;; 動作は Emacs の auto-revert-mode に寄せる:
;;;
;;;   * エディタ内で未編集なら、黙ってディスクから読み直す
;;;   * エディタ内でも編集中なら、内容は一切触らず競合として残す
;;;
;;; `verify-visited-file-modtime' が `:auto' のバッファでも、ポーリング側は
;;; 編集中の内容を捨てない。`:auto' は従来どおりフォーカス復帰やバッファ
;;; 切り替えでの確認省略として残し、打鍵の裏で進む自動処理だけは安全側に
;;; 寄せる。
;;;
;;; 競合はモード行の minor-mode 表示に `DiskConflict' を出し、最初に
;;; 見つけた周回でメッセージにも出す。読み直しをユーザへ尋ねないのは、
;;; アイドル時のポーリングでモーダルを出すと打鍵を横取りするため。
;;; 削除されたファイルは `verify-visited-file-modtime' が従来どおり
;;; 「変更なし」とみなすので、ここでも扱わない。
;;;
;;; タイマ駆動そのものはバッチテストできない (ユニットテストは中身の
;;; `file-watch-check-buffer' / `file-watch-check-all' を直接呼ぶ)。
;;; 対話部分は次を手動で確かめる:
;;;
;;;   1. xyzzy でファイルを開き、フォーカスを保ったまま外部から書き換える
;;;   2. 5 秒以上打鍵せずに待ち、未編集バッファなら内容が変わることを見る
;;;   3. 別のファイルを xyzzy 内で編集してから外部でも書き換え、同じく待つ
;;;   4. 内容が残ったままモード行に DiskConflict が出て、echo area にも
;;;      競合メッセージが出ることを見る
;;;   5. M-x file-watch-mode でバッファを外せることを見る

(provide "file-watch")

(in-package "editor")

(export '(*file-watch-enabled* *file-watch-interval*
	  file-watch-mode file-watch-conflict
	  file-watch-check-buffer file-watch-check-all
	  file-watch-start file-watch-stop global-file-watch-mode))

(defvar *file-watch-enabled* t
  "non-nil ならアイドル時にファイルバッファの外部変更をポーリングする。")

(defvar *file-watch-interval* 5.0
  "外部変更を調べる間隔 (秒)。
打鍵ごとに遅延し直すので、連続入力中は stat を打たない。WSL UNC 上の
バッファが多いときは 15〜30 秒へ上げると 9P への負荷を下げられる。")

(defvar-local file-watch-mode t
  "このバッファを外部変更ポーリングの対象にするか。")

(defvar-local file-watch-conflict nil
  "このバッファで、エディタ内の編集とディスク上の変更が競合しているか。
モード行へ出すだけのフラグなので直接設定せず、解決には保存か revert を使う。")

;; 素の mode-line-format もリッチモード行も %M を通るので、minor-mode-alist
;; に載せるだけで両方に出る。C++ の書式指定子を増やす必要はない。
(pushnew '(file-watch-conflict . "DiskConflict")
	 *minor-mode-alist* :key #'car)

(defun file-watch-watchable-p (buffer)
  "BUFFER がポーリング対象か。
`verify-visited-file-modtime' の nil は tail-f が使っている既存の
バッファ単位の opt-out なので、ここでも同じ意味で尊重する。"
  (and (get-buffer-file-name buffer)
       (buffer-local-value buffer 'file-watch-mode)
       (buffer-local-value buffer 'verify-visited-file-modtime)))

(defun file-watch-clear-conflict (buffer)
  "BUFFER の競合表示を下げる。表示が変わったときだけモード行を更新する。"
  (when (buffer-local-value buffer 'file-watch-conflict)
    (save-excursion
      (set-buffer buffer)
      (setq file-watch-conflict nil))
    (update-mode-line buffer))
  nil)

(defun file-watch-mark-conflict (buffer)
  "BUFFER を競合状態にする。今回新しく付いたときだけ non-nil を返す。"
  (let ((newp (not (buffer-local-value buffer 'file-watch-conflict))))
    (when newp
      (save-excursion
	(set-buffer buffer)
	(setq file-watch-conflict t))
      (update-mode-line buffer))
    newp))

(defun file-watch-revert-quietly (buffer)
  "未編集の BUFFER を読み直す。読めなければ nil。
エンコーディング推定やロックファイル処理で失敗したバッファ 1 つのせいで
ポーリング全体が止まらないように、ここではエラーを飲む。失敗したものは
次の周回でまた試す。"
  (save-excursion
    (set-buffer buffer)
    (ignore-errors
      (revert-buffer)
      t)))

(defun file-watch-check-buffer (buffer)
  "BUFFER の外部変更を 1 回だけ調べる。
戻り値は :reverted / :conflict / nil。第 2 値は、その競合表示を今回
新しく付けたか。未編集バッファは自動で読み直し、編集中バッファは
内容に触れず競合へ進める。"
  (when (file-watch-watchable-p buffer)
    (if (verify-visited-file-modtime buffer)
	(progn
	  (file-watch-clear-conflict buffer)
	  (values nil nil))
      (if (buffer-modified-p buffer)
	  (values :conflict (file-watch-mark-conflict buffer))
	(if (file-watch-revert-quietly buffer)
	    (progn
	      (file-watch-clear-conflict buffer)
	      (values :reverted nil))
	  (values nil nil))))))

(defun file-watch-check-all ()
  "すべてのファイルバッファを 1 周調べる。
第 1 値に読み直したバッファ名、第 2 値に競合しているバッファ名を返す。
未編集バッファの読み直しではメッセージを出さない。競合は新規分だけを
1 行にまとめて出す (バッファごとに message すると最後の 1 件しか残らない)。"
  (let ((reverted nil)
	(conflicts nil)
	(new-conflicts nil))
    (dolist (buffer (buffer-list))
      (multiple-value-bind (status new-conflict-p)
	  (file-watch-check-buffer buffer)
	(case status
	  (:reverted
	   (push (buffer-name buffer) reverted))
	  (:conflict
	   (push (buffer-name buffer) conflicts)
	   (when new-conflict-p
	     (push (buffer-name buffer) new-conflicts))))))
    (setq reverted (nreverse reverted)
	  conflicts (nreverse conflicts)
	  new-conflicts (nreverse new-conflicts))
    (when new-conflicts
      (message "Disk conflict (buffer modified; not reverted): ~{~A~^, ~}"
	       new-conflicts))
    (values reverted conflicts)))

(defun file-watch-schedule ()
  "次のポーリングを 1 回だけ予約する。
`*post-command-hook* からも呼ばれ、入力が続いている間は期限を先へ延ばす。
これにより stat を打つのは入力が止まったアイドル時に限定する。"
  (while (stop-timer 'file-watch-tick))
  (when (and *file-watch-enabled*
	     (numberp *file-watch-interval*)
	     (plusp *file-watch-interval*))
    (start-timer *file-watch-interval* 'file-watch-tick t))
  t)

(defun file-watch-tick ()
  "タイマから呼ばれるポーリング driver。
次回を自分で予約し直す。`*post-command-hook*' が打鍵のたびに期限を
張り直すので、連続入力中は発火しない。"
  (when *file-watch-enabled*
    (file-watch-check-all)
    (file-watch-schedule)))

(defun file-watch-start ()
  "外部変更ポーリングを始める。通常は起動時に自動で呼ばれる。"
  (interactive)
  (when *file-watch-enabled*
    (add-hook '*post-command-hook* 'file-watch-schedule)
    (file-watch-schedule))
  t)

(defun file-watch-stop ()
  "外部変更ポーリングを止める。"
  (interactive)
  (delete-hook '*post-command-hook* 'file-watch-schedule)
  (while (stop-timer 'file-watch-tick))
  t)

(defun global-file-watch-mode (&optional (arg nil sv))
  "外部変更ポーリングの有効・無効を切り替える。
バッファ単位で外すときは `file-watch-mode' を使う。"
  (interactive "p")
  (setq *file-watch-enabled*
	(if sv
	    (if (integerp arg) (not (minusp arg)) arg)
	  (not *file-watch-enabled*)))
  (if *file-watch-enabled*
      (file-watch-start)
    (file-watch-stop))
  (when (interactive-p)
    (message "global file-watch-mode ~A"
	     (if *file-watch-enabled* "enabled" "disabled")))
  *file-watch-enabled*)

(defun file-watch-mode (&optional (arg nil sv))
  "カレントバッファを外部変更ポーリングの対象にするか切り替える。"
  (interactive "p")
  (toggle-mode 'file-watch-mode arg sv)
  (unless file-watch-mode
    (setq file-watch-conflict nil)
    (update-mode-line (selected-buffer)))
  file-watch-mode)

(file-watch-start)
