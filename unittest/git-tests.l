;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Tests for Git and Toggle Terminal
;;;

(unless (member "test-helpers" *modules* :test #'string=)
  (load-file (merge-pathnames "test-helpers.l" (directory-namestring *load-pathname*))))
(require "leader")
(require "project")
(require "terminal")
(require "git")

(in-package "editor")

(defun test-git-commands-exist ()
  (assert-true (fboundp 'git-status))
  (assert-true (fboundp 'git-diff))
  (assert-true (fboundp 'git-log))
  (assert-true (fboundp 'git-blame))
  (assert-true (fboundp 'git-status-mode)))

(defun test-git-status-mode-map ()
  (assert-true (keymapp *git-status-mode-map*))
  (assert-equal 'kill-selected-buffer (lookup-keymap *git-status-mode-map* #\q))
  (assert-equal 'git-status (lookup-keymap *git-status-mode-map* #\g))
  (assert-equal 'git-diff (lookup-keymap *git-status-mode-map* #\d))
  (assert-equal 'git-log (lookup-keymap *git-status-mode-map* #\l)))

(defun test-toggle-terminal ()
  (assert-true (fboundp 'toggle-terminal-drawer))
  (assert-equal 'toggle-terminal-drawer (lookup-keymap *leader-toggle-map* #\t)))

(defun test-toggle-terminal-drawer-launches-shell ()
  ;; 回帰テスト: get-buffer-window に "*Shell*" という文字列をそのまま渡すと、
  ;; そのバッファがまだ存在しない (=初回トグル) 場合にハングしていた。
  (unless (find-buffer "*Shell*")
    (let ((win-count-before (count-windows)))
      (toggle-terminal-drawer)
      (assert-true (> (count-windows) win-count-before))
      (assert-equal "*Shell*" (buffer-name (selected-buffer)))
      (let ((proc (buffer-process (find-buffer "*Shell*"))))
        (assert-true proc)
        (assert-equal :run (process-status proc)))
      ;; 後始末: トグルを閉じて元のウィンドウ数に戻す
      (toggle-terminal-drawer)
      (assert-equal win-count-before (count-windows)))))

(defun test-git-leader-bindings ()
  (assert-equal 'git-status (lookup-keymap *leader-git-map* #\s))
  (assert-equal 'git-diff (lookup-keymap *leader-git-map* #\d))
  (assert-equal 'git-log (lookup-keymap *leader-git-map* #\l))
  (assert-equal 'git-blame (lookup-keymap *leader-git-map* #\b)))

(defparameter *git-diff-hunk-test-text*
  "diff --git a/foo.txt b/foo.txt
index 1111111..2222222 100644
--- a/foo.txt
+++ b/foo.txt
@@ -1,4 +1,4 @@
 one
-two
+TWO
 three
 four
@@ -10,3 +10,4 @@
 ten
+eleven
 twelve
 thirteen
diff --git a/bar.txt b/bar.txt
index 3333333..4444444 100644
--- a/bar.txt
+++ b/bar.txt
@@ -1 +1 @@
-old
+new
")

(defun test-git-diff-parse-hunk-header ()
  (assert-equal '(1 7 2 9)
		(git-diff-parse-hunk-header "@@ -1,7 +2,9 @@ optional"))
  (assert-equal '(3 1 4 0)
		(git-diff-parse-hunk-header "@@ -3 +4,0 @@")))

(defun test-git-diff-extract-hunk-patch ()
  (let* ((text *git-diff-hunk-test-text*)
	 (pos (search "+eleven" text))
	 (patch (git-diff-hunk-patch-at text pos)))
    (assert-true patch)
    (assert-equal "diff --git a/foo.txt b/foo.txt
index 1111111..2222222 100644
--- a/foo.txt
+++ b/foo.txt
@@ -10,3 +10,4 @@
 ten
+eleven
 twelve
 thirteen
" patch))
  (let* ((text *git-diff-hunk-test-text*)
	 (pos (search "+TWO" text))
	 (patch (git-diff-hunk-patch-at text pos)))
    (assert-true patch)
    (assert-equal "diff --git a/foo.txt b/foo.txt
index 1111111..2222222 100644
--- a/foo.txt
+++ b/foo.txt
@@ -1,4 +1,4 @@
 one
-two
+TWO
 three
 four
" patch)))

(defun test-git-diff-source-location ()
  (let* ((text *git-diff-hunk-test-text*)
	 (added-pos (search "+eleven" text))
	 (context-pos (search " twelve" text)))
    (assert-equal '("foo.txt" 11)
		  (git-diff-source-location-at text added-pos))
    (assert-equal '("foo.txt" 12)
		  (git-diff-source-location-at text context-pos))))

(defun test-git-diff-hunk-positions ()
  (assert-equal 3 (length (git-diff-hunk-positions *git-diff-hunk-test-text*))))

(defun test-git-diff-next-previous-hunk-in-buffer ()
  (let ((buf (create-new-buffer " *git diff nav test*"))
	(text *git-diff-hunk-test-text*))
    (unwind-protect
	(save-excursion
	  (set-buffer buf)
	  (insert text)
	  (goto-char (point-min))
	  (git-diff-next-hunk)
	  (assert-equal (search "@@ -1" text) (point))
	  (git-diff-next-hunk)
	  (assert-equal (search "@@ -10" text) (point))
	  (git-diff-previous-hunk)
	  (assert-equal (search "@@ -1" text) (point)))
      (delete-buffer buf))))

(defun test-git-diff-mode-hunk-keybindings ()
  (assert-equal 'git-diff-next-hunk (lookup-keymap *git-diff-mode-map* #\n))
  (assert-equal 'git-diff-previous-hunk (lookup-keymap *git-diff-mode-map* #\p))
  (assert-equal 'git-diff-goto-source (lookup-keymap *git-diff-mode-map* #\RET))
  (assert-equal 'git-diff-revert-hunk (lookup-keymap *git-diff-mode-map* #\r))
  (assert-equal 'git-diff-refresh (lookup-keymap *git-diff-mode-map* #\g)))

(defun test-git-status-path-from-line ()
  (assert-equal "new.txt" (git-status-path-from-line "R  old.txt -> new.txt"))
  (assert-equal "lisp/git.l" (git-status-path-from-line " M lisp/git.l")))

(defun test-git-relative-path ()
  (assert-equal "lisp/git.l"
		(git-relative-path "C:/work/proj/lisp/git.l" "C:/work/proj/"))
  (assert-equal "lisp/git.l"
		(git-relative-path "C:/work/proj/lisp/git.l" "C:/work/proj"))
  (assert-equal "lisp/git.l"
		(git-relative-path "C:\\work\\proj\\lisp\\git.l" "C:\\work\\proj\\"))
  (assert-equal "C:/other/file.txt"
		(git-relative-path "C:/other/file.txt" "C:/work/proj/")))

(defun test-git-diff-non-text-entries-have-no-hunk-patch ()
  (assert-false (git-diff-hunk-patch-at "diff --git a/foo b/foo
old mode 100644
new mode 100755
" 0))
  (assert-false (git-diff-hunk-patch-at "diff --git a/blob.bin b/blob.bin
index 1111111..2222222 100644
Binary files a/blob.bin and b/blob.bin differ
" 0))
  (assert-false (git-diff-hunk-patch-at "diff --git a/old b/new
similarity index 90%
rename from old
rename to new
index 1111111..2222222 100644
--- a/old
+++ b/new
@@ -1 +1 @@
-old
+new
" (search "+new" "diff --git a/old b/new
similarity index 90%
rename from old
rename to new
index 1111111..2222222 100644
--- a/old
+++ b/new
@@ -1 +1 @@
-old
+new
"))))

(defun test-git-diff-typechange-entry-has-no-hunk-patch ()
  (let ((text "diff --git a/foo b/foo
old mode 100644
new mode 120000
index 1111111..2222222
--- a/foo
+++ b/foo
@@ -1 +1 @@
-old
+new
"))
    (assert-false (git-diff-hunk-patch-at text (search "+new" text)))))

(defun test-git-diff-patch-omits-unrelated-mode-change ()
  (let* ((text "diff --git a/foo b/foo
old mode 100644
new mode 100755
index 1111111..2222222
--- a/foo
+++ b/foo
@@ -1 +1 @@
-old
+new
")
	 (patch (git-diff-hunk-patch-at text (search "+new" text))))
    (assert-true patch)
    (assert-false (search "old mode" patch))
    (assert-false (search "new mode" patch))
    (assert-true (search "@@ -1 +1 @@" patch))))

(defun test-git-diff-deleted-file-patch-keeps-delete-metadata ()
  (let* ((text "diff --git a/foo b/foo
deleted file mode 100644
index 1111111..0000000
--- a/foo
+++ /dev/null
@@ -1 +0,0 @@
-old
")
	 (patch (git-diff-hunk-patch-at text (search "-old" text))))
    (assert-true patch)
    (assert-true (search "deleted file mode 100644" patch))
    (assert-true (search "+++ /dev/null" patch))))

(defun test-git-diff-write-patch-file-uses-lf ()
  (let ((file (git-diff-write-patch-file "a\nb\n")))
    (unwind-protect
	(with-open-file (in file :direction :input :encoding :binary)
	  (let ((bytes nil)
		(c nil))
	    (while (setq c (read-char in nil nil))
	      (push (char-code c) bytes))
	    (assert-equal '(97 10 98 10) (nreverse bytes))))
      (ignore-errors (delete-file file)))))

(defun test-git-diff-current-command-args ()
  ;; 固定文字列はそのまま。agent の baseline diff 用の function があれば
  ;; refresh ごとに呼び直し、最初の tree object へ固定しない。
  (let ((*git-diff-command-args* "diff HEAD")
	(*git-diff-command-args-function* nil))
    (assert-equal "diff HEAD" (git-diff-current-command-args)))
  (let ((n 0))
    (let ((*git-diff-command-args* "diff HEAD")
	  (*git-diff-command-args-function*
	   #'(lambda ()
	       (incf n)
	       (format nil "diff base current-~D" n))))
      (assert-equal "diff base current-1" (git-diff-current-command-args))
      (assert-equal "diff base current-2" (git-diff-current-command-args))
      (assert-equal 2 n))))

(defun run-git-unit-tests ()
  (format t "Running git & terminal unit tests...~%")
  (test-git-commands-exist)
  (test-git-status-mode-map)
  (test-toggle-terminal)
  (test-toggle-terminal-drawer-launches-shell)
  (test-git-leader-bindings)
  (test-git-diff-parse-hunk-header)
  (test-git-diff-extract-hunk-patch)
  (test-git-diff-source-location)
  (test-git-diff-hunk-positions)
  (test-git-diff-next-previous-hunk-in-buffer)
  (test-git-diff-mode-hunk-keybindings)
  (test-git-status-path-from-line)
  (test-git-relative-path)
  (test-git-diff-non-text-entries-have-no-hunk-patch)
  (test-git-diff-typechange-entry-has-no-hunk-patch)
  (test-git-diff-patch-omits-unrelated-mode-change)
  (test-git-diff-deleted-file-patch-keeps-delete-metadata)
  (test-git-diff-write-patch-file-uses-lf)
  (test-git-diff-current-command-args)
  (format t "All git & terminal unit tests PASSED.~%"))

(run-git-unit-tests)
