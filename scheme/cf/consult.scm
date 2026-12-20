;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf consult)
  (export consult-commands)
  (import (chezscheme) (cf interactive) (cf orderless) (cf org-outline) (cf syntax)
          (cf files) (cf recovery))

  ;; Only inspect a chosen match, never move point or create a buffer
  ;; while previewing. Retain the original revision for the final jump.
  (define (preview ctx target)
    (define disk? (vector? target))
    (define path (if disk? (vector-ref target 0) (ctx 'buffer-path (car target))))
    (define at (if disk? (vector-ref target 2) (cdr target)))
    (define s
      (if disk?
          (let ((source (and (not (file-symbolic-link? path)) (load-source path))))
            (unless (and source (equal? (content-id source) (vector-ref target 1)))
              (error 'consult "Agenda file changed. Search again"))
            source)
          (ctx 'visible (car target))))
    (define n (string-length s))
    (define start
      (let loop ((i at) (above 3))
        (cond ((zero? i) 0)
              ((not (char=? #\newline (string-ref s (- i 1)))) (loop (- i 1) above))
              ((zero? above) i)
              (else (loop (- i 1) (- above 1))))))
    (define (location pos)
      (if disk? (vector path (vector-ref target 1) pos) (cons (car target) pos)))
    (define lines
      (let loop ((i start) (below 3) (out '()))
        (let* ((end (or (find-string s "\n" i) n)) (hit? (<= i at end))
               (label (string-append (if hit? "=> " "   ") (substring s i end)))
               (next (cons (cons label (if hit? target (location i))) out)))
          (if (or (= end n) (and (> i at) (= below 1)))
              (reverse next)
              (loop (+ end 1) (if (> i at) (- below 1) below) next)))))
    (ctx 'pick (string-append "Preview " (path-last path))
         (orderless-filter
           (append (list (cons "Visit match" target) '("Back to results" . back)) lines))))

  (define (jump ctx title entries . options)
    (define search (orderless-filter entries))
    (define preview? (and (pair? options) (car options)))
    (define (select)
      (let loop ()
        (let* ((chosen (ctx 'pick title search))
               (target (if preview? (preview ctx chosen) chosen)))
          (if (eq? target 'back) (loop) target))))
    (when (null? entries) (error 'consult "No candidates"))
    (let ((target (select)))
      (cond ((string? target) (ctx 'open-recent target))
            ((vector? target)
             (ctx 'visit-file-at (vector-ref target 0) (vector-ref target 1) (vector-ref target 2)))
            (else (ctx 'jump (car target) (cdr target))))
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

  (define (imenu ctx preview?)
    (let* ((s (ctx 'view 'visible))
           (entries
             (case (ctx 'mode)
               ((org) (org-index s))
               (else (let-values (((defs refs issue) (language-index (ctx 'mode) s #f))) defs)))))
      (jump ctx "Imenu"
        (map (lambda (entry)
               (let ((row (vector-ref (ctx 'view 'line-at (car entry)) 0)))
                 (cons (format "~a  ~a" (+ 1 row) (cdr entry)) (cons (ctx 'slot) (car entry)))))
             entries) preview?)))

  ;; Include planning metadata in the searchable label without interpreting
  ;; dates in source blocks, drawers or unrelated child headings.
  (define (planning rows index)
    (let* ((next (and (< (+ index 1) (vector-length rows)) (vector-ref rows (+ index 1))))
           (line (and next (not (row-literal? next)) (trim-left (row-body next)))))
      (if (and line (or (starts? line "DEADLINE:") (starts? line "SCHEDULED:")))
          (string-append "  " line) "")))

  (define (tasks ctx files preview?)
    (define entries '())
    (define seen (make-hashtable string-hash string=?))
    (define size 0)
    (define (reserve! n)
      (set! size (+ size n))
      (when (> size 4194304) (error 'consult "Agenda exceeds 4M characters")))
    (define (scan file s target)
      (let ((rows (org-scan s)))
        (do ((j 0 (+ j 1))) ((= j (vector-length rows)))
          (let ((row (vector-ref rows j)))
            (when (and (> (row-level row) 0) (equal? (org-task-state (org-title row)) "TODO"))
              (let ((label (string-append (path-last file) "  " (row-body row) (planning rows j))))
                (set! entries (cons (cons label (target (row-start row))) entries))))))))
    ;; Prefer the live view, including narrowing and unsaved edits. Keep
    ;; unopened files off the buffer list until a result is accepted.
    (for-each
      (lambda (i)
        (when (eq? (ctx 'buffer-mode i) 'org)
          (let ((file (ctx 'buffer-path i)))
            (unless (null? files) (hashtable-set! seen (absolute-path file) #t))
            (reserve! (ctx 'visible-size i))
            (scan file (ctx 'visible i) (lambda (pos) (cons i pos))))))
      (iota (ctx 'count)))
    (for-each
      (lambda (file)
        (let ((path (if (starts? file "~/")
                        (path-build (getenv "HOME") (substring file 2 (string-length file)))
                        file)))
          (when (file-exists? path)
            (let ((name (absolute-path path)))
              (unless (hashtable-contains? seen name)
                (when (file-symbolic-link? name) (error 'consult "Use the real agenda file path"))
                (hashtable-set! seen name #t)
                (let* ((s (or (load-source name) (error 'consult "Agenda file disappeared")))
                       (revision (content-id s)))
                  (reserve! (string-length s))
                  (scan name s (lambda (pos) (vector name revision pos)))))))))
      files)
    (jump ctx "Open TODOs" (reverse entries) preview?))

  (define (consult-commands . options)
    (define toggle? (and (pair? options) (boolean? (car options))))
    (define preview? (and toggle? (car options)))
    (define files (if toggle? (cdr options) options))
    (unless (for-all (lambda (s) (and (string? s) (positive? (string-length s)))) files)
      (error 'consult "Expected agenda file names"))
    (list
      (session-command "consult-preview-mode" "Toggle context before jumping to a line, symbol or task."
                       '#("M-s p")
                       (lambda (ctx)
                         (set! preview? (not preview?))
                         (if preview? "Consult preview on" "Consult preview off")))
      (session-command "consult-line" "Filter lines in the accessible buffer."
                       '#("M-s l" "s-F")
                       (lambda (ctx) (jump ctx "Lines" (line-entries ctx (list (ctx 'slot))) preview?)))
      (session-command "consult-line-multi" "Filter lines in all open buffers."
                       '#("M-s L" "s-G")
                       (lambda (ctx)
                         (jump ctx "All lines" (line-entries ctx (iota (ctx 'count))) preview?)))
      (session-command "consult-imenu" "Jump to a Scheme definition or Org heading."
                       '#("M-g i" "s-I") (lambda (ctx) (imenu ctx preview?)))
      (session-command "consult-buffer" "Filter open buffers and recent files."
                       '#("C-c b" "s-B") buffers)
      (session-command "consult-recent-file" "Reopen a recent file."
                       '#("C-x C-r" "s-O") (lambda (ctx) (jump ctx "Recent files" (recent ctx))))
      (session-command "recentf-clear" "Clear the Scheme editor's recent file history."
                       '#() (lambda (ctx)
                              (unless (ctx 'confirm "Clear recent file history?") (error 'recentf "Cancelled"))
                              (ctx 'clear-recent)
                              "History cleared"))
      (session-command "consult-org-agenda" "Jump to a TODO in an open or configured Org file."
                       '#("C-c a" "s-Y") (lambda (ctx) (tasks ctx files preview?)))))
)
