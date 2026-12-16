;;; live-edit-benchmark.el --- Ordinary edits with a published root -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-snapshot)

(defun core-benchmark-live-edits ()
  "Time 1000 inserts and backspaces with and without a snapshot per edit."
  (let ((n (* 16 1024 1024))
        (gc-cons-threshold most-positive-fixnum))
    (dotimes (_ 3)
      (dolist (reader '(nil t))
        (with-temp-buffer
          (insert (make-string n ?a))
          (goto-char (+ 12345 (/ n 2)))
          (insert "x")
          (delete-char -1)
          (buffer-enable-undo)
          (cf-emacs-buffer-snapshot)
          (let ((start (current-time)) middle end)
            (dotimes (_ 1000)
              (insert "中")
              (when reader (cf-emacs-buffer-snapshot)))
            (setq middle (current-time))
            (dotimes (_ 1000)
              (delete-char -1)
              (when reader (cf-emacs-buffer-snapshot)))
            (setq end (current-time))
            (princ (format "reader=%s insert_us=%.3f delete_us=%.3f\n" reader
                           (* 1000 (float-time (time-subtract middle start)))
                           (* 1000 (float-time (time-subtract end middle))))))
          (unless (and (= n (buffer-size))
                       (equal (internal--snapshot-copy-text (internal--buffer-snapshot))
                              (make-string n ?a)))
            (error "Unexpected text after backspace")))
        (garbage-collect)))))

(defun core-benchmark-buffer-replace (&optional count ascii)
  "Compare one change and direct replacement with COUNT characters per side.
Use supplementary Han characters unless ASCII is non-nil."
  (let* ((n (or count 262144))
         (side (make-string n (if ascii ?x ?𠀀)))
         (replacement (if ascii "v" "文"))
         (expected (concat side replacement side))
         (gc-cons-threshold most-positive-fixnum))
    (dotimes (_ 3)
      (dolist (direct '(nil t))
        (with-temp-buffer
          (insert side side)
          (goto-char (1+ n))
          (insert replacement)
          (internal--buffer-snapshot)
          (let ((source (current-buffer)))
            (with-temp-buffer
              (insert side (if ascii "b" "字") side)
              (let ((old (internal--buffer-snapshot)))
                (garbage-collect)
                (let* ((start (current-time))
                       (_edit (replace-region-contents 1 (point-max) source
                                                       (and direct 0)))
                       (edited (current-time))
                       (root (internal--buffer-snapshot old))
                       (end (current-time)))
                  (unless (and (equal expected (internal--snapshot-copy-text root))
                               (equal expected (internal--snapshot-copy-text
                                                (internal--buffer-snapshot))))
                    (error "Incorrect replacement"))
                  (princ (format "direct=%s edit=%.3f ms total=%.3f ms copied=%d\n"
                                 direct
                                 (* 1000 (float-time (time-subtract edited start)))
                                 (* 1000 (float-time (time-subtract end start)))
                                 (internal--snapshot-copied-bytes root))))))))))))

;;; live-edit-benchmark.el ends here
