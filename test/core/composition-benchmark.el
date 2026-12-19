;;; composition-benchmark.el --- Long-line input probes -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-refactoring)

(defun core-composition--typing (enabled repeats)
  (let ((gc-cons-threshold 524288)
        (gc-cons-percentage 0.0)
        (jank-profiler-enabled enabled))
    (save-window-excursion
      (with-temp-buffer
        (switch-to-buffer (current-buffer))
        (insert (make-string 65536 ?中))
        (goto-char 32769)
        (buffer-enable-undo)
        (garbage-collect)
        (jank-profiler-reset)
        (let ((before gcs-done)
              (start (current-time)))
          (execute-kbd-macro [?字 ?🙂 127 127] repeats)
          (let* ((ms (* 1000 (float-time (time-since start))))
                 (collections (- gcs-done before))
                 (jank-profiler-enabled nil)
                 (rows (plist-get (jank-profiler-session) :by-kind))
                 (pause (alist-get 'gc-pause rows)))
            (unless (and (equal (buffer-string) (make-string 65536 ?中))
                         (= (point) 32769) (> collections 0)
                         (not (assq 'rope-materialize rows))
                         (or (not enabled)
                             (and (= (* 4 repeats) (plist-get (alist-get 'command rows) :count))
                                  (= collections (plist-get (alist-get 'gc-mark rows) :count)))))
              (error "Unexpected typing trace or buffer contents"))
            (list ms collections (plist-get pause :p95-upper)
                  (plist-get pause :ge8330us))))))))

(defun core-benchmark-composition-typing (pairs)
  "Alternate recording on and off for PAIRS of CJK editing macros."
  (core-composition--typing nil 500)
  (core-composition--typing t 500)
  (dotimes (i pairs)
    (let* ((first (zerop (% i 2)))
           (a (core-composition--typing first 5000))
           (b (core-composition--typing (not first) 5000))
           (on (if first a b))
           (off (if first b a)))
      (princ (format "20k commands off=%.3f on=%.3f ms GCs=%d/%d P95-upper=%s ge8330us=%s\n"
                     (car off) (car on) (cadr off) (cadr on)
                     (nth 2 on) (nth 3 on))))))

(defun core-benchmark-composition ()
  "Time point adjustment on long lines with and without rule triggers."
  (let ((gc-cons-threshold most-positive-fixnum)
        (jank-profiler-enabled t))
    (dolist (sample '("中" "天地玄黄宇宙洪荒" "这是一次混合文字输入。ABC 123 "
                      "the quick brown fox jumps over the lazy dog " "Hello 👋 中文 "
                      "中文👋文字" "中文👋🏽文字" varied))
      (save-window-excursion
        (with-temp-buffer
          (switch-to-buffer (current-buffer))
          (let ((text (if (eq sample 'varied)
                          (with-temp-buffer
                            (dotimes (i 65536)
                              (insert-char (if (< (% i 7) 2)
                                               (+ ?a (% i 26))
                                             (+ #x4e00 (% (* 7919 i) 20000)))))
                            (buffer-string))
                        (substring (apply #'concat
                                          (make-list (1+ (/ 65536 (length sample))) sample))
                                   0 65536))))
            (insert text)
            (goto-char 32769)
            (buffer-enable-undo)
            (garbage-collect)
            (jank-profiler-reset)
            (let ((start (current-time)))
              (execute-kbd-macro [?字 ?🙂 127 127] 100)
              (let* ((ms (* 1000 (float-time (time-since start))))
                     (rows (plist-get (jank-profiler-session) :by-kind)))
                (unless (and (= 400 (plist-get (alist-get 'command rows) :count))
                             (not (assq 'rope-materialize rows))
                             (equal text (buffer-string)) (= (point) 32769))
                  (error "Long-line macro changed buffer or rebuilt a raw view"))
                (princ (format "%.3f ms %S\n" ms sample))))))))))

(defun core-benchmark-composition-queries (&optional buffer-match styled)
  "Time point queries and count shaping calls during warmup.
With BUFFER-MATCH save a live buffer match instead of string offsets.
With STYLED t add overlapping text and overlay faces.
Use `fragmented' for per-character metadata or `remapped' for a
buffer-local default face scale.  Use `font-lock' for an Emacs Lisp
comment or `alternating' to scale every other sample in that comment."
  (require 'cl-lib)
  (dolist (sample '("中文👋🏽文字" "中文é文字" "中文👋文字" "中文👍🏾文字" "中文👨‍👩‍👧文字"
                    "👋🏽文👋🏻字"))
    (save-window-excursion
      (with-temp-buffer
        (switch-to-buffer (current-buffer))
        (insert (apply #'concat (make-list 320 sample)) "尾")
        (cond
         ((memq styled '(font-lock alternating))
          (goto-char (point-min))
          (insert ";; ")
          (emacs-lisp-mode)
          (when (eq styled 'alternating)
            (font-lock-add-keywords
             nil `((,(concat "\\(" (regexp-quote sample) "\\)"
                             (regexp-quote sample))
                    (1 '(:height 1.5) t))) 'append))
          (font-lock-ensure)
          (syntax-propertize (point-max))
          (unless (and parse-sexp-lookup-properties
                       (>= syntax-propertize--done (point-max))
                       (eq (get-text-property (+ 4 (length sample)) 'face)
                           'font-lock-comment-face)
                       (or (eq styled 'font-lock)
                           (equal (get-text-property 4 'face) '(:height 1.5))))
            (error "Expected a fully fontified Lisp comment"))
          (goto-char (point-max)))
         ((eq styled 'fragmented)
          (put-text-property 1 (point-max) 'face '(:height 1.25))
          (dotimes (i (- (point-max) 2))
            (put-text-property (1+ i) (+ i 2) 'token-index i)))
         ((eq styled 'remapped)
          (setq-local face-remapping-alist '((default (:height 1.25) default))))
         (styled
          (let ((quarter (* 80 (length sample))))
            (put-text-property 1 (1+ (* 2 quarter)) 'face '(:height 1.25))
            (overlay-put (make-overlay (1+ quarter) (1+ (* 3 quarter)))
                         'face '(:height 1.5)))))
        (internal--buffer-snapshot)
        (let ((pos (1- (point-max)))
              (gc-cons-threshold most-positive-fixnum)
              (fn auto-composition-function)
              (calls 0))
          ;; Count callbacks once outside the timed loop.
          (let ((auto-composition-function
                 (lambda (&rest args)
                   (setq calls (1+ calls))
                   (apply fn args))))
            (find-composition pos))
          (garbage-collect)
          (if buffer-match
              (search-backward "尾")
            (string-match "text" "a text"))
          (let ((start (current-time))
                (before (car (memory-use-counts))))
            (dotimes (_ 100) (find-composition pos))
            (let ((elapsed (float-time (time-since start)))
                  (conses (- (car (memory-use-counts)) before)))
              (unless (and (equal (match-data t)
                                  (if buffer-match
                                      (list pos (1+ pos) (current-buffer))
                                    '(2 6)))
                           (internal--buffer-view-deferred-p t))
                (error "Composition changed match data or materialized the buffer"))
              (princ (format "Query %s %.3f ms %d conses %d warmup calls\n"
                             sample (* 1000 elapsed) conses calls)
                     'external-debugging-output))))))))

(defconst core-composition-source (expand-file-name load-file-name))

(defun core-composition--tty-child ()
  (let ((result
         (condition-case err
             (progn
               (unless (and (not noninteractive) (null window-system)
                            (eq (coding-system-base (terminal-coding-system)) 'utf-8))
                 (error "Expected an interactive UTF-8 terminal"))
               (with-temp-file (getenv "EMACS_TTY_REPORT")
                 (let ((standard-output (current-buffer)))
                   (core-benchmark-composition)))
               "ok")
           (error (error-message-string err)))))
    (with-temp-file (getenv "EMACS_TTY_OUTPUT") (insert result))
    (kill-emacs (if (equal result "ok") 0 1))))

(defun core-benchmark-composition-tty ()
  "Run the long-line macro with the interactive terminal shaper."
  (load (expand-file-name "tty-layout.el" (file-name-directory core-composition-source))
        nil t)
  (let ((process-environment (copy-sequence process-environment))
        (report (make-temp-file "tty-composition-")))
    (unwind-protect
        (progn
          (setenv "EMACS_TTY_REPORT" report)
          (core-tty-run core-composition-source "core-composition--tty-child")
          (with-temp-buffer
            (insert-file-contents report)
            (princ (buffer-string))))
      (delete-file report))))

;;; composition-benchmark.el ends here
