;; SPDX-License-Identifier: GPL-3.0-or-later
;; Exercise the bundled commands against real buffers, using no user profile.
(import (chezscheme))
(load-shared-object #f)
(define root (cadr (command-line)))
(library-extensions (cons '(".scm" . ".fasl") (library-extensions)))
(library-directories (cons root (library-directories)))
(when (file-regular? (path-build root "editor.fasl")) (load (path-build root "editor.fasl")))
(import (cf native) (cf hooks) (only (cf motion) word-range)
        (only (cf whitespace) whitespace-edits whitespace-text)
        (only (cf tools) format-edits-point)
        (only (cf mode-line) mode-line-caption mode-line-guides)
        (only (cf which-func) which-function-label)
        (only (cf runtime) with-buffer active-minor-modes mode-enabled? set-mode! set-local!))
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
(reindent "test.scm"
  (string-append "(define (f x)\r\n(let* ([a (+ 1 x)]\r\n[b (* a x)])\r\n"
                 "(if b\r\n(list 'one\r\nb)\r\n#f)\r\n)\r\n)\r\n")
  (string-append "(define (f x)\r\n  (let* ([a (+ 1 x)]\r\n         [b (* a x)])\r\n"
                 "    (if b\r\n        (list 'one\r\n              b)\r\n        #f)\r\n  )\r\n)\r\n"))
(reindent "test.sld"
  "(define-library (a b)\n(export f)\n(begin\n(define (f x)\n(+ x 1))))\n"
  "(define-library (a b)\n  (export f)\n  (begin\n    (define (f x)\n      (+ x 1))))\n")
(reindent "test.rkt"
  (string-append "#lang racket\n(define-values (x y)\n(values 0 1))\n(module+ test\n"
                 "(for/list ([v (in-range x y)])\n(match v\n[0 'zero]\n[_ v])))\n"
                 "(define (hi)\n(list 你好\n\"🍀\"))\n")
  (string-append "#lang racket\n(define-values (x y)\n  (values 0 1))\n(module+ test\n"
                 "  (for/list ([v (in-range x y)])\n    (match v\n      [0 'zero]\n      [_ v])))\n"
                 "(define (hi)\n  (list 你好\n        \"🍀\"))\n"))
(reindent "protected.rkt"
  (string-append "(begin\n#| a\n\t#| b |# |#\n#; (foo\n  bar)\n"
                 "\"line\n\tliteral   \"\n#<<END\n)  \nEND\n(你好 first\nnext))\n")
  (string-append "(begin\n  #| a\n\t#| b |# |#\n  #; (foo\n  bar)\n"
                 "  \"line\n\tliteral   \"\n  #<<END\n)  \nEND\n  (你好 first\n        next))\n"))
(example "one.scm" "(define (f x)\n(+ x 1))\n(define y\n2)\n"
  (lambda (run view text bounds undo)
    (view 'seek 2 #f)
    (run "indent-sexp")
    (check "(define (f x)\n  (+ x 1))\n(define y\n2)\n" (text))
    (check '(2 #f) (bounds))))
(for-each
  (lambda (source)
    (example "literal.rkt" source
      (lambda (run view text bounds undo)
        (view 'seek (view 'size) #f)
        (run "newline-indent")
        (check (string-append source "\n") (text))
        (undo)
        (check source (text)))))
  '("(foo \"trailing   " "(define x \"first\n\t last  " "(define x #<<EOT\n  literal  "))
(example "terminator.rkt" "(define x #<<EOT\n  literal  \nEOT"
  (lambda (run view text bounds undo)
    (view 'seek (view 'size) #f)
    (run "newline-indent")
    (check "(define x #<<EOT\n  literal  \nEOT\n  " (text))))

;; Long lines must not hide the opener from a later indentation command.
(let* ((prefix (string-append "(define message #<<END\r\n" (make-string 270000 #\x) "\r\n"))
       (source (string-append prefix "\tdata  \r\nEND\r\n)\r\n"))
       (at (string-length prefix)))
  (example "long.rkt" source
    (lambda (run view text bounds undo)
      (view 'seek at #f)
      (run "indent-for-tab-command")
      (check source (text))
      (view 'seek (+ at 7) #f)
      (run "newline-indent")
      (check (string-append prefix "\tdata  \r\n\r\nEND\r\n)\r\n") (text))
      (undo)
      (check source (text)))))
(let* ((body (apply string-append (make-list 6000 "  ; notes\n")))
       (before (string-append "(begin\n" body "x)\n"))
       (after (string-append "(begin\n" body "  x)\n")))
  (example "history.scm" before
    (lambda (run view text bounds undo)
      (define (tab!)
        (view 'seek (- (view 'size) 3) #f)
        (run "indent-for-tab-command"))
      (tab!)
      (check after (text))
      (undo)
      (view 'seek 0 6)
      (run "insert-text" "(f arg")
      (tab!)
      (check (string-append "(f arg\n" body "   x)\n") (text))
      (undo)
      (undo)
      (check before (text))
      (tab!)
      (check after (text)))))

(example "parts.cpp" "firstHTTPServer cafe\x301;Value"
  (lambda (run view text bounds undo)
    (with-buffer 'words 'cpp
      (lambda ()
        (set-mode! 'subword-mode #t)
        (check '(subword-mode)
               (filter (lambda (m) (memq m '(subword-mode superword-mode))) (active-minor-modes)))
        (for-each
          (lambda (pair)
            (do ((i (car pair) (+ 1 i))) ((= i (cdr pair)))
              (check pair (word-range view 'cpp i))))
          '((0 . 5) (5 . 9) (9 . 15) (16 . 21) (21 . 26)))
        (check #f (word-range view 'cpp 15))
        (set-mode! 'superword-mode #t)
        (check #f (mode-enabled? 'subword-mode))
        (check '(0 . 15) (word-range view 'cpp 8))))
    (with-buffer 'other 'cpp
      (lambda ()
        (check #f (mode-enabled? 'superword-mode))
        (check '(0 . 15) (word-range view 'cpp 8))))))

(let* ((source "a \r\tb  \r\n\tc\t \n \t\r \t")
       (edits (whitespace-edits source 0 (string-length source) 'cleanup #t 'text #f)))
  (check "a\r        b\r\n        c\n" (whitespace-text source edits))
  (check 10 (format-edits-point edits 4))
  (check 21 (format-edits-point edits 10))
  (check 23 (format-edits-point edits (string-length source)))
  (check #f (format-edits-point edits #f)))

(example "scope.rkt" "(module+ test\n  (define (calculate x) x)\n  (calculate 2))\n"
  (lambda (run view text bounds undo)
    (define reads 0)
    (define (read op . args)
      (when (eq? op 'visible) (set! reads (+ 1 reads)))
      (apply view op args))
    (with-buffer (gensym) 'racket
      (lambda ()
        (check "racket" (mode-line-caption "racket" read 0 20 #f))
        (set-mode! 'which-function-mode #t)
        (set-local! 'which-func-maxout 8)
        (check "racket" (mode-line-caption "racket" read 0 20 #f))
        (check 0 reads)
        (set-local! 'which-func-maxout 0)
        (check "racket  [calculate]" (mode-line-caption "racket" read 0 20 #f))
        (check "[test]" (which-function-label read 0 45 #f 'mode))
        (check "" (which-function-label read 0 (view 'size) #f 'mode))
        (check '() (mode-line-guides '() read 0 45 #f))
        (set-local! 'which-func-display 'header)
        (check "racket" (mode-line-caption "racket" read 0 20 #f))
        (check '("[test]") (mode-line-guides '() read 0 45 #f))
        (set-local! 'which-func-display 'mode-and-header)
        (check "[calculate]" (which-function-label read 0 20 #f 'mode))
        (check '("[calculate]" "Org") (mode-line-guides '("Org") read 0 20 #f))
        (check '("A" "B") (mode-line-guides '("A" "B") read 0 20 #f))
        (check 1 reads)
        (set-local! 'which-func-modes '(scheme))
        (check "" (which-function-label read 0 20 #f 'mode))))))

(example "items.txt" "TASK: wash\ntext\n"
  (lambda (run view text bounds undo)
    (with-buffer (gensym) 'text
      (lambda ()
        (set-mode! 'which-function-mode #t)
        (set-local! 'imenu-generic-expression '((#f "^task: \\([a-z]+\\)" 1)))
        (check "[wash]" (which-function-label view 0 11 #f 'mode))
        (set-local! 'case-fold-search #f)
        (check "" (which-function-label view 0 11 #f 'mode))))))

(define (enter-markdown command source expected)
  (example "test.md" source
    (lambda (run view text bounds undo)
      (view 'seek (view 'size) #f)
      (run command)
      (check expected (text))
      (check (list (string-length expected) #f) (bounds))
      (undo)
      (check source (text)))))
(enter-markdown "markdown-insert-list-item" "intro" "intro\n- ")
(enter-markdown "markdown-enter-key" "  - [X] 你好" "  - [X] 你好\n  - [ ] ")
(enter-markdown "newline-indent" "x\r\n> 009) [x] done" "x\r\n> 009) [x] done\r\n> 010) [ ] ")
(enter-markdown "newline-indent" ">> quote" ">> quote\n>> ")
(enter-markdown "newline-indent" "> * [ ] " "> ")
(enter-markdown "newline-indent" "- " "")
(enter-markdown "newline-indent" "* * *" "* * *\n")
(enter-markdown "newline-indent" "\r\n" "\r\n\r\n")
(enter-markdown "newline-indent" "~~~~\n~~~\n- [ ] code" "~~~~\n~~~\n- [ ] code\n")
(enter-markdown "newline-indent" "~~~\n~~~\n- ok" "~~~\n~~~\n- ok\n- ")
(example "tasks.md" "- head tail\n"
  (lambda (run view text bounds undo)
    (view 'seek 6 #f)
    (run "markdown-enter-key")
    (check "- head\n- tail\n" (text))
    (check '(9 #f) (bounds))))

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
