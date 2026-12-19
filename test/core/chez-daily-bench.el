;;; chez-daily-bench.el --- Warm Scheme command latency -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'cf-emacs-chez-edit)

(defun chez-bench-measure (label count setup run verify)
  (let (times)
    (dotimes (_ count)
      (with-temp-buffer
        (funcall setup)
        (buffer-enable-undo)
        (let ((start (current-time)))
          (funcall run)
          (push (* 1000 (float-time (time-since start))) times))
        (unless (funcall verify) (error "Incorrect result: %s" label))))
    (setq times (sort times #'<))
    (message "%s n=%d p50=%.3f p95=%.3f ms" label count
             (nth (1- (ceiling (* count 0.50))) times)
             (nth (1- (ceiling (* count 0.95))) times))))

(defun chez-daily-bench ()
  "Run after loading tools/chez/daily.el in a fresh batch Emacs."
  (chez-bench-measure "reload" 10 #'ignore #'chez-edit-reload
                      (lambda () (process-live-p chez-edit--worker)))
  (chez-bench-measure "duplicate" 200 (lambda () (insert "hello 世界"))
                      (lambda () (chez-edit-duplicate 1))
                      (lambda () (equal (buffer-string) "hello 世界\nhello 世界")))
  (chez-bench-measure "replace" 30
                      (lambda () (insert (make-string 100000 ?a) "xyz"))
                      (lambda () (let ((inhibit-message t))
                                   (chez-edit-replace "xyz" "Z" (vector (current-buffer)) t)))
                      (lambda () (and (= (buffer-size) 100001) (= (char-before (point-max)) ?Z)))))
