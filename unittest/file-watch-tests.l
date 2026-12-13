;;; -*- Mode: Lisp; Package: USER; Encoding: utf-8 -*-
;;;
;;; lisp/file-watch.l のテスト。
;;;
;;; タイマそのものは対話セッションの入力ループに乗るので、ここでは
;;; 「外部変更を見つけたときの中身」を直接呼んで確かめる。

(require "file-watch")

(use-package "editor")

(defun file-watch-test-write (file text)
  (with-open-file (s file :direction :output :if-exists :supersede
		     :if-does-not-exist :create)
    (princ text s)))

(defun file-watch-test-rewrite-external (file text)
  "エージェントがエディタの外で FILE を書き換えた状態を作る。
modtime 比較なので、ファイルシステムの分解能に関係なく変わるよう
確実に未来の時刻を置く。"
  (file-watch-test-write file text)
  (set-file-write-time file (+ (get-universal-time) 60)))

(defmacro with-file-watch-test-buffer ((buf) &body body)
  "一時ファイルを開いたバッファ BUF を作って BODY を実行し、後で消す。
外部変更を作るときは BODY の中で (get-buffer-file-name BUF) を使う。"
  (let ((file (gensym)))
    `(let ((,file (make-temp-file-name))
	   (,buf nil))
       (unwind-protect
	    (progn
	      (file-watch-test-write ,file "version-1\n")
	      (find-file ,file)
	      (setq ,buf (get-file-buffer ,file))
	      ,@body)
	 (when ,buf
	   (ignore-errors (delete-buffer ,buf)))
	 (ignore-errors (delete-file ,file))))))

(setf (get 'with-file-watch-test-buffer 'lisp-indent-hook) 1)

(defun file-watch-test-rewrite-buffer-external (buf text)
  (file-watch-test-rewrite-external (get-buffer-file-name buf) text))

(defun file-watch-test-member-p (buf names)
  (and (member (buffer-name buf) names :test #'string=) t))

(defun file-watch-test-content (buf)
  (save-excursion
    (set-buffer buf)
    (buffer-substring (point-min) (point-max))))

(deftest file-watch-reverts-unmodified-buffer ()
  "ディスク上で変わった未編集バッファは自動で読み直される"
  (with-file-watch-test-buffer (buf)
    (file-watch-test-rewrite-buffer-external buf "version-2\n")
    (multiple-value-bind (reverted conflicts) (file-watch-check-all)
      (list (file-watch-test-member-p buf reverted)
	    (not (file-watch-test-member-p buf conflicts))
	    (string= (file-watch-test-content buf) "version-2\n")
	    (not (buffer-modified-p buf)))))
  => (t t t t))

(deftest file-watch-marks-conflict-without-reverting ()
  "編集中バッファが外部でも変わったときは読み直さず、競合表示にする"
  (with-file-watch-test-buffer (buf)
    (file-watch-test-rewrite-buffer-external buf "version-2\n")
    (save-excursion
      (set-buffer buf)
      (goto-char (point-min))
      (insert "local\n"))
    (multiple-value-bind (reverted conflicts) (file-watch-check-all)
      (list (not (file-watch-test-member-p buf reverted))
	    (file-watch-test-member-p buf conflicts)
	    (string= (file-watch-test-content buf) "local\nversion-1\n")
	    (save-excursion
	      (set-buffer buf)
	      (and file-watch-conflict t)))))
  => (t t t t))

(deftest file-watch-clears-conflict-after-modtime-is-resolved ()
  "保存や手動 revert で modtime が一致し直したら競合表示を下げる"
  (with-file-watch-test-buffer (buf)
    (file-watch-test-rewrite-buffer-external buf "version-2\n")
    (save-excursion
      (set-buffer buf)
      (insert "local\n"))
    (file-watch-check-buffer buf)
    ;; ここでは「ユーザが保存して解決した」後状態を、保存ダイアログを
    ;; 出さずに作る。update-visited-file-modtime は save-buffer と同じく
    ;; バッファの記録している modtime を現在のファイルへ進める。
    (update-visited-file-modtime buf)
    (file-watch-check-buffer buf)
    (save-excursion
      (set-buffer buf)
      (not file-watch-conflict)))
  => non-nil)

(deftest file-watch-buffer-opt-out ()
  "file-watch-mode を nil にしたバッファはポーリング対象から外れる"
  (with-file-watch-test-buffer (buf)
    (save-excursion
      (set-buffer buf)
      (setq file-watch-mode nil))
    (file-watch-test-rewrite-buffer-external buf "version-2\n")
    (multiple-value-bind (reverted conflicts) (file-watch-check-all)
      (list (not (file-watch-test-member-p buf reverted))
	    (not (file-watch-test-member-p buf conflicts))
	    (string= (file-watch-test-content buf) "version-1\n"))))
  => (t t t))

(deftest file-watch-respects-verify-visited-file-modtime-opt-out ()
  "tail-f と同じ verify-visited-file-modtime の nil でも外れる"
  (with-file-watch-test-buffer (buf)
    (save-excursion
      (set-buffer buf)
      (setq verify-visited-file-modtime nil))
    (file-watch-test-rewrite-buffer-external buf "version-2\n")
    (multiple-value-bind (reverted conflicts) (file-watch-check-all)
      (list (not (file-watch-test-member-p buf reverted))
	    (not (file-watch-test-member-p buf conflicts))
	    (string= (file-watch-test-content buf) "version-1\n"))))
  => (t t t))

(deftest file-watch-definitions-exist ()
  "file-watch の入口とモード行表示の登録がある"
  (list (fboundp 'file-watch-check-all)
	(fboundp 'file-watch-check-buffer)
	(fboundp 'file-watch-mode)
	(fboundp 'global-file-watch-mode)
	(boundp '*file-watch-enabled*)
	(boundp '*file-watch-interval*)
	(and (assoc 'file-watch-conflict *minor-mode-alist*) t))
  => (t t t t t t t))
