;; SPDX-License-Identifier: GPL-3.0-or-later
;; Standalone user profile. Keep C-c e available for Workbench's terminal.
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf peer) (cf daily) (cf editor) (cf hooks) (cf org) (cf consult) (cf workbench)
        (cf actions) (cf services) (cf profile) (cf palette))

;; Set to #f in a personal profile to skip optional packages on reload.
(define workbench-enabled? #t)

;; Restore point only when the saved file contents still match.
(remember-positions! #t)
(recent-files! 300)
(kill-ring-limit! 60)
(anzu-mode! #t)
(automatic-completion! #t)
(editor-display! 'light 'code #t "IBM Plex Mono" 17 "PingFang SC")
;; Store an explicit choice beside editor state. A fresh installation
;; keeps the palette selected by editor-display! above until then.
(let* ((home (getenv "HOME"))
       (state (or (getenv "CHEZ_EDITOR_STATE") (and home (path-build home ".chez-editor")))))
  (editor-theme! #f (and state (path-absolute? state) (path-build state "theme.local"))))

(editor-defaults!)

;; Change values to a one-argument procedure to transform inserted text.
(define input-filter values)
(profile-serve
  (editor-commands "C-c ," input-filter
    (if workbench-enabled?
        (append (org-commands) (consult-commands) (workbench-commands)
                (action-commands) (service-commands))
        '())))
