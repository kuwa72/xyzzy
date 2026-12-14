;;; -*- Mode: Lisp; Package: USER; Encoding: utf-8 -*-
;;;
;;; Tests for misc/cockpit-probe.l — harness logic that does not need real
;;; Windows.  The real ConPTY/WSL measurements are taken by
;;; tools/cockpit-probe-run.sh and committed under misc/cockpit-probe/evidence.

(defparameter *cockpit-probe-file* "misc/cockpit-probe.l")

;; CP_PROBE_CTX is intentionally unset: loading defines the probe but does
;; not spawn a process.
(load *cockpit-probe-file*)

(deftest cockpit-probe-helper-files-exist ()
  "Both terminal helpers and both external-write helpers are shipped"
  (mapcar #'(lambda (f) (file-exist-p (merge-pathnames f (cwd))))
	  '("misc/cockpit-probe/native-pty.ps1"
	    "misc/cockpit-probe/wsl-pty.sh"
	    "misc/cockpit-probe/write-external.ps1"
	    "misc/cockpit-probe/write-external.sh"))
  => (t t t t))

(deftest cockpit-probe-evidence-directory-exists ()
  (file-directory-p (merge-pathnames "misc/cockpit-probe/evidence" (cwd)))
  => t)

(deftest cp-escape-makes-one-line-evidence ()
  "Evidence payloads do not break the machine-readable row format"
  (cp-escape (concat "a\"b\\c" (string #\LFD) "d" (string #\Return) "e"))
  => "a\\\"b\\\\c\\nd\\re")

(deftest cp-slash-dir-adds-one-trailing-slash ()
  (list (cp-slash-dir "C:/repo")
	(cp-slash-dir "C:/repo/")
	(cp-slash-dir "C:\\repo\\x"))
  => ("C:/repo/" "C:/repo/" "C:/repo/x/"))

(deftest cp-native-pty-command-quotes-helper ()
  (cp-native-pty-command "C:/xyzzy-verify/misc/cockpit-probe/native-pty.ps1")
  => "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"C:/xyzzy-verify/misc/cockpit-probe/native-pty.ps1\"")

(deftest cp-wsl-pty-command-uses-distro ()
  (cp-wsl-pty-command "/home/u/cockpit-probe-run/wsl-pty.sh" "Ubuntu")
  => "wsl.exe -d Ubuntu -- /home/u/cockpit-probe-run/wsl-pty.sh")

(deftest cp-output-probe-command-select-context ()
  (list (cp-output-probe-command "windows" "C:/x/native-pty.ps1")
	(cp-output-probe-command "wsl" "/home/u/wsl-pty.sh"))
  => ("powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"C:/x/native-pty.ps1\" output"
      "wsl.exe -d Ubuntu -- /home/u/wsl-pty.sh output"))

(deftest cp-write-commands-select-context ()
  (list (cp-write-command "windows" "C:/x/write.ps1" "C:/x/watched.txt")
	(cp-write-command "wsl" "/home/u/write.sh" "/home/u/watched.txt"))
  => ("powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"C:/x/write.ps1\" \"C:/x/watched.txt\""
      "wsl.exe -d Ubuntu -- /home/u/write.sh /home/u/watched.txt"))


(deftest cp-row-appends-machine-row-to-row-file ()
  "Detached real-Windows launches collect rows from CP_PROBE_ROW_FILE"
  (let ((file (make-temp-file-name))
	(old (si:getenv "CP_PROBE_ROW_FILE")))
    (unwind-protect
	(progn
	  (si:putenv "CP_PROBE_ROW_FILE" file)
	  (let ((*standard-output* (make-string-output-stream)))
	    (cp-row "unit-cap" "pass" "ok"))
	  (with-open-file (s file)
	    (multiple-value-bind (line missing-newline) (read-line s)
	      line)))
      (si:putenv "CP_PROBE_ROW_FILE" old)
      (delete-file file)))
  => "CPPROBE|cap=unit-cap|ctx=local|status=pass|evidence=\"ok\"")

(deftest cp-ansi-parser-hook-expectation-is-valid ()
  "The parser hook used by ansi-sgr-parser has the shape the probe expects"
  (let* ((esc (string (code-char 27)))
	 (cells (si:*terminal-feed-for-test 2 20 (concat esc "[31mX")))
	 (cell (nth 0 (nth 0 cells))))
    (list (length cells) (length (nth 0 cells)) (first cell) (second cell)))
  => (2 20 88 #x1000001))

(deftest cockpit-probe-load-does-not-run-without-context ()
  "Loading the harness in CI leaves the probe context unset"
  (cp-env "CP_PROBE_CTX")
  => nil)
