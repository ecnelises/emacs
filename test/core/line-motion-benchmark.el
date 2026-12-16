;;; line-motion-benchmark.el --- Compare gap and indexed motion -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-snapshot)

(defun core-benchmark-line-motion ()
  "Time repeated long jumps before and after publishing a full root."
  (with-temp-buffer
    (setq-local cache-long-scans nil)
    (insert (apply #'concat (make-list 200000 "前😀abc\n\n中x\ny\n")))
    (dolist (backend '(gap rope))
      (when (eq backend 'rope) (cf-emacs-buffer-snapshot))
      (unless (eq (not (null (internal--snapshot-root))) (eq backend 'rope))
        (error "Expected %s" backend))
      (dotimes (_ 3)
        (let ((start (current-time)) (sum 0))
          (dotimes (_ 100)
            (goto-char (point-min))
            (forward-line 600000)
            (setq sum (+ sum (point)))
            (forward-line -400000)
            (setq sum (+ sum (point))))
          (unless (= sum 240000200) (error "Unexpected position sum %s" sum))
          (princ (format "%s %.6f s\n" backend (float-time (time-since start)))))))))

;;; line-motion-benchmark.el ends here
