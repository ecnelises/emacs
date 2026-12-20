;; SPDX-License-Identifier: GPL-3.0-or-later
;; A reload publishes complete entries. The menu and both key readers
;; consume the same (name, title, keys, arguments, group) descriptors.
(library (cf registry)
  (export define-command command-group register-editor-commands read-binding binding-picker)
  (import (chezscheme) (cf interactive) (cf orderless) (cf syntax) (cf tools) (cf display))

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

  (define-command workbench-format-buffer
    (title "Format Buffer") (keys "C-c l f" "s-|") (group "Code")
    (run (ctx) (format-buffer! ctx)))

  (define-command syntax-info
    (title "Syntax Information") (keys "C-c l i") (group "Code")
    (run (ctx)
      (when (> (ctx 'view 'size) 524288) (error 'syntax-info "Narrow to 512K characters first"))
      (let* ((data (analyze-source (ctx 'mode) (ctx 'view 'visible)))
             (issue (syntax-issue data)))
        (format "~a ~a   ~a definitions   ~a" (syntax-backend data) (ctx 'mode)
                (length (syntax-definitions data)) (if issue (cdr issue) "No syntax issues")))))

  (define language-commands
    '(("language-server-start" "Connect Language Server" start "C-c l s")
      ("language-server-reconnect" "Reconnect Server" reconnect "C-c l r")
      ("language-server-stop" "Stop Server" stop "C-c l k")
      ("language-server-rename" "Review Server Rename" rename "C-c l R")
      ("language-server-hover" "Type at Point" hover "C-c l h" "s-U")
      ("language-server-complete" "Server Completion" completion "C-c l /")
      ("language-server-definition" "Server Definition" definition "C-c l .")
      ("language-server-diagnostics" "Server Diagnostics" diagnostics "C-c l n")))

  (define (language-entry row)
    (command-entry "Code" (lambda (ctx op) (ctx 'language op)) row))

  (define display-commands
    '(("workbench-switch-theme" "Select Theme" theme "C-c ; t" "C-; t")
      ("workbench-toggle-theme" "Toggle Light or Dark" toggle "C-c ; T" "C-; T" "s-L")
      ("toggle-line-numbers" "Toggle Line Numbers" numbers "C-c ; n" "C-; n" "s-:")
      ("toggle-syntax" "Toggle Syntax Colors" syntax "C-c ; s" "C-; s")
      ("text-scale-increase" "Larger Type" larger "s-=" "s-+")
      ("text-scale-reset" "Reset Type Size" reset "s-0")
      ("focus-mode" "Focus Writing" focus "C-; f" "C-c ; f")
      ("text-scale-decrease" "Smaller Type" smaller "s--")))

  (define (display-entry row)
    (command-entry "View" adjust-display! row))

  (define windows
    '(("split-window" "Split and Show Next Buffer" split "C-x 2" "s-2")
      ("split-window-below" "Split Below" below "C-c w s")
      ("split-window-right" "Split Right" right "C-x 3" "C-c w v" "s-3")
      ("other-window" "Other Pane" other "C-x o" "C-c w w" "s-E")
      ("delete-window" "Close Pane" delete "C-x 0" "C-c w d")
      ("delete-other-windows" "Keep Only This Pane" only "C-x 1" "C-c w o" "s-1")
      ("balance-windows" "Balance Panes" balance "C-c w b")
      ("winner-undo" "Undo Layout" undo "C-c w u" "s-[")
      ("winner-redo" "Redo Layout" redo "C-c w r")
      ("save-window-layout" "Save Project Layout" save-layout "C-c w S")
      ("restore-window-layout" "Restore Project Layout" load-layout "C-c w R")
      ("workbench-tab-new-for-project" "New Project Tab" new-tab "C-x t 2" "C-x t p" "s-t")
      ("tab-next" "Next Tab" next-tab "C-x t o" "s-}")
      ("tab-previous" "Previous Tab" previous-tab "C-x t O" "s-{")
      ("tab-close" "Close Tab" close-tab "C-x t 0")
      ("switch-project" "Switch Open Project" switch-project "C-c w p")))

  (define (window-entry row)
    (command-entry "Window" (lambda (ctx op) (ctx 'window op)) row))

  (define projects
    '(("workbench-project-find-file" "Find Project File" file "C-x p f" "C-c f" "s-p")
      ("workbench-sidebar" "Toggle File Sidebar" sidebar "C-; b" "C-c ; b")
      ("workbench-sidebar-find" "Find in Sidebar" sidebar-find "C-; j" "C-c ; j")
      ("workbench-sidebar-refresh" "Refresh Sidebar" sidebar-refresh "C-; r" "C-c ; r")
      ("workbench-project-search" "Search Project" search "C-x p g" "M-s r" "s-g")
      ("workbench-directory-search" "Search Directory" directory-search "C-x p G" "s-D")
      ("workbench-project-diagnostics" "Check Sources" diagnostics "C-x p d" "C-c l d" "M-g e" "s-;")
      ("find-definition" "Go to Definition" definition "M-." "C-x p ." "s-,")
      ("find-references" "Find References" references "M-?" "C-x p r" "s-u")
      ("complete-symbol" "Complete Identifier" complete "M-/" "s-\\")
      ("list-definitions" "List Definitions" index "C-x p i" "s-i")
      ("go-back" "Go Back" back "M-," "C-x p ," "s-y")
      ("workbench-project-terminal" "Project Terminal" terminal "C-x p s" "C-c e" "C-c E" "C-c t" "C-c T" "s-4")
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
      (append (map add-keys entries) (map project-entry projects) (map window-entry windows)
              (map language-entry language-commands) (map display-entry display-commands)
        (list syntax-info workbench-format-buffer (session-command "reload-profile" "Reload Scheme profile" '#("C-c , R")
                 (lambda (ctx) 'reload))
              (session-command "group-undo" "Undo last command" '#("C-c , z")
                 (lambda (ctx) 'undo))
              (session-command "describe-bindings" "Find a key or command and run it."
                 '#("C-c , h" "s-K" "C-h B") (lambda (ctx) (ctx 'bindings binding-picker))))))
    (for-each
      (lambda (h)
        (let ((spec (car h)))
          (unless (and (string? (command-group spec)) (positive? (string-length (command-group spec))))
            (error 'profile "Expected a nonempty command group"))
          (verify-key (string-append "command:" (vector-ref spec 0)))
          (for-each verify-key (vector->list (vector-ref spec 2)))))
      handlers)
    handlers))
