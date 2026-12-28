;; SPDX-License-Identifier: GPL-3.0-or-later
;; Local formatting uses the live buffer as stdin and the file's name
;; for style lookup. Never pass the visited file as an input to write.
(library (cf clang-format)
  (export clang-formatter? clang-format-commands)
  (import (chezscheme) (cf files) (cf hooks) (cf tools)
          (only (cf interactive) session-command) (only (cf proposal) open-buffer-proposal!))

  (define (clang-formatter? mode)
    (let ((argv (and (memq mode '(c cpp objc objcpp)) (editor-tool 'format mode))))
      (and argv
           (let* ((file (string-downcase (path-last (native-path (car argv)))))
                  (name (if (equal? (path-extension file) "exe") (path-root file) file))
                  (n (string-length name)))
             (or (equal? name "clang-format")
                 (and (> n 13) (equal? (substring name 0 13) "clang-format-")
                      (for-all char-numeric? (string->list (substring name 13 n)))))))))

  (define (formatter ctx)
    (unless (clang-formatter? (ctx 'mode))
      (error 'clang-format "Configure clang-format for this C-family mode with editor-formatter!"))
    (editor-tool 'format (ctx 'mode)))

  (define (region ctx)
    (define argv (formatter ctx))
    (define-values (p m) (ctx 'selection))
    (unless (and m (not (= p m))) (error 'clang-format "Select lines to format"))
    ;; The high end is exclusive. Selecting up to the beginning of the
    ;; next line must not ask clang-format to reformat that line too.
    (let* ((first (ctx 'view 'line-at (min p m)))
           (last (ctx 'view 'line-at (- (max p m) 1)))
           (range (format "--lines=~a:~a" (+ 1 (vector-ref first 0)) (+ 1 (vector-ref last 0)))))
      (format-source! ctx (append argv (list range "--fail-on-incomplete-format"))
        (lambda (fresh text edit)
          ;; Clang can join a short function onto one line even when
          ;; only its body was selected. Review the whole change first.
          (let* ((end (vector-ref last 3))
                 (limit (if (and (> end 0) (char=? (string-ref text (- end 1)) #\newline))
                            (- end 1) end)))
            (and (not (<= (vector-ref first 2) (vector-ref edit 0) (vector-ref edit 1) limit))
                 (open-buffer-proposal! fresh "clang-format also changes surrounding lines" edit)))))))

  (define (clang-format-commands)
    (list (session-command "clang-format-region" "Format selected lines with clang-format."
                          '#("C-c l G") region)
          (session-command "clang-format-buffer" "Format the buffer with clang-format."
                          '#() (lambda (ctx) (format-source! ctx (formatter ctx) #f))))))
