;; SPDX-License-Identifier: GPL-3.0-or-later
;; Inspect the active profile. Never run a tool, load a package or connect
;; to a remote machine just to find out whether a workflow is configured.
(library (cf health)
  (export check-health-command)
  (import (chezscheme) (cf interactive) (cf special)
          (only (cf packages) registered-packages loaded-packages package-problems bundled-problems)
          (only (cf git-query) git-program)
          (only (cf files) ssh-path? native-ssh-path?)
          (only (cf runtime) project-server-program project-setting)
          (only (cf hooks) editor-tool editor-server-candidates)
          (only (cf development) resolve-program local-shell-argv)
          (only (cf syntax) syntax-grammar-status))

  (define (try thunk) (guard (c (else #f)) (thunk)))
  (define (local label program setting)
    (let ((found (and program (try (lambda () (resolve-program program))))))
      (page-text label
        (or found (format "Missing ~a  (~a)" (or program "program") setting)))))
  (define (language-tools view mode)
    (define path (view 'path))
    (define remote? (ssh-path? path))
    (define root (if remote? path (view 'project-root)))
    (define server (and (or (not remote?) (native-ssh-path? path))
                        (project-server-program root mode)))
    (define (configured kind title setting)
      (let ((argv (editor-tool kind mode)))
        (and argv (local title (car argv) setting))))
    (filter values
      (list (page-heading (format "Current buffer   ~a" mode))
            (page-text "Syntax" (syntax-grammar-status mode))
            (cond ((not server)
                   (let ((names (and (not remote?) (editor-server-candidates mode))))
                     (and names
                          (page-text "Eglot"
                            (format "Missing ~{~a~^ or ~}  (editor-server!)" names)))))
                  (remote? (page-text "Eglot" (format "~a  (remote, not checked)" (car server))))
                  (else (local "Eglot" (car server)
                          (if (project-setting root mode 'eglot-server-program)
                              "project-default!" "editor-server!"))))
            (and (not remote?) (configured 'format "Formatter" "editor-formatter!"))
            (and (not remote?) (configured 'run "Runner" "editor-runner!"))
            (and (not remote?) (configured 'repl "REPL" "editor-runner!"))
            (and (not remote?) (configured 'test "Tests" "editor-runner!"))
            (and (not remote?) (configured 'debug-adapter "Debugger" "editor-debug-adapter!")))))
  (define (tools)
    (define config (editor-tool 'remote 'ssh-config))
    (append
      (list (page-heading "Local programs")
            (page-text "Git" (or (try git-program) "Missing git  (Magit, project file list)"))
            (local "Shell" (try (lambda () (car (local-shell-argv)))) "terminal")
            (local "OpenSSH" "ssh" "remote projects"))
      (if config
          (list (page-text "SSH config"
                  (if (try (lambda () (file-regular? (car config)))) (car config)
                      "Missing file  (editor-ssh-config!)"))) '())))
  (define (packages view)
    (define issues (append (package-problems) (bundled-problems)))
    (append
      (list (page-heading "Scheme packages")
            (page-link (format "~a registered   ~a loaded   ~a problems"
                         (length (registered-packages)) (length (loaded-packages)) (length issues))
                       "list-packages" "RET manage packages"))
      (map (lambda (problem) (page-text (symbol->string (car problem)) (cdr problem))) issues)
      (if (and (view 'available? "magit-status") (view 'available? "org-agenda"))
          '() (list (page-text "Check workbench-enabled? and optional commands in init.scm")))))
  (define (report view)
    (append (language-tools view (view 'mode)) (tools) (packages view)))
  (define check-health-command
    (session-command "check-health" "Check active tools and Scheme packages without running them." '#()
      (lambda (ctx)
        (show-page! ctx "*Health*" report '((#\l . "list-packages"))
                    "l packages   g refresh   q return")))))
