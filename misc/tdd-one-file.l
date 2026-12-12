;; Quick TDD driver: run tests from ONE file and exit.
;; Usage: tools/x wine x86_64 -q -load misc/tdd-one-file.l  (cwd = repo root)
;; XYZZY_TDD_FILE env var overrides the default unittest/lsp-tests.l,
;; but note docker only passes whitelisted env vars through (tools/x).
;; Exit code 0 = all tests in the file passed, 1 = otherwise.
(setq *post-startup-hook*
      #'(lambda ()
          (setq *standard-output* *terminal-io*)
          (let ((base-dir (cwd))
                (exit-code 1)
                (npass nil)
                (nfail nil))
            (load (merge-pathnames "unittest/simple-test.l" base-dir))
            (setf (symbol-function 'get-report-buffer-stream)
                  #'(lambda () *standard-output*))
            (setf (symbol-function 'test-message)
                  #'(lambda (&rest args) nil))
            (setq *tests-run-finish-hook*
                  #'(lambda (pass fail total)
                      (setq npass pass)
                      (setq nfail fail)))
            (handler-case
                (run-tests-from-file
                 (merge-pathnames (or (si:getenv "XYZZY_TDD_FILE")
                                      "unittest/lsp-tests.l")
                                  base-dir))
              (condition (e)
                (format *standard-output* "~%TDD-ERROR: ~A~%" e)))
            (when (and nfail (zerop nfail) npass (plusp npass))
              (setq exit-code 0))
            (format *standard-output* "~%TDD-RESULT: pass=~A fail=~A~%" npass nfail)
            (kill-xyzzy exit-code))))
