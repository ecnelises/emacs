;; SPDX-License-Identifier: GPL-3.0-or-later
;; Run only in the private build directory prepared by ChezEditor.cmake.
;; Relative input names keep checkout paths out of the generated library.
(import (chezscheme))
(define-values (front-ends sources)
  (partition (lambda (s) (member s '("tty.scm" "gui.scm" "desktop-gui.scm")))
             (cdr (command-line))))
(define (output src) (string-append (path-root src) ".fasl"))
(unless (and (file-exists? "compile.scm") (pair? sources)
             (for-all (lambda (s) (and (equal? "cf" (path-parent s))
                                      (equal? "scm" (path-extension s)))) sources))
  (error 'compile "Expected staged cf libraries"))
(library-directories '("."))
(library-extensions '((".scm" . ".fasl")))
(compile-imported-libraries #t)
(generate-inspector-information #f)
;; Imported libraries share generated binding identities. Rebuild the
;; whole set in one heap when any source or the matching compiler changes.
(for-each (lambda (file) (when (file-exists? file) (delete-file file))) (map output sources))
(for-each
  (lambda (src)
    (unless (file-exists? (output src)) (compile-library src (output src))))
  sources)
(apply concatenate-object-files "editor.fasl" (map output sources))
(for-each (lambda (src) (compile-file src (output src))) front-ends)
