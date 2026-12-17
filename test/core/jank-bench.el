;;; jank-bench.el --- Paired keyboard macro benchmark -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'cf-emacs-refactoring)
(defvar jank-profiler-enabled)

(defun jank-bench-run (enabled)
  (let ((jank-profiler-enabled enabled)
        (gc-cons-threshold most-positive-fixnum))
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert (make-string 2000 ?a))
      (garbage-collect)
      (let ((start (current-time)))
        (execute-kbd-macro "a\177" 10000)
        (float-time (time-since start))))))

(jank-bench-run t)
(jank-bench-run nil)
(let (off on ratios)
  (dotimes (i 20)
    (if (zerop (% i 2))
        (progn (push (jank-bench-run nil) off) (push (jank-bench-run t) on))
      (push (jank-bench-run t) on) (push (jank-bench-run nil) off))
    (push (/ (car on) (car off)) ratios))
  (let ((median (lambda (values)
                  (setq values (sort values #'<))
                  (/ (+ (nth 9 values) (nth 10 values)) 2.0))))
    (princ (format "20 pairs, 20k commands, median off %.6fs on %.6fs paired overhead %.3f%%\n"
                   (funcall median off) (funcall median on)
                   (* 100 (1- (funcall median ratios)))))))
