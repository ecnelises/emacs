;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf consult)
  (export consult-commands)
  (import (chezscheme) (cf interactive) (cf orderless) (cf org-outline) (cf source))

  (define (jump ctx title entries)
    (when (null? entries) (error 'consult "No candidates"))
    (let ((target (ctx 'pick title (orderless-filter entries))))
      (if (string? target) (ctx 'open-recent target)
          (ctx 'jump (car target) (cdr target)))
      title))

  (define (recent ctx)
    (map (lambda (s) (cons (string-append "Recent  " s) s)) (ctx 'recent)))

  (define (buffers ctx)
    (jump ctx "Buffers"
      (append
        (map (lambda (i)
               (cons (format "~a ~a ~a" (if (ctx 'dirty? i) "*" "-")
                             (ctx 'buffer-mode i) (ctx 'buffer-path i))
                     (cons i #f)))
             (iota (ctx 'count)))
        (guard (c (else '())) (recent ctx)))))

  (define (line-entries ctx slots)
    (define out '())
    (define count 0)
    (define size 0)
    (for-each
      (lambda (i)
        (let* ((name (if (null? (cdr slots)) "" (string-append (path-last (ctx 'buffer-path i)) ":")))
               (n (ctx 'visible-size i)))
          (set! size (+ size n))
          (when (> size 4194304) (error 'consult "Over 4M characters. Narrow or search one buffer"))
          (let ((s (ctx 'visible i)))
            (let loop ((from 0) (number 1))
              (when (< from n)
                (let* ((end (or (find-string s "\n" from) n))
                       (to (if (and (> end from) (char=? (string-ref s (- end 1)) #\return))
                               (- end 1) end)))
                  (when (> to from)
                    (set! count (+ 1 count))
                    (when (> count 100000) (error 'consult "Over 100000 lines. Narrow first"))
                    (set! out (cons (cons (format "~a~a  ~a" name number (substring s from to))
                                          (cons i from)) out)))
                  (loop (+ end 1) (+ number 1))))))))
      slots)
    (reverse out))

  (define (imenu ctx)
    (let* ((s (ctx 'view 'visible))
           (entries
             (case (ctx 'mode)
               ((org) (org-index s))
               ((scheme)
                (let-values (((defs refs issue) (scheme-index s #f))) defs))
               (else (error 'consult "Select a Scheme or Org buffer")))))
      (jump ctx "Imenu"
        (map (lambda (entry)
               (let ((row (vector-ref (ctx 'view 'line-at (car entry)) 0)))
                 (cons (format "~a  ~a" (+ 1 row) (cdr entry)) (cons (ctx 'slot) (car entry)))))
             entries))))

  (define (tasks ctx)
    (define entries '())
    (for-each
      (lambda (i)
        (when (eq? (ctx 'buffer-mode i) 'org)
          (let ((file (path-last (ctx 'buffer-path i))))
            (for-each
              (lambda (entry)
                (let* ((label (cdr entry)) (first (find-string label " " 0)))
                  (when (and first (starts? (trim-left (substring label first (string-length label))) "TODO "))
                    (set! entries (cons (cons (string-append file "  " label) (cons i (car entry))) entries)))))
              (org-index (ctx 'visible i))))))
      (iota (ctx 'count)))
    (jump ctx "Open TODOs" (reverse entries)))

  (define (consult-commands)
    (list
      (session-command "consult-line" "Filter lines in the accessible buffer."
                       '#("M-s l" "s-F")
                       (lambda (ctx) (jump ctx "Lines" (line-entries ctx (list (ctx 'slot))))))
      (session-command "consult-line-multi" "Filter lines in all open buffers."
                       '#("M-s L" "s-G")
                       (lambda (ctx) (jump ctx "All lines" (line-entries ctx (iota (ctx 'count))))))
      (session-command "consult-imenu" "Jump to a Scheme definition or Org heading."
                       '#("M-g i" "s-I") imenu)
      (session-command "consult-buffer" "Filter open buffers and recent files."
                       '#("C-c b" "s-B") buffers)
      (session-command "consult-recent-file" "Reopen a recent file."
                       '#("C-x C-r" "s-O") (lambda (ctx) (jump ctx "Recent files" (recent ctx))))
      (session-command "recentf-clear" "Clear the Scheme editor's recent file history."
                       '#() (lambda (ctx)
                              (unless (ctx 'confirm "Clear recent file history?") (error 'recentf "Cancelled"))
                              (ctx 'clear-recent)
                              "History cleared"))
      (session-command "consult-org-agenda" "Jump to a TODO in an open Org file."
                       '#("C-c a" "s-Y") tasks)))
)
