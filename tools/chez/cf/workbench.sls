;; SPDX-License-Identifier: GPL-3.0-or-later
;; Project actions, buffers and history share the active session. Do not
;; keep a second registry or evaluate strings from the filesystem.
(library (cf workbench)
  (export workbench-commands)
  (import (chezscheme) (cf interactive) (cf orderless))

  (define (dashboard ctx)
    (define slots (iota (ctx 'count)))
    (define recent (guard (c (else '())) (ctx 'recent)))
    (define projects (ctx 'projects recent))
    (define actions
      '(("Project file" . "workbench-project-find-file")
        ("Browse directory" . "dired-jump")
        ("Open path" . "workbench-find-file")
        ("Scratch buffer" . "workbench-scratch")
        ("Terminal" . "workbench-project-terminal")
        ("Search project" . "workbench-project-search")
        ("Git status" . "workbench-git-status")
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
                         '#("C-c W" "s-W") dashboard)
        (session-command "workbench-find-file" "Open or create a file."
                         '#() (lambda (ctx) (ctx 'open (ctx 'prompt "Open file: ")) "Opened file"))
        (session-command "workbench-scratch" "Start an untitled buffer."
                         '#() (lambda (ctx) (ctx 'new) "New buffer"))
        (session-command "workbench-project-terminal" "Open or resume the project terminal."
                         '#("C-c e" "C-c t" "C-x p s") (lambda (ctx) 'terminal))
        (session-command "consult-yank-pop" "Filter recent copies and replace the last yank."
                         '#("M-y" "C-c y" "s-V") (lambda (ctx) (ctx 'yank-pop)))
        (session-command "kill-ring-clear" "Forget all text in the session kill ring."
                         '#() (lambda (ctx) (ctx 'clear-kills)))
        (tool "workbench-project-find-file" "Filter project paths by file name or subsequence."
              '#("C-c f" "C-x p f") 'file)
        (tool "dired-jump" "Browse, filter and sort the current directory." '#("C-x C-j" "s-J") 'directory)
        (tool "workbench-git-status" "Inspect Git changes and visit a worktree diff line."
              '#("C-c g" "s-M") 'git)
        (tool "workbench-project-search" "Find text in the project." '#("C-x p g") 'search)
        (tool "workbench-directory-search" "Search from the current directory."
              '#("C-x p G" "s-D") 'directory-search)
        (tool "workbench-project-diagnostics" "Check the project's Scheme sources."
              '#("C-c l d" "C-x p d") 'diagnostics)
        (tool "workbench-project-compile" "Build from the project root." '#("C-x p c") 'compile)
        (tool "workbench-project-test" "Run tests from the project root." '#("C-x p t") 'test))
      (if (null? options) '()
          (list (session-command "workbench-open-notes" "Open the configured notes file." '#("C-c n" "s-H")
                                 (lambda (ctx) (ctx 'open (car options)) "Notes"))))))
)
