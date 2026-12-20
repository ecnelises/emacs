;; SPDX-License-Identifier: GPL-3.0-or-later
;; Project actions, buffers and history share the active session. Do not
;; keep a second registry or evaluate strings from the filesystem.
(library (cf workbench)
  (export workbench-commands)
  (import (chezscheme) (cf interactive) (cf orderless) (cf files))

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
        ("Terminal" . "workbench-project-terminal")
        ("Search project" . "workbench-project-search")
        ("Git status" . "workbench-git-status")
        ("GitHub" . "workbench-github-dispatch")
        ("FreshRSS" . "workbench-freshrss")
        ("Open notes" . "workbench-open-notes")
        ("Agenda" . "consult-org-agenda")
        ("Capture" . "org-capture")
        ("Compile" . "workbench-project-compile")
        ("Test project" . "workbench-project-test")))
    (define entries
      (append
        (map (lambda (row) (cons (string-append "Action  " (car row)) (cons 'call (cdr row))))
             (filter (lambda (row) (ctx 'available? (cdr row))) actions))
        (map (lambda (i)
               (cons (format "Buffer ~a ~a" (if (ctx 'dirty? i) "*" " ") (ctx 'buffer-path i))
                     (cons 'buffer i))) slots)
        (map (lambda (s) (cons (string-append "Project  " s) (cons 'project s))) projects)
        (map (lambda (s) (cons (string-append "Recent  " s) (cons 'recent s))) recent)))
    (let* ((picked (ctx 'pick "Workbench" (orderless-filter entries))) (target (cdr picked)))
      (case (car picked)
        ((call) (ctx 'call target))
        ((project) (ctx 'project 'file target))
        ((buffer) (ctx 'jump target #f) "Buffer")
        ((recent) (ctx 'open-recent target) "Opened recent file"))))

  (define (workbench-commands . options)
    (define (tool name doc keys action)
      (session-command name doc keys (lambda (ctx) (ctx 'project action))))
    (unless (or (null? options) (and (null? (cdr options)) (string? (car options))
                                     (positive? (string-length (car options)))))
      (error 'workbench "Expected an optional notes file"))
    (append
      (list
        (session-command "workbench-open-workbench" "Find actions, open buffers, projects and recent files."
                         '#("C-c W" "s-W" "C-; w" "C-c ; w") dashboard)
        (session-command "workbench-find-file" "Open or create a file."
                         '#() (lambda (ctx) (ctx 'open (ctx 'prompt "Open file: ")) "Opened file"))
        (session-command "workbench-scratch" "Start an untitled buffer."
                         '#() (lambda (ctx) (ctx 'new) "New buffer"))
        (session-command "consult-yank-pop" "Filter recent copies and replace the last yank."
                         '#("M-y" "C-c y" "s-V") (lambda (ctx) (ctx 'yank-pop)))
        (session-command "kill-ring-clear" "Forget all text in the session kill ring."
                         '#() (lambda (ctx) (ctx 'clear-kills)))
        (session-command "dired" "Browse a directory by path." '#("C-x d")
          (lambda (ctx)
            (let* ((path (ctx 'prompt "Directory (RET here): "))
                   (dir (cond ((equal? path "") (path-parent (absolute-path (ctx 'path))))
                              ((equal? path "~") (getenv "HOME"))
                              ((and (>= (string-length path) 2) (equal? (substring path 0 2) "~/"))
                               (path-build (getenv "HOME") (substring path 2 (string-length path))))
                              (else (absolute-path path)))))
              (ctx 'project 'directory dir))))
        (tool "dired-jump" "Browse, filter and sort the current directory." '#("C-x C-j" "s-J") 'directory)
        (session-command "workbench-git-status" "Inspect changes and choose a Git action."
                         '#("C-c g" "s-M") (lambda (ctx) (ctx 'project 'git ctx))))
      (if (null? options) '()
          (list (session-command "workbench-open-notes" "Open the configured notes file." '#("C-c n" "s-H")
                                 (lambda (ctx) (ctx 'open (car options)) "Notes"))))))
)
