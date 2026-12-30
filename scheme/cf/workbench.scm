;; SPDX-License-Identifier: GPL-3.0-or-later
;; Project actions, buffers and history share the active session. Do not
;; keep a second registry or evaluate strings from the filesystem.
(library (cf workbench)
  (export workbench-commands)
  (import (chezscheme) (cf i18n) (cf interactive) (cf orderless) (cf files) (cf terminal-buffers))

  (define (dashboard ctx)
    (define slots (iota (ctx 'count)))
    (define recent (guard (c (else '())) (ctx 'recent)))
    (define projects (ctx 'projects recent))
    (define actions
      '(("Context actions" . "workbench-act")
        ("Project file" . "workbench-project-find-file")
        ("Browse directory" . "dired-jump")
        ("Open path" . "workbench-find-file")
        ("Scratch buffer" . "workbench-scratch")
        ("Editing tutorial" . "help-with-tutorial")
        ("Learn Scheme" . "scheme-tutorial")
        ("Edit init.scm" . "edit-user-init-file")
        ("Terminal" . "workbench-project-terminal")
        ("Search project" . "workbench-project-search")
        ("Git status" . "workbench-git-status")
        ("GitHub" . "workbench-github-dispatch")
        ("FreshRSS" . "workbench-freshrss")
        ("Open notes" . "workbench-open-notes")
        ("Agenda" . "org-agenda")
        ("Open TODOs" . "consult-org-agenda")
        ("Capture" . "org-capture")
        ("Compile" . "workbench-project-compile")
        ("Test project" . "workbench-project-test")))
    (define entries
      (append
        (map (lambda (row) (cons (string-append (ui-text "Action  ") (ui-text (car row))) (cons 'call (cdr row))))
             (filter (lambda (row) (ctx 'page-available? (cdr row))) actions))
        (map (lambda (i)
               (cons (format (ui-text "Buffer ~a ~a") (if (ctx 'dirty? i) "*" " ") (ctx 'buffer-label i))
                     (cons 'buffer i))) slots)
        (map (lambda (s) (cons (string-append (ui-text "Buffer  ") (terminal-buffer-label s))
                               (cons 'terminal s))) (terminal-buffers))
        (map (lambda (s) (cons (string-append (ui-text "Project  ") s) (cons 'project s))) projects)
        (map (lambda (s) (cons (string-append (ui-text "Recent  ") s) (cons 'recent s))) recent)))
    (let* ((picked (ctx 'pick (ui-text "Workbench") (orderless-filter entries))) (target (cdr picked)))
      (case (car picked)
        ((call) (ctx 'page 'call target))
        ((project) (ctx 'project 'file target))
        ((buffer) (ctx 'jump target #f) "Buffer")
        ((terminal) target)
        ((recent) (ctx 'open-recent target) "Opened recent file"))))

  (define (workbench-commands . options)
    (define (tool name doc keys action)
      (session-command name doc keys (lambda (ctx) (ctx 'project action))))
    (unless (or (null? options) (and (null? (cdr options)) (string? (car options))
                                     (positive? (string-length (car options)))))
      (error 'workbench "Expected an optional notes file"))
    (append
      (list
        (session-command "workbench-open-workbench" "Show the Workbench home buffer."
                         '#("C-c W" "s-W" "C-; w" "C-c ; w") (lambda (ctx) (ctx 'page 'home)))
        (session-command "workbench-search" "Search actions, buffers, projects and history."
                         '#() dashboard)
        (session-command "workbench-find-file" "Open or create a file."
                         '#() (lambda (ctx) (ctx 'page 'find)))
        (session-command "workbench-scratch" "Start an untitled buffer."
                         '#() (lambda (ctx) (ctx 'page 'scratch)))
        (session-command "consult-yank-pop" "Filter recent copies and replace the last yank."
                         '#("M-y" "C-c y" "s-V") (lambda (ctx) (ctx 'yank-pop)))
        (session-command "kill-ring-clear" "Forget all text in the session kill ring."
                         '#() (lambda (ctx) (ctx 'clear-kills)))
        (session-command "dired" "Visit a directory." '#("C-x d")
                         (lambda (ctx) (ctx 'page 'directory)))
        (session-command "dired-jump" "Visit the directory at this file." '#("C-x C-j" "s-J")
                         (lambda (ctx) (ctx 'page 'jump)))
        (tool "remote-revert-buffer" "Re-read an SSH file as an undoable edit."
              '#("C-x p R") 'remote-revert)
        (tool "remote-disconnect" "Close idle native file and job channels."
              '#() 'remote-disconnect)
        (session-command "workbench-git-status" "Inspect changes and choose a Git action."
                         '#("C-c g" "s-M") (lambda (ctx) (ctx 'project 'git ctx))))
      (if (null? options) '()
          (list (session-command "workbench-open-notes" "Open the configured notes file." '#("C-c n" "s-H")
                                 (lambda (ctx) (ctx 'open (car options)) "Notes"))))))
)
