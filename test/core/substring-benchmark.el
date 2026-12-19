;;; substring-benchmark.el --- Measure scattered Unicode reads -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-snapshot)
(require 'core-raw-fixture
         (expand-file-name "raw-fixture" (file-name-directory load-file-name)))

(defun core-benchmark-substrings ()
  "Time 1000 scattered 32-character reads in a fresh buffer per trial."
  (let ((text (apply #'concat (make-list 200000 "ab前😀z\n"))))
    (dotimes (_ 3)
      (dolist (backend '(gap rope))
        (with-temp-buffer
          (when (eq backend 'gap) (core-test-use-raw-text))
          (insert text)
          (when (eq backend 'rope) (cf-emacs-buffer-snapshot))
          (let ((start (current-time)) (sum 0))
            (dotimes (i 1000)
              (let* ((left (1+ (% (* i 29989) (- (length text) 32))))
                     (part (buffer-substring-no-properties left (+ left 32))))
                (setq sum (+ sum (string-bytes part)))))
            (unless (= sum 58750) (error "Unexpected byte count %d" sum))
            (princ (format "%s %.6f s, %d bytes\n"
                           backend (float-time (time-since start)) sum))))))))

(defun core-benchmark-literal-reads (&optional mib)
  "Compare matching prefixes and search both ways through MIB MiB of Han text."
  (let ((side (make-string (* (or mib 16) 262144) ?𠀀))
        (case-fold-search nil))
    (with-temp-buffer
      (insert "始" side "終")
      (internal--buffer-snapshot)
      (let ((other (current-buffer)))
        (with-temp-buffer
          (insert "始" side "末")
          (internal--buffer-snapshot)
          (dotimes (_ 3)
            (garbage-collect)
            (goto-char 1)
            (let* ((start (current-time))
                   (forward (search-forward "𠀀末"))
                   (mid (current-time))
                   (backward (search-backward "始𠀀"))
                   (end (current-time))
                   (compare (compare-buffer-substrings nil nil nil other nil nil))
                   (done (current-time)))
              (unless (and (= forward (point-max)) (= backward 1)
                           (= compare (- -2 (length side))))
                (error "Unexpected search or comparison result"))
              (princ (format "forward %.3f ms backward %.3f ms compare %.3f ms\n"
                             (* 1000 (float-time (time-subtract mid start)))
                             (* 1000 (float-time (time-subtract end mid)))
                             (* 1000 (float-time (time-subtract done end))))))))))))

(defun core-benchmark-regexp-reads (&optional mib raw)
  "Search and match a backreference in MIB MiB of Han text.
With RAW, start without an index."
  (let ((half (make-string (* (or mib 16) 131072) ?𠀀))
        (case-fold-search nil))
    (with-temp-buffer
      (when raw (core-test-use-raw-text))
      (insert "始" half ":" half "終")
      (unless raw (internal--buffer-snapshot))
      (dotimes (_ 3)
        (garbage-collect)
        (goto-char 1)
        (let* ((start (current-time))
               (forward (re-search-forward "[終]$"))
               (mid (current-time))
               (backward (re-search-backward "^始."))
               (end (current-time))
               (matched (looking-at "始\\([^:]+\\):\\1終"))
               (done (current-time)))
          (unless (and (= forward (point-max)) (= backward 1) matched
                       (= (match-end 0) (point-max))
                       (= (match-end 1) (+ 2 (length half))))
            (error "Incorrect regexp match"))
          (princ (format "forward %.3f ms backward %.3f ms backref %.3f ms\n"
                         (* 1000 (float-time (time-subtract mid start)))
                         (* 1000 (float-time (time-subtract end mid)))
                         (* 1000 (float-time (time-subtract done end))))))))))

(defun core-benchmark-regexp-promotion (&optional mib)
  "Promote MIB MiB of raw text to a Rope during syntax lookup."
  (let ((half (make-string (* (or mib 16) 131072) ?𠀀))
        (case-fold-search nil))
    (dotimes (_ 3)
      (with-temp-buffer
        (core-test-use-raw-text)
        (insert "始" half ": " half "終")
        (goto-char 1)
        (setq-local parse-sexp-lookup-properties t
                    syntax-propertize--done (length half)
                    syntax-propertize-function
                    (lambda (_start _end) (internal--buffer-snapshot)))
        (garbage-collect)
        (let ((start (current-time)))
          (unless (and (looking-at "^始\\([^:]+\\):\\s-\\1終$")
                       (= (match-end 0) (point-max))
                       (internal--snapshot-root))
            (error "Incomplete match or missing root"))
          (princ (format "promotion %.3f ms deferred %S\n"
                         (* 1000 (float-time (time-since start)))
                         (internal--buffer-view-deferred-p))))))))

(defun core-benchmark-replace-match ()
  "Swap two 8 MiB captures with undo disabled and a retained original."
  (let ((a (make-string 2097152 ?𠀀))
        (b (make-string 2097152 ?😀)))
    (dotimes (_ 3)
      (with-temp-buffer
        (insert a b)
        (let ((old (internal--buffer-snapshot))
              (mid (1+ (length a))))
          (set-match-data (list 1 (point-max) 1 mid mid (point-max)))
          (let ((start (current-time)))
            (replace-match "\\2:\\1" t)
            (let ((ms (* 1000 (float-time (time-since start))))
                  (root (internal--snapshot-root)))
              (unless (and (equal (internal--snapshot-copy-text old) (concat a b))
                           (equal (internal--snapshot-copy-text root) (concat b ":" a))
                           (equal (buffer-string) (concat b ":" a)))
                (error "Incorrect capture swap"))
              (princ (format "%.3f ms, published root copied %d bytes\n"
                             ms (internal--snapshot-copied-bytes root))))))))))

(defun core-benchmark-skip ()
  "Scan 16 MiB forward and backward by character set and syntax."
  (dolist (ch '(?a ?𠀀))
    (with-temp-buffer
      (insert (make-string (/ (* 16 1024 1024) (string-bytes (string ch))) ch))
      (internal--buffer-snapshot)
      (goto-char 1)
      (dotimes (_ 3)
        (princ (format "%c" ch))
        (dolist (op '(skip-chars-forward skip-chars-backward
                      skip-syntax-forward skip-syntax-backward))
          (let* ((start (current-time))
                 (n (funcall op "^ "))
                 (ms (* 1000 (float-time (time-since start)))))
            (unless (= (abs n) (buffer-size)) (error "Incomplete %s" op))
            (princ (format " %.3f" ms))))
        (terpri)))))

(defun core-benchmark-columns ()
  "Measure column scans over 1 MiB with a published root and a middle gap."
  (dolist (ch '(?\s ?a ?𠀀))
    (with-temp-buffer
      (let ((n (/ 1048576 (string-bytes (string ch)))))
        (insert (make-string n ch))
        (goto-char (1+ (/ n 2)))
        (insert "x")
        (delete-char -1)
        (internal--buffer-snapshot)
        (dotimes (_ 3)
          (goto-char (point-min))
          (current-column)
          (goto-char (point-max))
          (let* ((start (current-time))
                 (cols (if (= ch ?\s) (current-indentation) (current-column)))
                 (ms (* 1000 (float-time (time-since start)))))
            (unless (= cols (* n (char-width ch))) (error "Bad column %d" cols))
            (princ (format "U+%04X %.3f ms\n" ch ms))))))))

;;; substring-benchmark.el ends here
