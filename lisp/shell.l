;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; This file is part of xyzzy.
;;;

(provide "shell")

(in-package "editor")

(require "terminal")

(export '(*shell-mode-hook* *shell-prompt-regexp* *shell-mode-map*
	  *shell-ret* *shell-echo* shell shell-send-input shell-send-interrupt
	  shell-alternate-send-input shell-command-for-context))

(defvar *shell-mode-hook* nil)
(defvar *shell-prompt-regexp* "^[^#$%>?\n]*[#$%>?] *")
(defvar-local *shell-ret* "\n")
(defvar-local *shell-echo* nil)

(defvar *shell-mode-map* nil)
(unless *shell-mode-map*
  (setq *shell-mode-map* (make-sparse-keymap))
  (define-key *shell-mode-map* #\RET 'shell-send-input)
  (define-key *shell-mode-map* #\C-j 'shell-alternate-send-input)
  (define-key *shell-mode-map* '(#\C-c #\C-c) 'shell-send-interrupt))

(defun shell-mode ()
  (setq mode-name "Shell")
  (setq buffer-mode 'shell-mode)
  (use-keymap *shell-mode-map*)
  (setq need-not-save t)
  (setq auto-save nil)
  (setq kept-undo-information nil)
  (set-buffer-fold-width 80)
  (cond ((string-matchp *eshell* "command.com$")
	 (setq *shell-ret* "\r" *shell-echo* t))
	((string-matchp *eshell* "cmd.exe$")
	 (setq *shell-ret* "\n" *shell-echo* t))
	((string-matchp *eshell* "\\(pwsh\\|powershell\\)\\.exe$")
	 (setq *shell-ret* "\n" *shell-echo* nil))
	(t
	 (setq *shell-ret* "\n" *shell-echo* nil)))
  (run-hooks '*shell-mode-hook*))

(defun shell-command-for-context ()
  "`shell' が起動するシェルのコマンドラインを返す。
WSL プロジェクトのコンテキストでは WSL 側のシェル (wsl.exe 経由)、
そうでなければ *eshell*。WSL かどうかの判定そのものは wsl.l の
`wsl-implicit-shell-command-line' に置いてあり、build/git と同じ
推論 (wsl-project-p / wsl-current-distro) を使う。従来の動作に
戻したいときは *wsl-implicit-shell* を nil にする。"
  (or (and (fboundp 'wsl-implicit-shell-command-line)
	   (wsl-implicit-shell-command-line))
      *eshell*))

(defun shell ()
  (interactive)
  ;; **コマンドラインは呼び出し元バッファのコンテキストで決める。**
  ;; *Shell* バッファに移ってからでは default-directory や
  ;; バッファローカルの *wsl-project-distro* が呼び出し元のものでは
  ;; なくなり、WSL プロジェクトからのディスパッチが効かない。
  (let ((cmdline (shell-command-for-context)))
    (set-buffer (get-buffer-create "*Shell*"))
    (let ((proc (buffer-process (selected-buffer))))
      (and proc (eq (process-status proc) ':run)
	   (return-from shell t)))
    (goto-char (point-max))
    (shell-mode)
    ;; **`:terminal t` を渡す** (issue #250)。eshell は画面を持つ子なので
    ;; 端末エミュレータが要る。渡さないと出力がバッファのテキストとして
    ;; 入ってしまい、カーソル移動やクリアが素のエスケープとして見える。
    ;;
    ;; 逆に `execute-subprocess` や flymake のようにテキストが欲しい側は
    ;; 渡さない -- あちらは `set-process-filter` とバッファの中身が要る。
    (make-process cmdline :output (selected-buffer) :terminal t))
  (let ((proc (buffer-process (selected-buffer))))
    (when (and proc (si:process-terminal-p proc))
      (set-minor-mode-map *terminal-map*))))

;;;
;;; This code is loosely based on version 0.1 by Yutaka Oiwa <oiwa@is.s.u-tokyo.ac.jp>.
;;;

(defun shell-send-input ()
  (interactive)
  (let ((process (buffer-process (selected-buffer)))
	start end prompt)
    (when (and process
	       (eq (process-status process) :run))
      (cond ((>= (point) (marker-point (process-marker process)))
	     (setq start (marker-point (process-marker process)))
	     (setq end (progn (goto-eol) (point))))
	    ((save-excursion
	      (goto-bol)
	      (looking-at *shell-prompt-regexp*))
	     (setq start (match-end 0))
	     (setq end (progn (goto-eol) (point)))
	     (setq prompt (match-string 0)))
	    (t
	     (return-from shell-send-input nil)))
      (let ((cmd (buffer-substring start end)))
	(cond ((eobp)
	       (if *shell-echo*
		   (delete-region start end)
		 (insert "\n")))
	      (t
	       (goto-char (point-max))
	       (or (bolp)
		   (insert "\n"))
	       (and prompt (insert prompt))
	       (unless *shell-echo*
		 (insert cmd "\n"))))
	(set-marker (process-marker process))
	(process-send-string process (concatenate 'string cmd *shell-ret*))))))

(defun shell-alternate-send-input ()
  (interactive)
  (let ((*shell-ret* (if (equal *shell-ret* "\n") "\r" "\n")))
    (declare (special *shell-ret*))
    (shell-send-input)))

(setf (symbol-function 'shell-send-interrupt) #'kill-subprocess)
