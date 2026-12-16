;;; line-motion-benchmark.el --- Compare gap and indexed motion -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-snapshot)

(defun core-benchmark-line-motion ()
  "Time repeated long jumps before and after publishing a full root."
  (with-temp-buffer
    (setq-local cache-long-scans nil)
    (insert (apply #'concat (make-list 200000 "前😀abc\n\n中x\ny\n")))
    (dolist (backend '(gap rope))
      (when (eq backend 'rope) (cf-emacs-buffer-snapshot))
      (unless (eq (not (null (internal--snapshot-root))) (eq backend 'rope))
        (error "Expected %s" backend))
      (dotimes (_ 3)
        (let ((start (current-time)) (sum 0))
          (dotimes (_ 100)
            (goto-char (point-min))
            (forward-line 600000)
            (setq sum (+ sum (point)))
            (forward-line -400000)
            (setq sum (+ sum (point))))
          (unless (= sum 240000200) (error "Unexpected position sum %s" sum))
          (princ (format "%s %.6f s\n" backend (float-time (time-since start)))))))))

(defun core-benchmark-display-lines ()
  "Time 100 line number probes and one Tree-sitter position in 16 MiB."
  (with-temp-buffer
    (insert (apply #'concat (make-list 65536 (concat (make-string 85 ?中) "\n"))))
    (internal--buffer-snapshot)
    (dotimes (_ 3)
      (let ((start (current-time)) (sum 0))
        (dotimes (i 100)
          (setq sum (+ sum (line-number-at-pos (- (point-max) (* i 86))))))
        (unless (= sum (- (* 100 65537) 4950)) (error "Bad line sum"))
        (princ (format "lines %.3f ms" (* 1000 (float-time (time-since start))))))
      (when (fboundp 'treesit--linecol-cache-set)
        (treesit--linecol-cache-set 1 0 1)
        (let* ((start (current-time))
               (result (treesit--linecol-at (1- (point-max))))
               (ms (* 1000 (float-time (time-since start)))))
          (unless (equal result '(65536 . 255)) (error "Bad coordinates"))
          (princ (format " linecol %.3f ms" ms))))
      (terpri))))

(defun core-benchmark-parser-input ()
  "Time a fresh JSON parse with a published 4 MiB string payload."
  (require 'treesit)
  (dotimes (_ 3)
    (with-temp-buffer
      (insert "\"" (make-string 1048576 ?𠀀) "\"")
      (cf-emacs-buffer-snapshot)
      (unless (internal--snapshot-root) (error "Missing full root"))
      (let* ((parser (treesit-parser-create 'json))
             (start (current-time))
             (root (treesit-parser-root-node parser))
             (ms (* 1000 (float-time (time-since start)))))
        (unless (and (= (treesit-node-end root) (point-max))
                     (not (treesit-node-check root 'has-error)))
          (error "Invalid JSON parse"))
        (princ (format "JSON %.3f ms\n" ms))))))

;;; line-motion-benchmark.el ends here
