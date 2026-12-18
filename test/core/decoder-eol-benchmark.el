;;; decoder-eol-benchmark.el --- Translated decoder output -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(defun core-decoder-eol-benchmark ()
  (dolist (base '(utf-8 utf-16le))
    (dolist (dos '(t nil))
      (let* ((row (if dos "a界\r\n" "a界\n"))
             (input (encode-coding-string (apply #'concat (make-list 100000 row))
                                          (coding-system-change-eol-conversion base 0)))
             (coding (coding-system-change-eol-conversion base (if dos 1 0)))
             (expected (apply #'concat (make-list 100000 "b界\n")))
             (standard-translation-table-for-decode
              (make-translation-table '((?a . ?b))))
             samples)
        (dotimes (_ 5)
          (garbage-collect)
          (let* ((start (current-time))
                 (result (decode-coding-string input coding)))
            (push (* 1000 (float-time (time-since start))) samples)
            (unless (equal result expected) (error "Incorrect %s output" coding))))
        (princ (format "%s %.3f ms\n" coding (nth 2 (sort samples #'<))))))))
