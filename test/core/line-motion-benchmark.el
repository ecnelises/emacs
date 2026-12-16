;;; line-motion-benchmark.el --- Compare gap and indexed motion -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-snapshot)
(require 'core-gap-fixture
         (expand-file-name "gap-fixture" (file-name-directory load-file-name)))

(defun core-benchmark-line-motion ()
  "Time repeated long jumps before and after publishing a full root."
  (with-temp-buffer
    (core-test-use-gap)
    (setq-local cache-long-scans nil)
    (insert (apply #'concat (make-list 200000 "前😀abc\n\n中x\ny\n")))
    (dolist (backend '(gap rope))
      (when (eq backend 'rope) (cf-emacs-buffer-snapshot))
      (unless (eq (not (null (internal--snapshot-restrict (internal--snapshot-root)))) (eq backend 'rope))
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

(defun core-benchmark-syntax-read (mib)
  "Measure first word motion and repeated syntax scans on MIB MiB."
  (let ((gc-cons-threshold most-positive-fixnum)
        (row (concat "(abc 漢한か𠀀)" (make-string 44 ?x) "\n")))
    (with-temp-buffer (insert row) (goto-char 2) (forward-word))
    (unless (= 64 (string-bytes row)) (error "Unexpected row size"))
    (dotimes (_ 3)
      (garbage-collect)
      (with-temp-buffer
        (internal--buffer-snapshot)
        (insert (concat (apply #'concat (make-list 1024 row))
                        (make-string (- (* mib (ash 1 18)) 16384) ?𠀀)))
        (goto-char 2)
        (unless (internal--buffer-view-deferred-p) (error "View already filled"))
        (let* ((start (current-time))
               (_word (forward-word))
               (elapsed (float-time (time-since start)))
               (end (1+ (* 1024 (length row))))
               (tick (current-time)))
          (unless (= 5 (point)) (error "Unexpected word boundary"))
          (dotimes (_ 10)
            (unless (= 0 (car (parse-partial-sexp 1 end)))
              (error "Unbalanced expression")))
          (princ (format "%d MiB motion %.3f ms scan %.3f ms deferred %s\n"
                         mib (* 1000 elapsed) (* 100 (float-time (time-since tick)))
                         (internal--buffer-view-deferred-p))))))))

;;; line-motion-benchmark.el ends here
