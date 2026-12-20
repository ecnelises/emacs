;; SPDX-License-Identifier: GPL-3.0-or-later
;; A reload publishes complete entries. The menu and both key readers
;; consume the same (name, title, keys, arguments, group) descriptors.
(library (cf registry)
  (export define-command command-group register-editor-commands read-binding binding-picker)
  (import (chezscheme) (cf interactive) (cf orderless))

  (define-syntax define-command
    (lambda (stx)
      (syntax-case stx ()
        ((_ name (a doc) (b key ...) (c category) (d (ctx) body ...))
         (and (identifier? #'name) (identifier? #'ctx)
              (equal? (syntax->datum #'(a b c d)) '(title keys group run)))
         #'(define name
             (grouped (session-command (symbol->string 'name) doc (vector key ...)
                        (lambda (ctx) body ...)) category))))))

  (define (grouped h group)
    (cons (vector-append (car h) (vector group)) (cdr h)))
  (define (command-group spec)
    (if (> (vector-length spec) 4) (vector-ref spec 4) "Scheme"))

  (define projects
    '(("workbench-project-find-file" "Find Project File" file "C-x p f" "C-c f" "s-p")
      ("workbench-project-search" "Search Project" search "C-x p g" "M-s r" "s-g")
      ("workbench-directory-search" "Search Directory" directory-search "C-x p G" "s-D")
      ("workbench-project-diagnostics" "Check Sources" diagnostics "C-x p d" "C-c l d" "M-g e" "s-;")
      ("find-definition" "Go to Definition" definition "M-." "C-x p ." "s-t")
      ("find-references" "Find References" references "M-?" "C-x p r" "s-u")
      ("complete-symbol" "Complete Identifier" complete "M-/" "s-\\")
      ("list-definitions" "List Definitions" index "C-x p i" "s-i")
      ("go-back" "Go Back" back "M-," "C-x p ," "s-y")
      ("workbench-project-terminal" "Project Terminal" terminal "C-x p s" "C-c e" "C-c t" "C-c T" "s-4")
      ("run-scheme-script" "Run Saved Scheme Script" script "C-x p e" "s-5")
      ("workbench-project-compile" "Compile" compile "C-x p c" "s-9")
      ("workbench-project-test" "Test" test "C-x p t" "s-8")
      ("stop-job" "Stop Job" stop "C-x p k" "s-.")
      ("build-output" "Build Output" output "C-x p o" "s-7")
      ("next-error" "Next Error" next-error "C-x p n" "C-x `" "s-6")))

  (define (command-entry group invoke row)
    (let ((action (caddr row)))
      (grouped (session-command (car row) (cadr row) (list->vector (cdddr row))
                 (lambda (ctx) (invoke ctx action))) group)))

  (define (project-entry row)
    (command-entry "Project"
      (lambda (ctx op)
        (case op
          ((terminal) 'terminal)
          ((complete) (ctx 'complete))
          (else (ctx 'project op)))) row))

  (define (prefix? part s)
    (let ((n (string-length part)))
      (and (< n (string-length s)) (string=? part (substring s 0 n))
           (char=? #\space (string-ref s n)))))

  (define (binding-picker entries prefix pick)
    (define rows
      (apply append
        (map (lambda (entry)
               (let ((spec (car entry)))
                 (map (lambda (key)
                        (cons (format "~a   ~a    ~a" key (vector-ref spec 0) (vector-ref spec 1)) entry))
                      (filter (lambda (key) (or (not prefix) (prefix? prefix key)))
                              (vector->list (vector-ref spec 2)))))) entries)))
    (when (null? rows) (error 'keys "No bindings for prefix"))
    (pick (or prefix "Bindings") (orderless-filter rows)))

  ;; The prefix is already consumed. Printable suffixes can come from one
  ;; grouped PTY read. Only the requested characters are taken from it.
  (define (read-binding entries prefix next pick . first)
    (let loop ((prefix prefix) (pending first))
      (let* ((ch (if (null? pending) (next) (car pending)))
             (token (cond ((char? ch) (string ch))
                          ((memv ch '(7 cancel)) (error 'keys "Cancelled"))
                          ((and (integer? ch) (<= 1 ch 26))
                           (string-append "C-" (string (integer->char (+ 96 ch)))))
                          (else (error 'keys "Invalid key"))))
             (key (string-append prefix " " token)))
        (cond ((find (lambda (entry) (member key (vector->list (vector-ref (car entry) 2)))) entries))
              ((eqv? ch #\?) (binding-picker entries prefix pick))
              ((exists (lambda (entry)
                         (exists (lambda (k) (prefix? key k)) (vector->list (vector-ref (car entry) 2))))
                       entries) (loop key '()))
              (else (error 'keys (string-append "Unbound key " key)))))))

  (define (register-editor-commands entries)
    (define seen (make-hashtable string-hash string=?))
    (define prefixes (make-hashtable string-hash string=?))
    (define (verify-key key)
      (when (or (zero? (string-length key)) (hashtable-contains? prefixes key)
                (hashtable-contains? seen key))
        (error 'profile (string-append "Conflicting key " key)))
      (do ((i 0 (+ i 1))) ((= i (string-length key)))
        (when (char=? (string-ref key i) #\space)
          (let ((prefix (substring key 0 i)))
            (when (or (zero? i) (= i (- (string-length key) 1))
                      (hashtable-contains? seen prefix))
              (error 'profile (string-append "Conflicting prefix " key)))
            (hashtable-set! prefixes prefix #t))))
      (hashtable-set! seen key #t))
    (define (add-keys h)
      (let* ((spec (vector-copy (car h)))
             (more (case (string->symbol (vector-ref spec 0))
                     ((duplicate) '("C-c d")) ((goto-line) '("M-g g"))
                     ((find-next) '("s-f")) ((replace) '("s-r")) (else '()))))
        (vector-set! spec 2 (list->vector
          (append (vector->list (vector-ref spec 2))
                  (filter (lambda (k) (not (member k (vector->list (vector-ref spec 2))))) more))))
        (cons spec (cdr h))))
    (define handlers
      (append (map add-keys entries) (map project-entry projects)
        (list (session-command "reload-profile" "Reload Scheme profile" '#("C-c , R")
                 (lambda (ctx) 'reload))
              (session-command "group-undo" "Undo last command" '#("C-c , z")
                 (lambda (ctx) 'undo))
              (session-command "describe-bindings" "Find a key or command and run it."
                 '#("C-c , h" "s-K") (lambda (ctx) (ctx 'bindings binding-picker))))))
    (for-each
      (lambda (h)
        (let ((spec (car h)))
          (unless (and (string? (command-group spec)) (positive? (string-length (command-group spec))))
            (error 'profile "Expected a nonempty command group"))
          (verify-key (string-append "command:" (vector-ref spec 0)))
          (for-each verify-key (vector->list (vector-ref spec 2)))))
      handlers)
    handlers))
