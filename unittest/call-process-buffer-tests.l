;;; -*- Encoding: utf-8 -*-
;;;
;;; `call-process' の同期出力をバッファへ取り込む (issue #447)。

(defun call-process-buffer-test-command (text)
  "TEXT を 1 行出すだけのコマンド。Win32 の `call-process' はシェルを
通さないので cmd.exe を明示する。POSIX 側は実装が既に sh -c 経由。"
  (if (featurep :unix)
      (concat "echo " text)
    (concat "cmd.exe /c echo " text)))

(defun call-process-buffer-test-contents (buffer)
  (save-excursion
    (set-buffer buffer)
    (buffer-substring (point-min) (point-max))))

(defmacro with-call-process-buffer-test-buffer ((var) &body body)
  `(let ((,var (create-new-buffer "*call-process buffer test*")))
     (unwind-protect
         (progn ,@body)
       (ignore-errors (delete-buffer ,var)))))
(setf (get 'with-call-process-buffer-test-buffer 'ed:lisp-indent-hook) 1)

(deftest call-process-buffer-output-captures-stdout ()
  "`:output' にバッファを渡したとき、終了コードだけでなく子の標準出力が
バッファへ入る。実機 Windows で空だったのが issue #447。"
  (with-call-process-buffer-test-buffer (buf)
    (let ((rc (call-process (call-process-buffer-test-command "sync-output-here")
                            :output buf :wait t :show :hide)))
      (let ((s (call-process-buffer-test-contents buf)))
        (list rc (and (string-match "sync-output-here" s) t)))))
  => (0 t))
