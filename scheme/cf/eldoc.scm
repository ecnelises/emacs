;; SPDX-License-Identifier: GPL-3.0-or-later
;; One read-only lookup for idle display, M-x and trusted extensions.
(library (cf eldoc)
  (export eldoc-commands eldoc-at make-eldoc-poller)
  (import (chezscheme) (cf interactive) (cf eldoc-scheme) (cf eldoc-ocaml)
          (only (cf budget) run-with-budget)
          (only (cf runtime) with-buffer current-major-mode editor-buffer-id buffer-value mode-enabled?)
          (only (cf hooks) mode-name))

  ;; Keep at most one source tree. A stamp is local to a document and
  ;; does not identify the accessible part of a narrowed buffer.
  (define cache #f)
  (define (source stamp scope read-text)
    (define mode (current-major-mode))
    (define key (list (editor-buffer-id) stamp scope mode))
    (unless (and cache (equal? (vector-ref cache 0) key))
      (let ((text (string->immutable-string (read-text))))
        (set! cache (vector key text
                      (delay
                        (case mode
                          ((scheme racket) (make-scheme-eldoc mode text))
                          ((ocaml) (make-ocaml-eldoc text))
                          (else (lambda (p) #f))))))))
    cache)

  ;; The first line goes to native status text. Keep line breaks in the
  ;; documentation buffer, never terminal escapes or embedded NULs.
  (define (plain s)
    (and (string? s)
         (let ((out (open-output-string)) (n (min 32768 (string-length s))))
           (let loop ((i 0) (start? #t))
             (if (= i n)
                 (and (not start?) (get-output-string out))
                 (let ((c (string-ref s i)))
                   (cond ((and start? (char-whitespace? c)) (loop (+ i 1) #t))
                         ((eqv? c #\return)
                          (newline out)
                          (loop (+ i (if (and (< (+ i 1) n) (eqv? (string-ref s (+ i 1)) #\newline)) 2 1)) #f))
                         ((memq (char-general-category c) '(Zl Zp)) (newline out) (loop (+ i 1) #f))
                         ((or (eqv? c #\newline) (not (eq? (char-general-category c) 'Cc)))
                          (write-char c out) (loop (+ i 1) #f))
                         (else (unless start? (write-char #\space out)) (loop (+ i 1) start?)))))))))
  (define (summary s)
    (and s
         (let loop ((i 0))
           (cond ((or (= i (string-length s)) (eqv? #\newline (string-ref s i))) (substring s 0 i))
                 ((= i 512) (string-append (substring s 0 511) "…"))
                 (else (loop (+ i 1)))))))

  (define (query stamp scope p read-text)
    (define mode (current-major-mode))
    (define functions (buffer-value 'eldoc-documentation-functions))
    (define compose? (eq? 'compose (buffer-value 'eldoc-documentation-strategy)))
    (define out (open-output-string))
    (define space 32768)
    (define (more?) (and (> space 2) (or (= space 32768) compose?)))
    (define (add! s)
      (let ((doc (plain s)))
        (when doc
          (unless (= space 32768)
            (display "\n\n" out)
            (set! space (- space 2)))
          (let ((n (min space (string-length doc))))
            (put-string out doc 0 n)
            (set! space (- space n))))))
    (and (or (pair? functions) (memq mode '(scheme racket ocaml)))
         (let* ((entry (source stamp scope read-text)) (text (vector-ref entry 1)))
           ;; Share one budget across the profile. Building the native
           ;; reader index for a large source file has a separate cost.
           (when (pair? functions)
             (run-with-budget
               (lambda ()
                 (do ((fs functions (cdr fs))) ((or (null? fs) (not (more?))))
                   (add! ((car fs) mode text p))))))
           (when (more?) (add! ((force (vector-ref entry 2)) p)))
           (and (< space 32768) (get-output-string out)))))

  (define (eldoc-at ctx)
    (let-values (((p m) (ctx 'selection)))
      (query (ctx 'stamp) (ctx 'scope) p (lambda () (ctx 'view 'visible)))))

  ;; Arm once per command. The hosts poll only in an empty echo area,
  ;; outside prompts, key prefixes, input methods and active completions.
  (define (make-eldoc-poller workspace view focused milliseconds)
    (define pending #f)
    (define before #f)
    (define revision #f)
    (define (arm!)
      (let ((i (focused)))
        (set! before (workspace 'id i))
        (set! revision (view 'stamp i))
        (set! pending (milliseconds))))
    (define (poll selection)
      (and pending
           (guard (c (else (set! pending #f) #f))
             (let* ((i (focused)) (id (workspace 'id i)) (stamp (view 'stamp i)))
               (with-buffer id (mode-name (workspace 'mode i))
                 (lambda ()
                   (cond
                     ((or (not (mode-enabled? 'eldoc-mode))
                          (and (buffer-value 'eldoc-print-after-edit)
                               (or (not (eq? id before)) (= stamp revision))))
                      (set! pending #f) #f)
                     ((< (- (milliseconds) pending) (* 1000 (buffer-value 'eldoc-idle-delay))) #f)
                     (else
                      (set! pending #f)
                      (let-values (((p m) (selection)))
                        (let ((limit (buffer-value 'eldoc-max-buffer-size)))
                          (and (or (not m) (= p m)) (or (zero? limit) (<= (view 'size) limit))
                               (summary (query stamp (view 'scope) p (lambda () (view 'visible)))))))))))))))
    (values arm! poll))

  (define-record-type doc-buffer (fields (mutable origin)))
  (define (open-doc ctx)
    (define doc (eldoc-at ctx))
    (unless doc (error 'eldoc "No documentation at point"))
    (let* ((id (ctx 'buffer-id (ctx 'slot)))
           (text (string-append doc "\n"))
           (existing (find (lambda (i) (doc-buffer? (ctx 'auxiliary i))) (iota (ctx 'count)))))
      (if existing
          (let ((st (ctx 'auxiliary existing)))
            (doc-buffer-origin-set! st id)
            (ctx 'jump existing #f)
            (ctx 'follow (lambda (fresh) (fresh 'refresh-output st text 0) "q return")))
          (begin
            (ctx 'make-auxiliary "*eldoc*" text (make-doc-buffer id) '(("q" . eldoc-quit)) #t 0 'special)
            "q return"))))
  (define (close-doc ctx)
    (let ((st (ctx 'auxiliary)))
      (unless (doc-buffer? st) (error 'eldoc "Not in the ElDoc buffer"))
      (ctx 'finish-auxiliary '() (doc-buffer-origin st) #f)
      ""))

  (define (eldoc-commands)
    (list
      (counted-command "eldoc-mode" "Show documentation at point after a pause." '#()
        (minor-mode-toggle 'eldoc-mode "ElDoc" #f))
      (counted-command "global-eldoc-mode" "Toggle idle documentation in supported modes." '#()
        (minor-mode-toggle 'eldoc-mode "ElDoc" #t))
      (session-command "eldoc-print-current-symbol-info" "Show the first line of documentation at point." '#()
        (lambda (ctx) (or (summary (eldoc-at ctx)) "No documentation at point")))
      (session-command "eldoc-doc-buffer" "Show documentation at point in a read-only buffer." '#() open-doc)
      (session-command "eldoc-quit" "Return from the ElDoc buffer." '#() close-doc))))
