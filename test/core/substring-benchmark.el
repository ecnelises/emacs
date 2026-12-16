;;; substring-benchmark.el --- Measure scattered Unicode reads -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-snapshot)

(defun core-benchmark-substrings ()
  "Time 1000 scattered 32-character reads in a fresh buffer per trial."
  (let ((text (apply #'concat (make-list 200000 "ab前😀z\n"))))
    (dotimes (_ 3)
      (dolist (backend '(gap rope))
        (with-temp-buffer
          (insert text)
          (when (eq backend 'rope) (cf-emacs-buffer-snapshot))
          (let ((start (current-time)) (sum 0))
            (dotimes (i 1000)
              (let* ((left (1+ (% (* i 29989) (- (length text) 32))))
                     (part (buffer-substring-no-properties left (+ left 32))))
                (setq sum (+ sum (string-bytes part)))))
            (unless (= sum 58750) (error "Unexpected byte count %d" sum))
            (princ (format "%s %.6f s, %d bytes\n"
                           backend (float-time (time-since start)) sum))))))))

;;; substring-benchmark.el ends here
