;;; transaction-benchmark.el --- Time snapshot commits -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-snapshot)

(defun core-benchmark-transactions ()
  "Compare local edits and detached insertions with a warm gap."
  (let* ((n (* 16 1024 1024))
         (mid (/ n 2))
         (payload (make-string n ?a))
         (fragment (internal--snapshot-fragment payload))
         (gc-cons-threshold most-positive-fixnum))
    (dotimes (_ 3)
      (with-temp-buffer
        (insert payload)
        (buffer-enable-undo)
        (goto-char (1+ mid))
        (insert "b")
        (delete-char -1)
        (cf-emacs-buffer-snapshot)
        (let ((start (current-time)))
          (dotimes (i 100)
            (cf-emacs-apply-edits
             (cf-emacs-buffer-snapshot)
             (vector (vector mid (1+ mid) (if (zerop (% i 2)) "中" "a")))))
          (princ (format "100 replacements %.6f s\n" (float-time (time-since start)))))
        (unless (equal payload (internal--snapshot-copy-text (internal--buffer-snapshot)))
          (error "Unexpected final text")))
      (garbage-collect)
      (with-temp-buffer
        ;; Preallocate the gap outside the timed interval.
        (insert payload)
        (erase-buffer)
        (buffer-enable-undo)
        (let ((snapshot (cf-emacs-buffer-snapshot))
              (batch (list (vector 0 0 fragment)))
              (start (current-time)))
          (cf-emacs--apply-batch snapshot batch)
          (princ (format "16 MiB insertion %.6f s\n" (float-time (time-since start)))))
        (unless (equal payload (internal--snapshot-copy-text (internal--buffer-snapshot)))
          (error "Unexpected insertion")))
      (garbage-collect))))

;;; transaction-benchmark.el ends here
