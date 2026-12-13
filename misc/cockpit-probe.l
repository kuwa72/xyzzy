;;; -*- Mode: Lisp; Package: USER; Encoding: utf-8 -*-
;;;
;;; Cockpit probe — measure xyzzy's CLI-agent terminal workflow on real
;;; Windows.  This file is loaded by xyzzy-batch through
;;; tools/cockpit-probe-run.sh.  It intentionally measures, reports, and
;;; exits; it does not try to repair failures.
;;;
;;; Output rows are machine-readable and context-qualified:
;;;   CPPROBE|cap=pty-spawn|ctx=windows|status=pass|evidence="..."
;;;
;;; CP_PROBE_CTX unset means "only define the functions".  The unit tests
;;; load the file that way so no process is spawned in CI/Wine.

(require "agent")

;;; ------------------------------------------------------------------
;;; small utilities

(defun cp-env (name)
  (let ((v (si:getenv name)))
    (and v (plusp (length v)) v)))

(defun cp-ctx ()
  (or (cp-env "CP_PROBE_CTX") "local"))

(defun cp-distro ()
  (or (cp-env "CP_PROBE_DISTRO") "Ubuntu"))

(defun cp-escape (s)
  "Make S one safe evidence payload: no quotes or control newlines."
  (with-output-to-string (out)
    (dotimes (i (length (or s "")))
      (let ((c (char (or s "") i)))
	(cond ((eql c #\\) (princ "\\\\" out))
	((eql c #\") (princ "\\\"" out))
	((eql c #\LFD) (princ "\\n" out))
	((eql c #\Return) (princ "\\r" out))
	(t (write-char c out)))))))

(defun cp-row (cap status evidence)
  (let* ((ctx (cp-ctx))
	 (row (format nil "CPPROBE|cap=~A|ctx=~A|status=~A|evidence=\"~A\""
		      cap ctx status (cp-escape (format nil "~A" evidence))))
	 (row-file (cp-env "CP_PROBE_ROW_FILE")))
    (princ row)
    (terpri)
    ;; A detached xyzzy-batch has no stdout the runner can collect.  That is
    ;; deliberate: inherited redirected stdio contaminates ConPTY children,
    ;; so the real-machine runner launches xyzzy detached and collects this
    ;; file instead.
    (when row-file
      (with-open-file (s row-file :direction :output :if-exists :append
			 :if-does-not-exist :create)
	(princ row s)
	(terpri s)))))

(defun cp-safe (cap fn)
  (handler-case (funcall fn)
    (condition (e)
      (cp-row cap "fail" (format nil "probe error: ~A" e)))))

(defun cp-wait (predicate seconds)
  "Wait until PREDICATE is true, bounded at SECONDS.  Returns t/nil."
  (let ((start (get-internal-real-time)))
    (loop
      (when (funcall predicate)
	(return t))
      (when (> (- (get-internal-real-time) start) (* seconds 1000))
	(return nil))
      (sleep-for 0.02))))

(defun cp-slash-dir (path)
  (let ((s (substitute-string (or path "") "\\\\" "/")))
    (if (or (zerop (length s)) (string-match "/$" s))
	s
      (concat s "/"))))

(defun cp-buffer-text (buf)
  (save-excursion
    (set-buffer buf)
    (buffer-substring (point-min) (point-max))))

;;; ------------------------------------------------------------------
;;; commands and terminal scraping

(defun cp-native-pty-command (helper)
  (format nil "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"~A\"" helper))

(defun cp-wsl-pty-command (helper distro)
  (format nil "wsl.exe -d ~A -- ~A" distro helper))

(defun cp-native-write-command (helper target)
  (format nil "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"~A\" \"~A\""
	  helper target))

(defun cp-wsl-write-command (helper target distro)
  (format nil "wsl.exe -d ~A -- ~A ~A" distro helper target))

(defun cp-pty-command (ctx helper)
  (if (string= ctx "wsl")
      (cp-wsl-pty-command helper (cp-distro))
    (cp-native-pty-command helper)))

(defun cp-output-probe-command (ctx helper)
  "Command that prints CPATTACH and then stays alive without reading input.
It separates console attachment from the EOF/exit behaviour of shells."
  (if (string= ctx "wsl")
      (format nil "wsl.exe -d ~A -- ~A output" (cp-distro) helper)
    (format nil "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"~A\" output"
	    helper)))

(defun cp-write-command (ctx helper target)
  (if (string= ctx "wsl")
      (cp-wsl-write-command helper target (cp-distro))
    (cp-native-write-command helper target)))

(defun cp-spawn-terminal (command)
  (let ((buf (create-new-buffer " *cockpit-probe-pty*")))
    (set-buffer buf)
    (let ((proc (make-process command :output buf :terminal t)))
      (list proc buf))))

(defun cp-send-line (proc text)
  ;; The console line discipline treats CR as Enter.  process-send-string is
  ;; deliberately used here (not terminal-paste-string): this is the same
  ;; path agent-send-text uses for ordinary prompt input.
  (process-send-string proc (concatenate 'string text (string #\Return))))

(defun cp-process-running-p (proc)
  (and proc (eq (process-status proc) :run)))

(defun cp-row-if-child-exited (cap proc)
  "Emit CAP as a measured failure when the pty child has already exited.
This is distinct from a probe error: an exited child is the cockpit gap."
  (when (not (cp-process-running-p proc))
    (cp-row cap "fail"
	    (format nil "pty child exited before ~A could run (status=~A)"
		    cap (process-status proc)))
    t))

(defun cp-terminal-scan-unsafe (proc needle)
  "Return the first screen/scrollback line containing NEEDLE, or nil."
  (let ((hit nil))
    (multiple-value-bind (rows cols) (si:terminal-screen-size proc)
      (dotimes (r rows)
	(let ((line (ignore-errors (si:terminal-screen-line proc r))))
	  (when (and (not hit) (stringp line) (string-match needle line))
	    (setq hit line))))
      ;; Scrollback is where a small resized terminal puts earlier replies.
      (dotimes (i 200)
	(let ((line (ignore-errors (si:terminal-scrollback-line proc i))))
	  (when (and (not hit) (stringp line) (string-match needle line))
	    (setq hit line)))))
    hit))

(defun cp-terminal-scan (proc needle)
  "Safe variant: a child that exits while we poll takes its Terminal with it.
That disappearance is a measurement outcome, not a probe exception."
  (handler-case (cp-terminal-scan-unsafe proc needle)
    (condition () nil)))

(defun cp-wait-terminal (proc needle seconds)
  (cp-wait #'(lambda () (cp-terminal-scan proc needle)) seconds))

;;; ------------------------------------------------------------------
;;; pty cells

(defun cp-row-pty-spawn (proc)
  (multiple-value-bind (rows cols) (si:terminal-screen-size proc)
    (if (and (si:process-terminal-p proc) (eq (process-status proc) :run))
	(cp-row "pty-spawn" "pass"
		(format nil "terminal process running, initial size ~Ax~A" rows cols))
      (cp-row "pty-spawn" "fail"
	      (format nil "terminal=~A status=~A"
		      (si:process-terminal-p proc) (process-status proc))))))

(defun cp-row-roundtrip (proc)
  (unless (cp-row-if-child-exited "pty-roundtrip" proc)
    (cp-send-line proc "CPROUNDTRIP_ASCII")
    (if (cp-wait-terminal proc "ECHO:CPROUNDTRIP_ASCII" 10)
	(cp-row "pty-roundtrip" "pass" "ascii input echoed by child through pty")
      (cp-row "pty-roundtrip" "fail" "child echo marker not visible in terminal"))))


(defun cp-row-terminal-key-input (proc)
  "Exercise si:terminal-send-key, not process-send-string, for prompt input."
  (unless (cp-row-if-child-exited "terminal-key-input" proc)
    (let ((send-ok t)
	  (text "KEYINPUTMARK"))
      (dotimes (i (length text))
	(unless (si:terminal-send-key proc (char text i))
	  (setq send-ok nil)))
      (unless (si:terminal-send-key proc 13)
	(setq send-ok nil))
      (if (and send-ok (cp-wait-terminal proc "ECHO:KEYINPUTMARK" 10))
	  (cp-row "terminal-key-input" "pass"
		  "characters typed through si:terminal-send-key reached child")
	(cp-row "terminal-key-input" "fail"
		(format nil "send-ok=~A echo-visible=~A"
			send-ok (and (cp-terminal-scan proc "ECHO:KEYINPUTMARK") t)))))))

(defun cp-row-ansi-state (proc)
  (unless (cp-row-if-child-exited "ansi-escape-state" proc)
    (cp-send-line proc "ANSI")
  (let ((xy (cp-wait-terminal proc "XY" 10)))
    ;; XY at row 2 column 5 and DECCKM on are both inspectable terminal state.
    (multiple-value-bind (row col) (ignore-errors (si:terminal-cursor-position proc))
      ;; row/col are zero-based.  CSI 2;5H then XY leaves the cursor
      ;; at row 1, column 6 unless output processing disturbs it.
      (if (and xy (si:terminal-app-cursor-keys-p proc)
	       (eql row 1) (eql col 6))
	  (cp-row "ansi-escape-state" "pass"
		  (format nil "cursor-positioning text and application-cursor mode visible; cursor=~A,~A"
			  row col))
	(cp-row "ansi-escape-state" "fail"
		(format nil "xy=~A app-cursor=~A cursor=~A,~A (expected cursor=1,6)"
			(and xy t) (si:terminal-app-cursor-keys-p proc) row col)))))))

(defun cp-row-ansi-parser ()
  ;; This is the same Terminal parser on the real Windows executable, but it
  ;; does not prove that a ConPTY child's colour bytes reached it.  Keep the
  ;; distinction explicit in evidence.
  (let* ((esc (string (code-char 27)))
	 (cells (si:*terminal-feed-for-test 2 20 (concat esc "[31mX")))
	 (cell (nth 0 (nth 0 cells))))
    (if (eql (second cell) #x1000001)
	(cp-row "ansi-sgr-parser" "pass" "SGR red parsed by terminal test hook (not a ConPTY roundtrip)")
      (cp-row "ansi-sgr-parser" "fail"
	      (format nil "unexpected fg ~A" (second cell))))))

(defun cp-row-ansi-color-process ()
  (cp-row "ansi-color-process" "skip"
	  "process terminal API exposes text/cursor/mode but not cell colour attrs"))

(defun cp-row-resize (proc)
  (unless (cp-row-if-child-exited "pty-resize" proc)
    (si:terminal-resize proc 12 40)
    ;; Sample the emulator immediately.  If the buffer is visible, the next
    ;; paint deliberately synchronises it back to the window dimensions; this
    ;; row measures the programmatic resize -> ConPTY propagation edge, not
    ;; window-manager geometry policy.
    (multiple-value-bind (rows cols) (si:terminal-screen-size proc)
      (cp-send-line proc "SIZE")
      (let* ((child-ok (cp-wait-terminal proc "SIZE:12x40" 10))
	     (child-line (or child-ok (cp-terminal-scan proc "SIZE:"))))
	(if (and child-ok (eql rows 12) (eql cols 40))
	    (cp-row "pty-resize" "pass" "terminal and child both observe 12x40")
	  (cp-row "pty-resize" "fail"
		  (format nil "terminal=~Ax~A child-12x40=~A child-size=~A"
			  rows cols (and child-ok t) (or child-line "none"))))))))

(defun cp-row-unicode (proc)
  (unless (cp-row-if-child-exited "unicode-roundtrip" proc)
    (cp-send-line proc "UNIROUND_日本語😀")
  (let ((echo-ok (cp-wait-terminal proc "ECHO:UNIROUND_日本語😀" 10)))
    (cp-send-line proc "UNICODE")
    (let ((out-ok (cp-wait-terminal proc "日本語😀" 10)))
      (if (and echo-ok out-ok)
	  (cp-row "unicode-roundtrip" "pass" "unicode input echo and child output both visible")
	(cp-row "unicode-roundtrip" "fail"
		(format nil "input-roundtrip=~A child-output=~A"
			(and echo-ok t) (and out-ok t))))))))

(defun cp-row-agent-send (proc buf root ctx)
  ;; Reuse the live helper shell as an agent-mode buffer.  agent-send-text
  ;; intentionally types at the prompt rather than pressing Enter, so the
  ;; correct observable is that the text becomes visible in terminal echo.
  (save-excursion
    (set-buffer buf)
    (agent-mode)
    (setq *agent-project-root* root)
    (setq *agent-distro* (and (string= ctx "wsl") (cp-distro))))
  (if (not (cp-process-running-p proc))
      (cp-row "agent-send-text" "fail"
	      (format nil "pty child exited before agent-send-text (status=~A)" (process-status proc)))
    (progn
      (agent-send-text "AGENTPROMPTMARK")
      (if (cp-wait-terminal proc "AGENTPROMPTMARK" 5)
	  (cp-row "agent-send-text" "pass" "text typed into live agent terminal prompt")
	(cp-row "agent-send-text" "fail" "sent text did not become visible at terminal prompt")))))

(defun cp-probe-console-attachment (ctx helper)
  (cp-safe "pty-console-attachment"
    #'(lambda ()
	(let ((spawned (cp-spawn-terminal (cp-output-probe-command ctx helper))))
	  (let ((proc (first spawned)))
	    (unwind-protect
		(progn
		  (sleep-for 1)
		  (let ((hit (cp-terminal-scan proc "CPATTACH")))
		    (cond (hit
			   (cp-row "pty-console-attachment" "pass"
				   "child output reached terminal emulator while process was alive"))
			  ((cp-process-running-p proc)
			   (cp-row "pty-console-attachment" "fail"
				   "child alive but CPATTACH absent from terminal emulator; output is escaping the pseudoconsole"))
			  (t
			   (cp-row "pty-console-attachment" "fail"
				   (format nil "output child exited before observation (status=~A)"
					   (process-status proc)))))))
	      (ignore-errors (kill-process proc))
	      (sleep-for 0.1)))))))

(defun cp-probe-pty (ctx helper root)
  (let ((spawned nil))
    (cp-safe "pty-spawn"
      #'(lambda ()
	  (setq spawned (cp-spawn-terminal (cp-pty-command ctx helper)))
	  (cp-row-pty-spawn (first spawned))))
    (if (not (and spawned (si:process-terminal-p (first spawned))
		  (eq (process-status (first spawned)) :run)))
	(dolist (cap '("pty-lifetime" "pty-roundtrip" "terminal-key-input" "ansi-escape-state" "pty-resize"
		       "unicode-roundtrip" "agent-send-text"))
	  (cp-row cap "skip" "pty spawn failed"))
      (let ((proc (first spawned))
	    (buf (second spawned)))
	(unwind-protect
	    (progn
	      ;; Give the shell a moment to install its read loop.  Input is
	      ;; queued by the pty either way; this only reduces noisy ordering.
	      (sleep-for 0.5)
	      (cp-safe "pty-lifetime"
		       #'(lambda ()
			   (if (cp-process-running-p proc)
			       (cp-row "pty-lifetime" "pass" "pty child still running after 0.5s")
			     (cp-row "pty-lifetime" "fail"
				     (format nil "pty child exited within 0.5s (status=~A)" (process-status proc))))))
	      (cp-safe "pty-roundtrip" #'(lambda () (cp-row-roundtrip proc)))
	      (cp-safe "terminal-key-input" #'(lambda () (cp-row-terminal-key-input proc)))
	      (cp-safe "ansi-escape-state" #'(lambda () (cp-row-ansi-state proc)))
	      (cp-safe "ansi-sgr-parser" #'cp-row-ansi-parser)
	      (cp-row-ansi-color-process)
	      (cp-safe "pty-resize" #'(lambda () (cp-row-resize proc)))
	      (cp-safe "unicode-roundtrip" #'(lambda () (cp-row-unicode proc)))
	      (cp-safe "agent-send-text"
		       #'(lambda () (cp-row-agent-send proc buf root ctx))))
	  (ignore-errors (kill-process proc))
	  (sleep-for 0.1))))))

;;; ------------------------------------------------------------------
;;; agent workflow and files

(defun cp-probe-agent-static (ctx)
  (cp-safe "agent-command-line"
    #'(lambda ()
	(let ((s (if (string= ctx "wsl")
		     (agent-command-line "claude" :distro (cp-distro)
					 :dir "/home/example/project")
		   (agent-command-line "claude" :windows-p t))))
	  (if (if (string= ctx "wsl")
		  (and (string-match "wsl.exe" s)
		       (string-match (cp-distro) s)
		       (string-match "bash" s)
		       (string-match "claude" s))
		(string= s "cmd.exe /c claude"))
	      (cp-row "agent-command-line" "pass" s)
	    (cp-row "agent-command-line" "fail" s)))))
  (cp-safe "agent-file-reference"
    #'(lambda ()
	(let* ((root (if (string= ctx "wsl")
			 "//wsl.localhost/Ubuntu/home/u/repo/"
		       "C:/repo/"))
	       (file (concat root "src/a.c"))
	       (ref (agent-file-reference file root
					  :distro (and (string= ctx "wsl") "Ubuntu"))))
	  (if (string= ref "@src/a.c")
	      (cp-row "agent-file-reference" "pass" ref)
	    (cp-row "agent-file-reference" "fail" ref))))))

(defun cp-probe-agent-diff (repo)
  (cond ((null repo)
	 (cp-row "agent-diff-buffer" "skip" "CP_PROBE_REPO not set"))
	((not (cp-env "CP_PROBE_GIT"))
	 (cp-row "agent-diff-buffer" "skip" "git availability was not probed by runner"))
	((string= (cp-env "CP_PROBE_GIT") "0")
	 (cp-row "agent-diff-buffer" "skip" "git not available in this context"))
	(t
	 (cp-safe "agent-diff-buffer"
	   #'(lambda ()
	       (let ((root (cp-slash-dir repo)))
		 (if (not (file-exist-p (merge-pathnames ".git" root)))
		     (cp-row "agent-diff-buffer" "fail"
			     (format nil "prepared repo not visible at ~A" root))
		   (let ((dirbuf (create-new-buffer " *cockpit-probe-project*")))
		     (unwind-protect
			 (progn
			   (set-buffer dirbuf)
			   (set-default-directory root dirbuf)
			   (let ((diffbuf (agent-diff)))
			     (let ((text (cp-buffer-text diffbuf)))
			       (if (and (string-match "diff --git" text)
					(string-match "cockpit-change" text))
				   (cp-row "agent-diff-buffer" "pass"
					   "git diff buffer contains expected diff header and change")
				 (cp-row "agent-diff-buffer" "fail"
					 "diff buffer missing expected header or change")))))
		       (ignore-errors (delete-buffer dirbuf)))))))))))

(defun cp-probe-external-change (ctx watch watch-external write-helper)
  (cond ((or (null watch) (null write-helper) (null watch-external))
	 (cp-row "external-change-detected" "skip" "watch paths or writer helper not set")
	 (cp-row "agent-revert-changed" "skip" "watch paths or writer helper not set"))
	((not (file-exist-p watch))
	 (cp-row "external-change-detected" "fail"
		 (format nil "watch file not visible to xyzzy: ~A" watch))
	 (cp-row "agent-revert-changed" "skip" "watch file not visible"))
	(t
	 (let ((buf nil))
	   (unwind-protect
	       (progn
		 (find-file watch nil t)
		 (setq buf (selected-buffer))
		 ;; This is a real out-of-editor write: a helper process, not
		 ;; xyzzy, appends to the file.
		 (let ((rc (ignore-errors
			     (call-process (cp-write-command ctx write-helper watch-external)
					   :output nil :wait t :show :hide))))
		   (cp-safe "external-change-detected"
		     #'(lambda ()
			 (if (and (integerp rc) (zerop rc)
				  (not (verify-visited-file-modtime buf)))
			     (cp-row "external-change-detected" "pass"
				     "modtime change noticed without reverting the buffer")
			   (cp-row "external-change-detected" "fail"
				   (format nil "writer-rc=~A verify-modtime=~A"
					   rc (ignore-errors (verify-visited-file-modtime buf)))))))
		   (cp-safe "agent-revert-changed"
		     #'(lambda ()
			 (let ((reverted (agent-revert-changed)))
			   (if (and (member (buffer-name buf) reverted :test #'string=)
				    (string-match "external-change" (cp-buffer-text buf)))
			       (cp-row "agent-revert-changed" "pass"
				       "unmodified stale buffer reverted with external content")
			     (cp-row "agent-revert-changed" "fail"
				     (format nil "reverted=~A contains-change=~A"
					     reverted
					     (and (string-match "external-change" (cp-buffer-text buf)) t))))))))
	     (when buf
	       (ignore-errors (set-buffer-modified-p nil buf))
	       (ignore-errors (delete-buffer buf)))))))))

;;; ------------------------------------------------------------------
;;; driver

(defun cp-probe-run ()
  (let* ((ctx (cp-ctx))
	 (helper (cp-env "CP_PROBE_PTY_HELPER"))
	 (repo (cp-env "CP_PROBE_REPO"))
	 (watch (cp-env "CP_PROBE_WATCH"))
	 (watch-external (cp-env "CP_PROBE_WATCH_EXTERNAL"))
	 (write-helper (cp-env "CP_PROBE_WRITE_HELPER"))
	 (root (cp-slash-dir (or repo (namestring (cwd))))))
    (format *standard-output* "=== cockpit-probe ctx=~A ===~%" ctx)
    (if (null helper)
	(dolist (cap '("pty-console-attachment" "pty-spawn" "pty-lifetime" "pty-roundtrip" "terminal-key-input" "ansi-escape-state"
		       "ansi-sgr-parser" "ansi-color-process" "pty-resize"
		       "unicode-roundtrip" "agent-send-text"))
	  (cp-row cap "skip" "CP_PROBE_PTY_HELPER not set"))
      (progn
	(cp-probe-console-attachment ctx helper)
	(cp-probe-pty ctx helper root)))
    (cp-probe-agent-static ctx)
    (cp-probe-agent-diff repo)
    (cp-probe-external-change ctx watch watch-external write-helper)
    (format *standard-output* "=== cockpit-probe done ===~%")))

(setq *post-startup-hook*
      #'(lambda ()
	  (setq *standard-output* *terminal-io*)
	  (when (cp-env "CP_PROBE_CTX")
	    (cp-probe-run)
	    (kill-xyzzy 0))))
