;; SPDX-License-Identifier: GPL-3.0-or-later
;; Inferior interpreters are ordinary term buffers. The editor never
;; imports the source or evaluates it in its own interaction environment.
(library (cf inferior)
  (export inferior-commands)
  (import (chezscheme) (cf interactive) (cf inferior-input)
          (only (cf evaluate) worker-command) (only (cf paths) ssh-path?)
          (only (cf term) open-inferior-buffer!) (only (cf runtime) mode-default-key!)
          (only (cf development) resolve-program) (only (cf hooks) editor-tool registered-modes))

  (define (arguments mode)
    (let* ((argv (or (editor-tool 'repl mode)
                     (and (eq? mode 'scheme) (append (worker-command) '("repl")))
                     (error 'repl "No interpreter configured" mode)))
           (program (resolve-program (car argv))))
      (unless program (error 'repl "Cannot find interpreter" (car argv)))
      (cons program (cdr argv))))

  (define (source ctx mode what)
    (let-values (((p m) (ctx 'selection)))
      (case what
        ((region)
         (unless (and m (not (= m p))) (error 'repl "Select a region to send"))
         (when (> (abs (- p m)) 262144) (error 'repl "Select at most 262144 characters"))
         (ctx 'view 'read (min p m) (max p m)))
        (else
         (when (> (ctx 'view 'size) 1048576)
           (error 'repl "Narrow to the form or select a region"))
         (let* ((text (ctx 'visible (ctx 'slot)))
                (r (interaction-range mode text p (eq? what 'last))))
           (substring text (car r) (cdr r)))))))

  (define (invoke ctx mode what)
    (define slot (ctx 'slot))
    (define dir (ctx 'buffer-directory slot))
    (define stamp (ctx 'stamp))
    (define scope (ctx 'scope))
    (when (or (ssh-path? (ctx 'path)) (ssh-path? dir))
      (error 'repl "Use a local buffer for an inferior interpreter"))
    (when (and what (not (eq? mode (ctx 'mode)))) (error 'repl "Choose a source buffer" mode))
    (unless (file-directory? dir) (error 'repl "No working directory" dir))
    (when (and (eq? what 'file) (not (zero? scope)))
      (error 'repl "Widen before loading the entire file"))
    (let* ((file (and (eq? what 'file) (ctx 'script-path mode)))
           (input (and what (interaction-bytes mode
                              (if file (load-interaction mode file) (source ctx mode what)))))
           (argv (arguments mode)))
      (when input
        (unless (ctx 'confirm
                  (if file (format "Load saved ~a in the local ~a REPL?" (path-last file) mode)
                      (format "Send ~a to the local ~a REPL?"
                        (case what
                          ((region) "region")
                          ((last) (if (eq? mode 'ocaml) "last phrase" "last expression"))
                          (else (if (eq? mode 'ocaml) "phrase" "definition")))
                        mode)))
          (error 'repl "Cancelled"))
        (unless (and (= stamp (ctx 'stamp)) (= scope (ctx 'scope))
                     (eq? mode (ctx 'buffer-mode slot)) (equal? dir (ctx 'buffer-directory slot))
                     (or (not file) (equal? file (ctx 'script-path mode))))
          (error 'repl "Source changed. Send again")))
      (open-inferior-buffer! ctx dir mode argv input)))

  (define (inferior-commands)
    (define (commands mode open region current last file)
      (define (cmd name what description)
        (session-command (symbol->string name) (format "~a ~a REPL." description mode) '#()
          (lambda (ctx) (invoke ctx mode what))))
      (when (assq mode (registered-modes))
        (mode-default-key! mode "C-c C-z" open)
        (mode-default-key! mode "C-c C-r" region)
        (mode-default-key! mode "C-c C-l" file)
        (mode-default-key! mode "C-c C-d" current)
        (mode-default-key! mode "C-c C-e" (if (eq? mode 'ocaml) current last))
        ;; Keep Scheme's live editor extension keys.
        (unless (eq? mode 'scheme)
          (mode-default-key! mode "C-M-x" current)
          (mode-default-key! mode "C-x C-e" last)))
      (list (cmd open #f "Open the local")
            (cmd file 'file "Load the saved file in the")
            (cmd region 'region "Send the active region to the")
            (cmd current 'current "Send the form at point to the")
            (cmd last 'last "Send the preceding form to the")))
    (append
      (commands 'scheme 'run-scheme 'scheme-send-region 'scheme-send-definition
                'scheme-send-last-sexp 'scheme-load-file)
      (commands 'racket 'racket-repl 'racket-send-region 'racket-send-definition
                'racket-send-last-sexp 'racket-enter)
      (commands 'ocaml 'ocaml-repl 'ocaml-eval-region 'ocaml-eval-phrase
                'ocaml-eval-last-phrase 'ocaml-load-file))))
