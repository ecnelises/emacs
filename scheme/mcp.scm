;; SPDX-License-Identifier: GPL-3.0-or-later
;; Headless MCP JSON-RPC 2.0 server entrypoint (revemacs --mcp [ROOT]).
(import (chezscheme))
(library-extensions (cons '(".scm" . ".fasl") (library-extensions)))
(define root (path-parent (car (command-line))))
(library-directories (cons root (library-directories)))
(define embedded? (equal? (cadr (command-line)) "@embedded"))
(load-shared-object (and (not embedded?) (cadr (command-line))))
(when (and embedded? (file-regular? (path-build root "editor.fasl")))
  (load (path-build root "editor.fasl")))
(import (cf native) (cf recovery) (cf mcp) (cf hooks))

(define rest (cddr (command-line)))
(define workspace-root
  (parameterize ((current-directory (if (pair? rest) (car rest) (current-directory))))
    (current-directory)))
(define-values (handlers startup-warning) (startup-editor-profile root))
(define-values (initial attach) (open-workspace '()))

(define (session run text selection undo redo switch view)
  (define workspace (attach text switch view))
  (mcp-serve! workspace-root workspace view))

(call-with-editor-view (filter (lambda (entry) (procedure? (cdr entry))) handlers)
                       initial session)
