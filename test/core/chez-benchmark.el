;;; chez-benchmark.el --- Measure reviewed Chez calls -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-chez)

(defconst cf-chez-bench-dir
  (expand-file-name "../../tools/chez/" (file-name-directory load-file-name)))

(defun cf-chez-bench-call (worker)
  "Time dispatch through callback entry, checking the actual review afterwards."
  (let* (result elapsed
         (script (expand-file-name "trim-cursor.ss" cf-chez-bench-dir))
         (start (current-time))
         (receive (lambda (value)
                    (setq elapsed (float-time (time-since start)) result value)))
         (proc (if worker (cf-emacs-chez-call worker "trim-line" nil receive)
                 (cf-emacs-chez-peer script nil receive))))
    (unwind-protect
        (progn
          (with-timeout (5 (error "Chez benchmark timed out"))
            (while (not result) (accept-process-output proc 0.1)))
          (unless (and (vectorp result) (buffer-live-p (aref result 0)))
            (error "Expected review, got %S" result))
          (with-current-buffer (aref result 0)
            (unless (equal "中😀\r\n" (cf-emacs-snapshot-text (cf-emacs-review-snapshot)))
              (error "Wrong proposal")))
          (* 1000 elapsed))
      (when (and (vectorp result) (buffer-live-p (aref result 0)))
        (kill-buffer (aref result 0)))
      (when (and (not worker) (process-live-p proc)) (delete-process proc)))))

(defun cf-chez-benchmark (iterations)
  "Alternate ITERATIONS pairs of warm and one-shot reviewed edits."
  (with-temp-buffer
    (insert "中😀  \r\n")
    (goto-char 1)
    (let* (startup once warm
           (start (current-time))
           (worker (cf-emacs-chez-start
                    (expand-file-name "editor.ss" cf-chez-bench-dir)
                    (lambda (_ names)
                      (setq startup (if (vectorp names)
                                        (* 1000 (float-time (time-since start)))
                                      names))))))
      (unwind-protect
          (progn
            (while (not startup) (accept-process-output worker 0.1))
            (message "Startup %.3f ms" startup)
            (cf-chez-bench-call worker)
            (cf-chez-bench-call nil)
            (dotimes (i iterations)
              (if (zerop (% i 2))
                  (progn (push (cf-chez-bench-call worker) warm)
                         (push (cf-chez-bench-call nil) once))
                (push (cf-chez-bench-call nil) once)
                (push (cf-chez-bench-call worker) warm)))
            (cl-mapc (lambda (mode samples)
                       (let ((sorted (sort samples #'<)))
                         (message "%s n=%d P50 %.3f ms P95 %.3f ms" mode iterations
                                  (nth (1- (ceiling iterations 2)) sorted)
                                  (nth (1- (ceiling (* 95 iterations) 100)) sorted))))
                     '(one-shot resident) (list once warm)))
        (when (process-live-p worker) (cf-emacs-chez-stop worker))))))

;;; chez-benchmark.el ends here
