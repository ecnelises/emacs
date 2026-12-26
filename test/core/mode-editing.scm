;; SPDX-License-Identifier: GPL-3.0-or-later
;; Exercise the bundled commands against real buffers, using no user profile.
(import (chezscheme))
(load-shared-object #f)
(define root (cadr (command-line)))
(library-extensions (cons '(".scm" . ".fasl") (library-extensions)))
(library-directories (cons root (library-directories)))
(when (file-regular? (path-build root "editor.fasl")) (load (path-build root "editor.fasl")))
(import (cf native) (cf hooks))
(putenv "CHEZ_EDITOR_PROFILE" (path-build root "init.scm"))
(putenv "CHEZ_EDITOR_STATE" "off")
(define commands (load-editor-profile root))
(define (check expected actual)
  (unless (equal? expected actual) (error 'mode "Unexpected edit" expected actual)))
(define (example file initial body)
  (call-with-editor-view commands (vector initial)
    (lambda (run text selection undo redo switch view)
      (view 'file-at (lambda (i) file))
      (body run view (lambda () (text 0)) (lambda () (call-with-values selection list)) undo))))

(for-each
  (lambda (command)
    (let ((source "  let x = \"*)\" (* nested *)\r\n  let y = 'a'\r\n"))
      (example "test.ml" source
        (lambda (run view text bounds undo)
          (view 'seek (view 'size) 0)
          (run command "(*")
          (check "  (* let x = \"*)\" (* nested *)\r\n  let y = 'a' *)\r\n" (text))
          (view 'seek 0 (view 'size))
          (run command "(*")
          (check source (text))
          (undo)
          (check "  (* let x = \"*)\" (* nested *)\r\n  let y = 'a' *)\r\n" (text))
          (undo)
          (check source (text))))))
  '("comment" "comment-line" "comment-dwim"))
(example "test.mli" "val x : int\r\n"
  (lambda (run view text bounds undo)
    (run "comment-dwim" "(*")
    (check (string-append "val x : int" (make-string 21 #\space) "(*  *)\r\n") (text))
    (check '(35 #f) (bounds))
    (run "comment-dwim" "(*")
    (check '(35 #f) (bounds))
    (undo)
    (check "val x : int\r\n" (text))))
(example "partial.ml" "let a = 1 *) b"
  (lambda (run view text bounds undo)
    (view 'seek 0 (view 'size))
    (check #t (guard (e (else #t)) (run "comment-dwim" "(*") #f))
    (check "let a = 1 *) b" (text))))

(define (reindent file before after)
  (example file before
    (lambda (run view text bounds undo)
      (view 'seek (view 'size) 0)
      (run "indent-region")
      (check after (text))
      (view 'seek 0 (view 'size))
      (run "indent-for-tab-command")
      (check after (text))
      (undo)
      (check before (text)))))
(reindent "test.ml"
  (string-append "module M = struct\r\ntype 'a t =\r\n| A\r\n| B of 'a\r\n"
                 "let f x =\r\nmatch x with\r\n| A -> 0\r\n| B x ->\r\nx\r\n"
                 "let s = {tag|[\r\n  let untouched = (\r\n|tag}\r\nend\r\n")
  (string-append "module M = struct\r\n  type 'a t =\r\n    | A\r\n    | B of 'a\r\n"
                 "  let f x =\r\n    match x with\r\n    | A -> 0\r\n    | B x ->\r\n      x\r\n"
                 "  let s = {tag|[\r\n  let untouched = (\r\n|tag}\r\nend\r\n"))
(reindent "test.ml"
  "let f x =\nlet y =\nx + 1\nin\nif y = 1 then\n0\nelse\ny\nlet g = 0\n"
  "let f x =\n  let y =\n    x + 1\n  in\n  if y = 1 then\n    0\n  else\n    y\nlet g = 0\n")
(example "main.ml" "let value = (* ] *)\r\n"
  (lambda (run view text bounds undo)
    (view 'seek 19 #f)
    (run "newline-indent")
    (check "let value = (* ] *)\r\n  \r\n" (text))
    (undo)
    (check "let value = (* ] *)\r\n" (text))))
