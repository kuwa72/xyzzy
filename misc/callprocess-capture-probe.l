;;; -*- Mode: Lisp; Package: USER; Encoding: utf-8 -*-
;;;
;;; issue #447 reproduction/verification probe.  Run with:
;;;   xyzzy-batch.exe -q -load misc/callprocess-capture-probe.l
;;;
;;; Prints one CALLPROCESS-PROBE line for buffer capture and one for file
;;; capture, then exits nonzero when buffer capture does not contain the
;;; marker.  tools/win-xyzzy.sh can run the same file on real Windows.

(setq *post-startup-hook*
      #'(lambda ()
          (setq *standard-output* *terminal-io*)
          (let* ((marker "CAPTURE-PROBE-MARKER")
                 (command (if (featurep :unix)
                              (concatenate 'string "echo " marker)
                            (concatenate 'string "cmd.exe /c echo " marker)))
                 (buf (create-new-buffer " *callprocess-probe-buffer*"))
                 (outfile (make-temp-file-name))
                 (filebuf (create-new-buffer " *callprocess-probe-file*"))
                 (buffer-rc nil)
                 (file-rc nil)
                 (buffer-text "")
                 (file-text ""))
            (unwind-protect
                (progn
                  (setq buffer-rc
                        (call-process command :output buf :wait t :show :hide))
                  (save-excursion
                    (set-buffer buf)
                    (setq buffer-text
                          (buffer-substring (point-min) (point-max))))

                  (setq file-rc
                        (call-process command :output outfile :wait t :show :hide))
                  (save-excursion
                    (set-buffer filebuf)
                    (insert-file-contents outfile)
                    (setq file-text
                          (buffer-substring (point-min) (point-max))))

                  (format *standard-output*
                          "CALLPROCESS-PROBE|kind=buffer|rc=~A|bytes=~A|match=~A|text=~S~%"
                          buffer-rc (length buffer-text)
                          (and (string-match marker buffer-text) t)
                          buffer-text)
                  (format *standard-output*
                          "CALLPROCESS-PROBE|kind=file|rc=~A|bytes=~A|match=~A|text=~S~%"
                          file-rc (length file-text)
                          (and (string-match marker file-text) t)
                          file-text)
                  (kill-xyzzy (if (and (eql buffer-rc 0)
                                       (string-match marker buffer-text)
                                       (eql file-rc 0)
                                       (string-match marker file-text))
                                  0
                                1)))
              (ignore-errors (delete-file outfile))
              (ignore-errors (delete-buffer buf))
              (ignore-errors (delete-buffer filebuf))))))
