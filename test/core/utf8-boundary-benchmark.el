;;; utf8-boundary-benchmark.el --- Native UTF-8 exchange -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(defun core-utf8-boundary-benchmark ()
  "Measure the module string round trip and SQLite text binding."
  (require 'mod-test (expand-file-name "../test/src/emacs-module-resources/mod-test"
                                       invocation-directory))
  (let ((db (sqlite-open)))
    (unwind-protect
        (dolist (unit '("xxxxxxxx" "界😀x"))
          (let ((text (apply #'concat (make-list 131072 unit))))
            (dolist (target '(module sqlite))
              (let (samples)
                (dotimes (_ 7)
                  (garbage-collect)
                  (let* ((start (current-time))
                         (value (if (eq target 'module)
                                    (mod-test-string-a-to-b text)
                                  (caar (sqlite-select db "select length(cast(? as blob))"
                                                       (list text))))))
                    (push (* 1000 (float-time (time-since start))) samples)
                    (unless (equal value (if (eq target 'module) text (string-bytes text)))
                      (error "Incorrect %s result" target))))
                (princ (format "%s %s %.3f ms\n" target unit (nth 3 (sort samples #'<))))))))
      (sqlite-close db))))
