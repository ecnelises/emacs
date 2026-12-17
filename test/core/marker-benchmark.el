;;; marker-benchmark.el --- Random mixed-script coordinates -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'core-gap-fixture
         (expand-file-name "gap-fixture" (file-name-directory load-file-name)))

(dolist (raw '(nil t))
  (with-temp-buffer
    (when raw (core-test-use-gap))
    (insert (apply #'concat (make-list 32768 "a中😀か\n")))
    (goto-char 81921)
    (insert "a中😀か\n")
    (goto-char 1)
    (let ((samples (if raw 2000 20000)) times)
      (dotimes (_ 7)
        (garbage-collect)
        (let ((start (current-time)))
          (dotimes (i samples)
            (let* ((row (% (* i 7919) 32769))
                   (pos (1+ (* 5 row)))
                   (byte (1+ (* 12 row))))
              (unless (and (= (position-bytes pos) byte)
                           (= (byte-to-position (+ byte 4)) (+ pos 2)))
                (error "Bad coordinate at row %d" row))))
          (push (* 1000 (float-time (time-since start))) times)))
      (princ (format "%s %d pairs median %.3f ms\n" (if raw 'raw 'rope)
                     samples (nth 3 (sort times #'<)))))))
