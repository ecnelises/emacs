;;; buffer-load-benchmark.el --- Decode and first snapshot -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-snapshot)

(defun core-benchmark-buffer-load ()
  "Time a 16 MiB UTF-8 visit and its first public snapshot."
  (let ((path (make-temp-file "buffer-load-"))
        (row (concat "😀中" (make-string 56 ?x) "\n"))
        (coding-system-for-read 'utf-8-unix)
        (coding-system-for-write 'utf-8-unix)
        (gc-cons-threshold most-positive-fixnum))
    (unwind-protect
        (progn
          (with-temp-buffer
            (insert row)
            (dotimes (_ 18) (insert-buffer-substring (current-buffer)))
            (write-region (point-min) (point-max) path nil 'silent))
          (dotimes (_ 3)
            (garbage-collect)
            (let ((buf (generate-new-buffer "buffer-load")))
              (unwind-protect
                  (with-current-buffer buf
                    (let* ((start (current-time))
                           (_visit (insert-file-contents path t))
                           (loaded (current-time))
                           (snapshot (cf-emacs-buffer-snapshot))
                           (end (current-time))
                           (size (* (ash 1 18) (length row))))
                      (unless (and (= (buffer-size) size)
                                   (= (1- (position-bytes (point-max))) (* 16 1024 1024))
                                   (equal row (cf-emacs-snapshot-text
                                               snapshot (- size (length row)) size)))
                        (error "Incorrect decoded snapshot"))
                      (princ (format "load %.3f ms, snapshot %.3f ms, total %.3f ms\n"
                                     (* 1000 (float-time (time-subtract loaded start)))
                                     (* 1000 (float-time (time-subtract end loaded)))
                                     (* 1000 (float-time (time-subtract end start)))))))
                (kill-buffer buf)))))
      (delete-file path))))

;;; buffer-load-benchmark.el ends here
