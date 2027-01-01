;; SPDX-License-Identifier: GPL-3.0-or-later
(import (chezscheme))
(library-extensions (cons '(".scm" . ".fasl") (library-extensions)))
(library-directories (cons (caddr (command-line)) (library-directories)))
(load-shared-object (and (not (equal? (cadr (command-line)) "@embedded")) (cadr (command-line))))
(import (only (cf build) build-offset build-column-unit build-location)
        (cf json) (only (cf lsp-render) semantic-runs) (cf syntax) (cf source) (cf function-keys) (cf fold-index) (cf hi-lock)
        (cf org-archive) (cf org-outline) (cf org-startup) (cf org-calendar) (cf org-layout)
        (cf org-font-lock) (cf org-inline) (cf org-preview) (cf arguments) (cf uri) (cf markdown-links)
        (only (cf runtime) with-buffer fresh-runtime forget-buffer! runtime-ref runtime-set! mode-default!
              set-default! set-local! kill-local-variable! with-variable-bindings
              variable-source variable-names buffer-value default-value default-bound?)
        (only (cf imenu) imenu-index)
        (cf org-match) (cf orderless) (cf literal) (cf indent) (cf hooks) (cf development))
(define (check ok . values) (unless ok (apply error 'source "unexpected source index" values)))
(putenv "CHEZ_EDITOR_GRAMMARS" "")
;; A false value masks lower layers, including live display defaults.
;; Refresh display values without discarding other profile settings.
(fresh-runtime
  (lambda ()
    (define key 'syntax-highlighting)
    (define original (vector-ref (display-options) 2))
    (define (expect source value)
      (check (eq? source (variable-source key)) source)
      (check (eq? value (buffer-value key 'missing)) source value))
    (with-buffer 'values 'scheme
      (lambda ()
        (check (memq key (variable-names)))
        (check (not (buffer-value 'missing-setting #f)))
        (check (not (default-bound? 'missing-setting)))
        (check (eq? 'missing (default-value 'missing-setting 'missing)))
        (check (guard (c (else #t)) (default-value 'missing-setting) #f))
        (check (default-bound? key))
        (check (eq? original (default-value key)))
        (set-default! 'test-procedure car)
        (check (eq? car (default-value 'test-procedure)))
        (set-default! 'test-procedure #f)
        (check (and (default-bound? 'test-procedure) (not (default-value 'test-procedure 'missing))))
        (check (not (variable-source 'missing-setting)))
        (check (guard (c (else #t)) (buffer-value 'missing-setting) #f))
        (check (equal? "OrgMode" (buffer-value 'org-icalendar-combined-name)))
        (check (eq? 'profile (variable-source 'org-icalendar-combined-name)))
        (expect 'profile original)
        (set-display-option! 2 (not original))
        (expect 'profile (not original))
        (set-display-option! 2 original)
        (set-default! key #t)
        (expect 'default #t)
        (mode-default! 'scheme key #f)
        (expect 'major #f)
        (check (default-value key))
        (runtime-set! 'org-file-settings '((values (syntax-highlighting . #t))))
        (expect 'file #t)
        (set-local! key #f)
        (expect 'buffer #f)
        (with-variable-bindings (list (cons key #t))
          (lambda () (expect 'dynamic #t) (check (default-value key))))
        (expect 'buffer #f)
        (with-buffer 'other 'scheme (lambda () (expect 'major #f)))
        (kill-local-variable! key)
        (expect 'file #t)
        (forget-buffer! 'values)
        (expect 'major #f)
        (with-buffer 'other 'ocaml (lambda () (expect 'default #t)))))))
(for-each
  (lambda (prefix)
    (do ((i 1 (+ i 1))) ((> i 12))
      (let* ((key (string->symbol (format "~aF~a" prefix i)))
             (s (utf8->string (function-key-bytes key))))
        (check (eq? key (terminal-function-key (substring s 2 (string-length s)))) key s))))
  '("" "S-" "M-" "M-S-" "C-" "C-S-" "C-M-" "C-M-S-"))
(check (eq? 'F1 (terminal-function-key "11~")))
(check (eq? 'S-F11 (terminal-function-key "23;2~")))
(check (equal? (function-key-bytes 'F4) #vu8(27 79 83)))
(check (equal? (function-key-bytes 'C-F12) #vu8(27 91 50 52 59 53 126)))
(check (not (terminal-function-key "2;5~")))
(let ()
  (define (spans mode rule s)
    (hi-lock-spans mode (list #t rule) s 10))
  (check (equal? (spans 'scheme '(symbol "ok?" hi-yellow) "(ok? ok?1 x-ok? ok?)")
                 '#(#(11 14 #x410) #(26 29 #x410))))
  (check (equal? (spans 'racket '(symbol "a->b" hi-blue) "(a->b a->bc)")
                 '#(#(11 15 #x110))))
  (check (equal? (spans 'ocaml '(symbol "n'" hi-pink) "let n' = n''")
                 '#(#(14 16 #x510))))
  (check (equal? (spans 'ocaml '(symbol "let*" hi-green) "let* x = let** y")
                 '#(#(10 14 #x610))))
  (check (equal? (spans 'text '(regexp "id=\\([0-9]+\\)" hi-green 1) "😀id=42")
                 '#(#(14 16 #x610))))
  (check (equal? (spans 'text '(lines "a" hi-salmon) "a a\r\nna\r\nz")
                 '#(#(10 13 #x810) #(15 17 #x810))))
  (check (equal? (spans 'text '(phrase "one two" hi-yellow) "One  two\nONE TWO one\r\nTwo")
                 '#(#(10 18 #x410) #(27 35 #x410))))
  (check (equal? (hi-lock-spans 'text '(#t (regexp "xy" hi-blue) (regexp "x+" hi-green)) "xxxy" 4)
                 '#(#(4 6 #x610) #(6 8 #x110))))
  (check (equal? (highlight-spans '#(#(0 6 1) #(8 14 2)) '#(#(2 3 4) #(4 10 5) #(17 19 4)))
                 '#(#(0 2 1) #(2 3 4) #(3 4 1) #(4 10 5) #(10 14 2) #(17 19 4))))
  (check (equal? (spans 'text '(regexp "\\(x\\)" hi-blue 1) (make-string 21999 #\x))
                 '#(#(10 22009 #x110))))
  (check (equal? (spans 'text '(regexp "(a|b)" hi-pink) "a (A|b) b") '#(#(12 17 #x510))))
  (check (equal? (spans 'text '(regexp "Ab" hi-pink) "ab AB Ab") '#(#(16 18 #x510))))
  (check (equal? (spans 'text '(regexp "x*" hi-blue) (make-string 21000 #\y)) '#()))
  (check (equal? (hi-lock-spans 'text '(#f (regexp "x" hi-blue) (regexp "[" hi-pink)) "Xx" 0)
                 '#(#(1 2 #x110)))))
;; Logical and visible rows differ by cumulative hidden line counts.
;; Neither motion nor drawing the same revision needs more line queries.
(let ((reads 0) (scope 1) (shift 0)
      (ranges '((3 . 9) (11 . 13) (19 . 20) (27 . 44) (51 . 54))))
  (define (view op . args)
    (case op
      ((scope) scope)
      ((line-at) (set! reads (+ 1 reads)) (vector (+ shift (car args))))))
  (define (visible row)
    (not (exists (lambda (r) (< (car r) row (+ 1 (cdr r)))) ranges)))
  (define rows (fold-lines view ranges 7))
  (let loop ((i 0) (v -1))
    (when (<= i 60)
      (let ((j (if (visible i) (+ v 1) v)))
        (check (= (visible-line rows i) j) i j)
        (when (visible i) (check (= (step-line rows j) i) i j))
        (check (equal? (assv i ranges) (folded-row rows i)))
        (check (equal? (assv i ranges) (fold-at-end rows i)))
        (check (equal? (find (lambda (r) (= (cdr r) i)) ranges) (fold-edge rows i i)))
        (check (equal? (find (lambda (r) (< (car r) i (cdr r))) ranges)
                       (fold-containing ranges 7 scope i)))
        (loop (+ 1 i) j))))
  (check (eq? rows (fold-lines view ranges 7)))
  (check (= reads (* 2 (length ranges))))
  (set! shift 10)
  (check (= (step-line (fold-lines view ranges 8) 4) 4))
  (set! shift 0)
  (set! scope 2)
  (check (= (step-line (fold-lines view ranges 8) 4) 10))
  (check (= reads (* 6 (length ranges)))))
(let* ((win? (char=? (directory-separator) #\\))
       (path (if win? "C:\\项目\\file + #%😀.ml" "/tmp/项目/file + #%😀.ml"))
       (uri (file-uri path))
       (suffix (substring uri 7 (string-length uri))))
  (check (equal? path (file-uri-path uri)))
  (check (equal? path (file-uri-path (string-append "FiLe://LOCALHOST" suffix))))
  (check (equal? path (file-uri-path (string-append "file:" suffix))))
  (check (equal? "中文+ #" (uri-decode "%E4%B8%AD文+%20%23")))
  (for-each
    (lambda (s)
      (check (guard (e (else #t)) (file-uri-path s) #f) s))
    '("file:relative" "file://server/share" "file:////host/path" "file://localhost.evil/path"
      "file:///C:/x%00y" "file:///C:/bad%+1" "file:///C:/bad%ff" "file:///C:/bad%"
      "file:///C:/bad?key" "file:///C:/x#frag" "https://example.org/a")))
(check (equal? (scheme-definition-scopes 'scheme "(define (a p) (define (b p) p) (+ p 1))")
               '#((0 . "a") (14 . "b") (30 . "a") (39 . #f))))
(check (equal? (map cdr (vector->list (scheme-definition-scopes 'racket
                 (string-append "(module+ test\n (define ((q f) x) (f x))\n"
                                " #; (define ignored 1) '(define hidden 2) #rx\"[)]\")"))))
               '("test" "q" "test" #f)))
(fresh-runtime
  (lambda ()
    (mode-default! 'text 'imenu-generic-expression
      '(("Type" "^type \\([^\r\n]+\\)" 1) (#f "^let \\([^\r\n]+\\)" 1)))
    (with-buffer 'test 'text
      (lambda ()
        (check (equal? (imenu-index 'text "let 中文😀\r\ntype abc\r\n")
                       '((4 . "中文😀") (14 . "Type  abc"))))
        (mode-default! 'text 'imenu-create-index-function
          (lambda (s) (list (cons (string-length s) "End") (cons 0 "Start"))))
        (check (equal? (imenu-index 'text "😀") '((0 . "Start") (1 . "End"))))))
    (with-buffer 'source 'racket
      (lambda ()
        (check (equal? (map cdr (imenu-index 'racket "#; (define nope 0)\n(struct tag (a b))"))
                       '("tag")))))))
(check (not (build-location "2026-12-26 21:55:41.317 xcodebuild[123:456] Warning")))
(check (equal? (build-location "src/hello world.cpp:3:12: error") '("src/hello world.cpp" 3 12)))
(check (equal? (build-location "File \"lib/类型.ml\", line 5, characters 0-7:")
               '("lib/类型.ml" 5 1)))
(check (equal? (build-location "  File \"C:\\Demo X\\app.ml\", lines 2-3, characters 4-8:")
               '("C:\\Demo X\\app.ml" 2 5)))
(check (equal? (build-location "File \"x.mli\", line 3:") '("x.mli" 3 1)))
(check (not (build-location "File \"x.ml\", line 1, characters -8:")))
(check (equal? (build-location "ruby: main.rb:3: syntax error") '("main.rb" 3 1)))
(check (equal? (build-location "space name.rkt:2:0: unbound" 'racket) '("space name.rkt" 2 1)))
(check (equal? (build-location "   app/main.rkt:2:30" 'racket) '("app/main.rkt" 2 31)))
(check (= 4 (build-offset "\t你😀x!\r\n" 1 12 'racket)))
(check (= 3 (build-offset "a\t\t!" 1 17 'racket)))
(check (equal? (build-location "ruby.exe: C:\\Demo X\\main.rb:3: syntax error")
               '("C:\\Demo X\\main.rb" 3 1)))
(let ((s "a\r\n你😀é!x\r\n"))
  (check (= 6 (build-offset s 2 4) (build-offset s 2 10 'utf-8) (build-offset s 2 5 'utf-16)))
  (check (= 4 (build-offset s 2 6 'utf-8) (build-offset s 2 3 'utf-16)))
  (check (= 8 (build-offset s 2 100 'utf-8)))
  (check (= 10 (build-offset s 3 1 'display)))
  (check (= 0 (build-offset "\tX" 1 4 'display)))
  (check (= 7 (build-offset "\t你á👩‍💻!" 1 14 'display)))
  (check (guard (ex (else #t)) (build-offset s 4 1) #f)))
(fresh-runtime
  (lambda ()
    (with-buffer 'code 'cpp
      (lambda ()
        (for-each (lambda (command) (check (eq? 'utf-8 (build-column-unit command)) command))
                  '("clang" "/opt/bin/clang++ a.cpp" " xcrun  swiftc a.swift" "ccache clang -c main.c"
                    "ocamlc.exe app.ml" "dune build" "ocamlopt -o foo bar.ml"))
        (for-each (lambda (command) (check (eq? 'scalar (build-column-unit command)) command))
                  '("" "make CC=clang" "my-clang" "echo swift" "swift-format"))
        (check (eq? 'racket (build-column-unit "raco test foo.rkt")))))))
(let* ((s (string-append "void run() {\n"
                         "  if (ready) ns::combine(obj.find(x), p->read<Vec<int>>());\n"
                         "  const char *s = \"ignore()\"; // skip()\n"
                         "  bool ok = a < b && c > d;\n}\n"))
       (data (analyze-source 'cpp s))
       (calls (filter (lambda (v) (memv (vector-ref v 2) (list 5 method-face)))
                      (vector->list (syntax-styles data)))))
  (check (equal? (map (lambda (v) (substring s (vector-ref v 0) (vector-ref v 1))) calls)
                 '("run" "combine" "find" "read")) calls)
  (check (equal? (map cdr (syntax-definitions data)) '("run")))
  (let-values (((defs refs issue) (language-index 'cpp s "find")))
    (check (equal? refs (list (find-string s "find" 0))) refs)
    (check (equal? defs (syntax-definitions data)) defs)))
(let ((spans (syntax-styles (analyze-source 'cpp "f?Zirst\nsecond\n"))))
  (check (not (exists (lambda (v) (= (vector-ref v 2) type-face))
                      (vector->list spans))) spans))
;; LSP modifier positions come from the server, not the client legend.
(let ((legend (json-object "tokenTypes" '#("method" "class" "parameter" "macro" "function")
                           "tokenModifiers" '#("deprecated" "definition" "declaration")))
      (result (json-object "data" '#(0 0 1 0 0   0 1 1 0 2   0 1 1 0 4   0 1 1 1 0
                                     0 1 1 2 0   0 1 1 3 1   0 1 1 4 0))))
  (check (equal? (map (lambda (span) (vector-ref span 2))
                      (semantic-runs "abcdefg" legend result))
                 '(#x900 5 5 #xa00 #xb00 #xc80 5))))
;; Compare independently rendered slices with the same range in a
;; complete lexical scan. Reuse the same checkpoints in reverse order.
(let ()
  (define (split mode . chunks)
    (define full (analyze-source mode (apply string-append chunks)))
    (define (verify a b text context)
      (define expected
        (filter values
          (map (lambda (span)
                 (let ((lo (max a (vector-ref span 0))) (hi (min b (vector-ref span 1))))
                   (and (< lo hi) (vector lo hi (vector-ref span 2)))))
               (vector->list (syntax-styles full)))))
      (define actual (vector->list (syntax-window mode text a context)))
      (check (equal? expected actual) mode a text expected actual))
    (let loop ((chunks chunks) (a 0) (prior #f))
      (unless (null? chunks)
        (let* ((text (car chunks)) (b (+ a (string-length text)))
               (next (advance-syntax text a prior mode)))
          (verify a b text prior)
          (loop (cdr chunks) b next)
          (verify a b text prior)))))
  (split 'markdown "\xfeff;---\r\n" "title: \"主题\"\r\n" "# hidden\r\n- [ ] later\r\n"
         "...\r\n" "# Real\r\n<!-- hidden\r\n" "## ignored\r\n" "-->\r\n[link](doc)\r\n")
  (split 'markdown "+++\nowner = \"A\"\n" "[section]\nname = 'x'\n" "+++\n# Page\n"
         "<SCRIPT type=\"module\">\n" "[literal](x)\n" "</script>\n"
         "$$\n" "# not a title\n" "$$\n# Real\n")
  (split 'markdown "---\n" "# Visible\n" "Body\n---\ntitle: text\n## Also visible\n")
  (split 'markdown "> <!-- hidden\n" "> ~~~racket\n" "> -->\n# Body\n" "<pre>\n" "# in code\n</PRE>\n")
  (split 'cpp "int value; /* 注释😀\n" "int ignored;\n" "*/ auto s = u8R\"tag(\n"
         "\" )other\" /*\n" ")tag\";\nint next = 1'000;\n")
  (split 'python "s = \"\"\"中\n" "def ignored():\n" "x\\\"\"\"y\n" "\"\"\"\ndef run():\n")
  (split 'scheme "#| a #| b\n" "|# (define hidden 1)\n" "|# (define x 2)\n"
         "#; '(foo #; (bar\n" "42) \"hi\n" "there\" #| hi\n" "|# 0)\n(define y 1)\n"
         "(define z \"first\n" "last\")\n")
  (split 'scheme "#; \n" "#; x\n" "y (define z 1)\n#; \"inside\n" "comment\"\n")
  (split 'scheme "(define-record-type\n" "  (point make-point\n" "    point?) (fields x y))\n"
         "'\n" "(define ignored\n" "  (define invalid 2))\n" "(define\n" "(foo x) x)\n")
  (split 'racket "#lang racket/base\r\n" "(define-values\r\n" " ([x : Integer]\r\n"
         "  y) (values 1 2))\r\n" "(define message #<<STRING\r\n"
         "STRING trailing\r\n" "(define ignored 3)\r\n" "STRING\r\n" ")\r\n"
         "#; #<<END\n" "(fake\n" "END\n" "(struct point (x y))\n")
  (split 'lisp "#| a #| b\n" "|# foo\n" "|# (defun hello ())\n")
  (split 'xml "<!-- 计划\n" "<root attr=\"x\">\n" "-->\n<tag/>\n")
  (split 'pascal "(* hello\n" "program ignored;\n" "*)\nprogram ok;\n")
  (split 'ocaml "(* outer (* nested\n" "*) \"ignore *)\n" "still in string\" {tag|\n"
         "*)|tag} *) let rec\n" "  compute' s = {str|中文😀\n" "let ignored = (\n"
         "|str}\r\ntype ('a,\n" "'b) pair = 'a * 'b\n")
  (split 'ocaml "let (\n" " let* ) x f = f x\n" "let%bind\n" " run a = let* x = a in x\n"
         "(* {%sql| \" *)\n" "|} *) let text = {%ext.name tag|\n" "|} let phantom = \"\n"
         "|tag} and valid = 1\n")
  (split 'markdown "~~~~python\n" "~~~\n# ignored\n" "~~~~\n# Visible\n")
  (split 'markdown "> ~~~\r\n" "> # ignored\r\n" "> ~~~\r\n  # Here ###\r\n")
  (split 'markdown "# Start\r\n~~~RKT more\r\n#lang racket\r\n#| note\r\n"
         "(define ignored 1)\r\n" "|# (define x 1)\r\n~~~~\r\n"
         "~~~scheme\n#; (fake\n" "(define ignored 1))\n(define y 1)\n"
         "~~~\n~~~ocaml\nlet x = (* outer\n" " (* inner *) \n" "*) 2\n~~~\n## End\n"))
(let ()
  ;; Compare exact string searches and paged reads against a scalar
  ;; reference, including repeated prefixes and nonzero search starts.
  (define (hits pattern text a b folded? paged?)
    (define result '())
    ((literal-scanner pattern folded?)
      (if paged? (lambda (lo hi) (substring text lo hi)) text) a b
      (lambda (lo hi) (set! result (cons (cons lo hi) result))))
    (reverse result))
  (define (expected pattern s)
    (let ((n (string-length pattern)))
      (let loop ((i 0) (out '()))
        (cond ((> (+ i n) (string-length s)) (reverse out))
              ((string=? pattern (substring s i (+ i n)))
               (loop (+ i n) (cons (cons i (+ i n)) out)))
              (else (loop (+ i 1) out))))))
  (for-each
    (lambda (pattern)
      (let ((match? (literal-matcher pattern)))
        (for-each
          (lambda (s)
            (let ((truth (expected pattern s)))
              (check (eq? (pair? truth) (match? s)) pattern s)
              (for-each (lambda (paged?)
                          (check (equal? truth (hits pattern s 0 (string-length s) #f paged?)) pattern s))
                        '(#t #f))))
          '("" "a" "aa" "aaaaabaaaaaa" "abaabababab" "😄中文😄中文" "áb"))))
    '("a" "aa" "aaab" "abab" "😄中文" "á" "文" "x"))
  (let ((text (string-append "skip" (make-string 8191 #\x) "Σ中😀σ中😀!")))
    (for-each
      (lambda (paged?)
        (check (equal? (hits "σ中😀" text 4 (string-length text) #t paged?)
                       '((8195 . 8198) (8198 . 8201))))
        (check (equal? (hits "σ中😀" text 4 8200 #f paged?) '())))
      '(#t #f)))
  (let ((pattern (make-string 17000 #\文)))
    (check (equal? (hits pattern pattern 0 17000 #f #t) '((0 . 17000))))))

(let ()
  (define (match? s)
    ((org-tag-matcher s) '("Remote" "work") "NEXT"
      (lambda (key) (cond ((assoc key '(("LEVEL" . "2") ("OWNER" . "A/B + C") ("POINTS" . "3.5")
                                         ("DEADLINE" . "2026-12-31"))) => cdr) (else #f)))))
  (for-each (lambda (s) (check (match? s) s))
    '("work-home+LEVEL=2/NEXT" "home|+remote+OWNER=\"A/B + C\"" "POINTS>=3.5/-WAITING-DONE"
      "DEADLINE<=\"<2026-12-31>\"" "+remote/!TODO|NEXT" "LEVEL/=3" "LEVEL<>1"))
  (for-each (lambda (s) (check (not (match? s)) s))
    '("work-REMOTE" "work+POINTS<2" "work/NOW" "OWNER!=\"A/B + C\"" "ESTIMATE<*5"
      "DEADLINE>\"<2026-12-31>\""))
  (check (guard (e (else #t)) (org-tag-matcher "OWNER=\"incomplete") #f)))
(let ((s "😀 '(define hello 1) (quote (hello)) ; (define (fake) hello)\n(define-syntax hello (syntax-rules ()))\n(define (世界 x) (hello #\\) x))\n#| #| (define hidden 0) |# |#\n\"(hello)\""))
  (let-values (((defs refs issue) (scheme-index s "hello")))
    (check (not issue) issue)
    (check (equal? (map cdr defs) '("hello" "世界")) defs)
    (check (= (length refs) 2) refs)
    (for-each (lambda (offset) (check (equal? (source-name-at s offset) "hello"))) refs)))
(for-each
  (lambda (s where)
    (let-values (((defs refs issue) (scheme-index s #f)))
      (check (and issue (= (car issue) where)) s issue)))
  '("(\n]" "😀(let" "a \"b" "#|x" "|name" "#;" "#\\") '(2 1 2 0 0 0 0))
(for-each
  (lambda (ignored)
    (let* ((s (string-append ignored "\n {define {visible x} [visible x]}"))
           (data (analyze-source 'scheme s)))
      (let-values (((defs refs issue) (scheme-index s "visible")))
        (check (not issue) s issue)
        (check (and (equal? (map cdr defs) '("visible")) (= (length refs) 2)) s defs refs)
        (check (equal? defs (syntax-definitions data)) s)
        (check (equal? (source-name-at s (caar defs)) "visible") s))
      (let-values (((spans issue) (syntax-literals 'scheme s)))
        (check (and (not issue) (equal? spans (list (vector 0 (string-length ignored) 3)))) s spans))))
  '("#; (define visible \"}\")" "#; #; {one} [two #\\]]" "#;#(visible (define x))"
    "#; #vu8(1 2 3)" "#; '#| ] |# (visible)" "#;#\\}" "#; |visible|"
    "#; ; unfinished {\n  {visible #; x #| ) |#}" "#;\"a\\\"b\""
    "#;#rx\"[(]\"" "#; #px#\"(foo)\"" "#; #\"a\"" "#;#&visible"
    "#; #hash((visible . 2))" "#; #s(point 1 2)" "#; #<<END\n(] visible\nEND"))
(let* ((s (string-append "#lang racket/base\n"
                         "(module+ test (struct pt (x y)) (define-values (a b) (values 1 2)))\n"
                         "(define-syntaxes (c d) (values #'a #'b))\n"
                         "(define/match ((curried x) y) [(_ _) 1])\n"
                         "(define/public (run x) (run x))\n"
                         "(define-values ([e : Boolean] [f : String]) (values #t \"ok\"))\n"
                         "#hash((run . (define hidden 0))) #&run (syntax (define ignored run))\n"
                         "#<<完毕\r\n完毕!\r\n(unclosed [ { (define run 42)\r\n完毕\r\n"))
       (expected '("test" "pt" "a" "b" "c" "d" "curried" "run" "e" "f")))
  (let-values (((defs refs issue) (language-index 'racket s "run")))
    (check (and (not issue) (= 2 (length refs))) issue refs)
    (check (equal? expected (map cdr defs)) defs)
    (check (equal? defs (syntax-definitions (analyze-source 'racket s))))
    (check (equal? defs (syntax-definitions (source-outline 'racket s))))))
(let ((s "(define-record-type (pt make-pt pt?) (fields x y))\n(define-values (l r) (values 1 2))"))
  (let-values (((defs refs issue) (scheme-index s #f)))
    (check (equal? '("pt" "make-pt" "pt?" "l" "r") (map cdr defs)) defs)))
(let* ((s (string-append "#<<long\n" (make-string 16384 #\a) "\nlong\n next")) (seen '()))
  (check (not (scan-source (lambda (a b) (substring s a b)) 0 (string-length s)
                (lambda (k a b) (set! seen (cons (list k a b) seen))) 'racket)))
  (check (equal? '((atom 16399 16403) (literal 0 16397)) seen) seen))
(check (syntax-issue (analyze-source 'racket "#<<END\nunterminated\nEND ")))
(check (member "for/fold" (language-completions 'racket (delay (error 'test "Unexpected Chez lookup")))))
(check (member "call/cc" (language-completions 'racket #f)))
(check (member "List.filter_map" (language-completions 'ocaml #f)))
(for-each
  (lambda (example)
    (let ((s (car example)))
      (check (equal? (cdr example) (completion-name-at 'ocaml s (string-length s))) example)))
  '(("x = List." . "List.") ("Array.to_" . "Array.to_") ("M.N.foo'" . "M.N.foo'")
    ("record.field" . "field") ("M.item.tail" . "tail") ("let*" . "let*")))
(check (equal? (language-name-at 'ocaml "List.map" 8) "map"))
(for-each
  (lambda (mode)
    (check (equal? (syntax-styles (analyze-source mode "(not 'not)")) '#(#(1 4 1))) mode))
  '(scheme racket))
(let* ((s (string-append (make-string 8191 #\space) "#; [ignored] {call a\n")))
  (define reads 0)
  (define skipped '())
  (define (page a b) (set! reads (+ 1 reads)) (substring s a b))
  (check (= (mode-indent-column 'scheme s "" 2) 8210))
  (check (not (scan-source page 0 (string-length s) (lambda args (void)) 'scheme
                (lambda (a b) (set! skipped (cons (substring s a b) skipped))))))
  (check (= reads 2))
  (check (equal? skipped '("#; [ignored]"))))
(for-each
  (lambda (s expected)
    (check (= (mode-indent-column 'scheme s "" 2) expected) s)
    (check (= (mode-indent-column 'racket s "" 2) expected) s))
  '("{\n" "{define foo\n" "{foo bar\n" "(list {a b}\n" "(foo #\\{\n" "(foo \"{\"\n"
    "(begin\n  {a\n  b}\n" "(begin\n  #; {define hidden 2}\n" "(foo #;ignored arg\n")
  '(1 2 5 6 5 5 2 2 15))
(for-each
  (lambda (s)
    (let-values (((defs refs issue) (scheme-index s #f))) (check issue s)))
  '("{]" "#;#;x" "#; (foo" "#; (foo]" "#; '"))
(let ((obj (json-object "line" 4 "text" "汉😀\t\n\\\"" "items" '#(#t #f null #()))))
  (check (equal? (json-read (json-write obj)) obj))
  (check (equal? (json-read "\"\\uD83D\\uDE00\"") "😀")))
(let ((s "# def wrong\nclass 苹果:\n    def run(self): return run() # run\n"))
  (let-values (((defs refs issue) (language-index 'python s "run")))
    (check (and (not issue) (equal? (map cdr defs) '("苹果" "run")) (= (length refs) 2))
           defs refs issue)
    (check (equal? (language-name-at 'python "module.苹果(x)" 8) "苹果"))))
(let-values (((defs refs issue) (language-index 'c "int add(int x) { return x + 1; } // add\n" "add")))
  (check (equal? (map cdr defs) '("add")) defs)
  (check (equal? refs '(4)) refs))
(let* ((s (string-append "module type S = sig\n  val run' : 'a -> 'a\nend\n"
                         "type ('a, 'b) pair = 'a * 'b\nexception Missing\n"
                         "let rec run' x = x and again x = run' x\n"
                         "let ch = '\\x41' and q = '\\'' and r = ')'\n"
                         "(* (* let run' = [ *) \"*)\" *) let str = {s|let run' = (|s}\n"))
       (data (analyze-source 'ocaml s)))
  (let-values (((defs refs issue) (language-index 'ocaml s "run'")))
    (check (and (not issue) (code-mode? 'ocaml)) issue)
    (check (equal? defs (syntax-definitions data)) defs)
    (check (equal? (map cdr defs) '("S" "run'" "pair" "Missing" "run'" "again" "ch" "q" "r" "str")) defs)
    (check (= (length refs) 3) refs)
    (for-each (lambda (i) (check (equal? "run'" (language-name-at 'ocaml s (+ i 4))))) refs))
  (let-values (((spans issue) (syntax-literals 'ocaml s)))
    (check (and (not issue) (equal? (map (lambda (v) (vector-ref v 2)) spans) '(2 2 2 3 2))) spans)))
(for-each
  (lambda (s)
    (let ((issue (syntax-issue (analyze-source 'ocaml s))))
      (check (and issue (= (car issue) 2)) s issue)))
  '("😀 (* open" "x {abc| |other}" "x {%sql tag| |}" "x \"unterminated" "x [1" "x )"))
(let ((s (string-append "let ( let* ) x f = f x\nlet ( and+ ) x y = (x, y)\n"
                        "let ( ++ ) = ( + )\nlet ( let+ ) x f = f x\n"
                        "let run a = let* x = a in let+ y = x and+ z = a in y ++ z\n"
                        "let%bind foo x = x\nlet q = {%sql|select \" [( ++ |}\n"
                        "let str = {%string id|let* hidden = x |} |id}\n"
                        "type (+'a, 'b) pair = 'a * 'b\nmodule type M = sig\n"
                        "  val ( let* ) : 'a -> ('a -> 'b) -> 'b\n"
                        "  val ( >>| ) : int -> int -> int\nend\n")))
  (for-each
    (lambda (name count)
      (let-values (((defs refs issue) (language-index 'ocaml s name)))
        (check (not issue) issue)
        (check (equal? (map cdr defs)
                       '("let*" "and+" "++" "let+" "run" "x" "y" "z" "foo" "q" "str"
                         "pair" "M" "let*" ">>|")) defs)
        (check (= count (length refs)) name refs)
        (for-each
          (lambda (a)
            (do ((i 0 (+ i 1))) ((> i (string-length name)))
              (check (equal? name (language-name-at 'ocaml s (+ a i))) name a i)))
          refs)))
    '("let*" "and+" "let+" "++" ">>|" "foo") '(3 2 2 2 1 1))
  (check (equal? "run'" (language-name-at 'ocaml "M.run':int" 6))))
(let* ((before "(executables\r\n (names\r\n")
       (after (string-append "  test_one test_two)\r\n (public_names - project.tool)\r\n"
                             " (libraries test_one) ; (name bad)\r\n (flags (:standard \\ +A)))\r\n"
                             "(rule (target \"file.txt\") (action (echo %{dep:main.ml})))\r\n"
                             "(rule (action (echo\r\n \"\\| (name bad) ; \"\r\n \"\\> (name bad2)\r\n)))"))
       (text (string-append before after))
       (n (string-length before))
       (ctx (advance-syntax before 0 #f 'dune)))
  (let-values (((defs refs issue) (language-index 'dune text "test_one")))
    (check (and (code-mode? 'dune) (not issue)) issue)
    (check (equal? (map cdr defs) '("test_one" "test_two" "project.tool" "file.txt")) defs)
    (check (equal? refs (list (+ n 2) (find-string text "test_one" (+ n 3)))) refs))
  (check (equal? (language-name-at 'dune text (find-string text ".tool" 0)) "project.tool"))
  (check (equal? (language-name-at 'dune text (find-string text ":main" 0)) "%{dep:main.ml}"))
  (check (member "libraries" (language-completions 'dune #f)))
  (check (equal? (syntax-window 'dune after n ctx)
                 (list->vector (filter (lambda (v) (>= (vector-ref v 0) n))
                                 (vector->list (syntax-window 'dune text 0 #f))))))
  (check (equal? (literal-at 'dune #f "\"\\| ; (") 'line-string))
  (check (not (literal-at 'dune #f "(:standard \\")))
  (check (equal? (syntax-issue (analyze-source 'dune " ; )\n(foo")) '(5 . "Unclosed parenthesis")))
  (check (equal? (syntax-issue (analyze-source 'dune "(a))")) '(3 . "Unexpected closing parenthesis"))))
(let* ((s (string-append
            "#lang scribble/manual\r\n@title{A @emph{short} guide}\r\n"
            "@(define (show x) x)\r\n@defmodule[demo/doc]\r\n"
            "Prose can have ([ unmatched, a ; semicolon and a \" quote.\r\n"
            "@; @section{not indexed}\r\n@;{ another { nested }\r\n@section{hidden} }\r\n"
            "@itemlist[@item{line with ] @racket[show]}\r\n          @item{@bold{item}}]\r\n"
            "@section[#:tag \"s\"]{使用 @racket[show]\r\n @tt{today}}\r\n"
            "@defproc[(add [n number?]) number?]{A @racket[show] reference.}\r\n"
            "@racketblock[#| a\r\n #| b |# |# (define sample \"(\") #; (define\r\n ignored 1) #\\] #| ] |#]\r\n"
            "@verbatim|<{ @section{not a title} > }>|  @|show| @'abc\r\n"
            "@subsection{Last}\r\n"))
       (info (analyze-source 'scribble s))
       (spans (syntax-styles info)))
  ;; Every line must be paintable by itself, including a continuation
  ;; of a block comment, a nested at-expression or a title.
  (define (colors styles a b)
    (let ((v (make-vector (- b a) 0)))
      (vector-for-each
        (lambda (span)
          (do ((i (max a (vector-ref span 0)) (+ i 1)))
              ((>= i (min b (vector-ref span 1))))
            (vector-set! v (- i a) (vector-ref span 2)))) styles)
      v))
  (check (not (syntax-issue info)) (syntax-issue info))
  (check (equal? (map cdr (syntax-definitions info))
                 '("A short guide" "show" "demo/doc" "使用 show today" "add" "Last"))
         (syntax-definitions info))
  (let-values (((defs refs issue) (language-index 'scribble s "show")))
    (check (and (equal? defs (syntax-definitions info)) (= (length refs) 5)) refs)
    (for-each (lambda (p) (check (equal? "show" (language-name-at 'scribble s p)))) refs))
  (check (member "@defproc" (language-completions 'scribble #f)))
  (let ((end 0))
    (vector-for-each
      (lambda (v)
        (check (<= end (vector-ref v 0) (vector-ref v 1) (string-length s)) v)
        (set! end (vector-ref v 1))) spans))
  (let loop ((i 0) (prior #f))
    (when (< i (string-length s))
      (let* ((end (+ 1 (find-string s "\n" i))) (part (substring s i end))
             (visible (syntax-window 'scribble part i prior)))
        (check (equal? (colors spans i end) (colors visible i end)) part visible)
        (loop end (advance-syntax part i prior 'scribble))))))
(for-each
  (lambda (s) (check (syntax-issue (analyze-source 'scribble s)) s))
  '("@section[#:tag \"hi\"" "@title{missing" "@racket[([)]" "@;{missing"))
(install-file-hooks!
  (lambda ()
    (editor-mode! 'python '(".py") "#" 4)
    (editor-mode! 'shell '(".sh") "#" 2)
    (editor-mode! 'scheme '(".scm" ".ss") ";;" 2)
    (development-defaults!)))
(for-each
  (lambda (file)
    (check (eq? 'ocaml (mode-name (mode-for-file file (lambda () "#!/usr/bin/env ocaml\n")))) file)
    (check (eq? 'ocaml (mode-name (mode-for-file file))) file))
  '("parser.ml" "Api.mli" "server.eliom" "server.eliomi"))
(for-each
  (lambda (path) (check (eq? 'dune (mode-name (mode-for-file path))) path))
  '("dune" "src/dune" "dune-project" "dune-workspace" "examples/dune.inc" "dune-file" "lib.dune"))
(check (equal? (editor-tool 'format 'dune) '("dune" "format-dune-file")))
(check (equal? (editor-tool 'server 'ocaml) '("ocamllsp")))
(check (equal? (editor-tool 'run 'ocaml) '("ocaml")))
(check (equal? (editor-tool 'run 'racket) '("racket")))
(for-each
  (lambda (path)
    (check (eq? 'racket (mode-name (mode-for-file path (lambda () "#lang racket/base\n")))) path))
  '("module.scm" "main.SS" "demo"))
(for-each
  (lambda (path)
    (check (eq? 'scribble (mode-name (mode-for-file path (lambda () "#lang scribble/manual\r\n")))) path))
  '("module.scm" "demo.ss" "main.rkt" "doc.scrbl" "manual"))
(check (eq? 'scribble (mode-name (mode-for-file "doc.SCRBL"))))
(check (eq? 'racket (mode-name (mode-for-file "lib.scrbl" (lambda () "#lang racket/base\n")))))
(check (eq? 'racket (mode-name (mode-for-file "out.rkt" (lambda () "#lang at-exp racket/base\n")))))
(check (eq? 'text (mode-name (mode-for-file "sample.txt" (lambda () "#lang scribble/base\n")))))
(check (eq? 'scheme (mode-name (mode-for-file "example" (lambda () "#!r6rs\n")))))
(check (eq? 'text (mode-name (mode-for-file "plain.txt" (lambda () "#lang racket\n")))))
(check (equal? (editor-tool 'test 'racket) '("raco" "test")))
(check (equal? (editor-tool 'format 'ocaml) '("ocamlformat" "--name" "%f" "-")))
(for-each
  (lambda (sample name)
    (let ((actual (mode-name (mode-for-file "tool.sh" (lambda () sample)))))
      (check (eq? actual name) actual sample)))
  '("#!/usr/bin/env -S python3.14 -u\r\n" "#! /opt/bin/pypy3"
    "#!/usr/bin/env --split-string=python3.13t -u" "#!/usr/bin/env -Snode --inspect"
    "#!/usr/bin/env -i -u LANG A=1 /bin/chez --script" "#!/usr/bin/node"
    "#!/bin/python-helper" "\n#!/usr/bin/python" "#! /usr/bin/env -u python" "#!unknown")
  '(python python python javascript scheme javascript shell shell shell shell))
(for-each
  (lambda (sample expected)
    (let ((style (python-indentation sample)))
      (check (equal? style expected) style sample)))
  '("if x:  # hello\r\n   # comment\r\n  pass\r\n"
    "def f(\n        x, y):\n  '''doc\n    if x:\n        test\n  '''\n  return x"
    "if foo:\n\tif bar:\n\t\treturn True"
    "d = {\n   'hello':\n      1,\n}\n# fake:\n  # skip\nx = 'abc:'"
    "if x:\n    pass\nif y:\n  pass\nif z:\n  pass")
  '((2 . #f) (2 . #f) (8 . #t) #f (2 . #f)))
(let* ((text "name: https://host:123\n- app.id-2: 5 # fake: no\n  中文: {a: 12:30, \"b c\": x}\n'quoted key': 'no: key'\n- script: |\n    fake: no\n  'it''s': don't\nnext: 1\n")
       (styles (syntax-styles (analyze-source 'yaml text))))
  (check (equal? styles (syntax-window 'yaml text 0 #f)) styles)
  (check (equal? (map (lambda (v) (substring text (vector-ref v 0) (vector-ref v 1)))
                       (filter (lambda (v) (= (vector-ref v 2) 1)) (vector->list styles)))
                 '("name" "app.id-2" "中文" "a" "\"b c\"" "'quoted key'" "script" "'it''s'" "next")) styles))
(let* ((prefix "script: >-\n") (ctx (advance-syntax prefix 0 #f 'yaml))
       (spans (syntax-window 'yaml "  fake: no\nreal: 1\n" 0 ctx)))
  (check (and (equal? (vector-ref spans 0) '#(0 11 2))
              (equal? (vector-ref spans 1) '#(11 15 1))) spans))
(let* ((text "[package]\nname = 'a#b'\n[[a.\"b]c\"]] # ok\nk = [1,\n  [2]]\nmultiline = \"\"\"\n[fake]\n\"\"\"\n")
       (data (analyze-source 'toml text)))
  (check (not (syntax-issue data)) (syntax-issue data))
  (check (equal? (map cdr (syntax-definitions data)) '("package" "a.\"b]c\"")))
  (check (= 1 (length (filter (lambda (row) (= (vector-ref row 2) 3))
                              (vector->list (syntax-styles data)))))))
(let* ((s (string-append "---\ntitle: Notes\n# comment\ntags:\n- [ghost](a)\ndescription: |\n  ---\n"
                         "  # inside\n...\n<!--\n# Old\n[comment](b)\n-->\n"
                         "<pre class=\"box\">\n## Example\n[code](c)\n</pre>\n"
                         "$$\n# Equation\n$$\n# Body\n[real](d)\n"))
       (data (analyze-source 'markdown s))
       (index (markdown-link-index s)))
  (check (equal? (map cdr (syntax-definitions data)) '("Body")))
  (check (equal? (map (lambda (x) (markdown-link-target index x)) (vector->list (md-links index)))
                 '("d"))))
(let* ((line "[nested [label] \\]](a(b)/c.md#part \"a title\")")
       (text (string-append "~~~\n[not](here)\n~~~\n\\[escaped](file) " line "\n"
                            "\x60;\x60;[no](inner \x60; tick)\x60;\x60; ![alt](img\\(1\\).png) [R ef][]\n"
                            "[Link][R  EF] [r ef] [missing][none] [ignored]\n"
                            "[r ef]: <file name.md> 'ref title'\n<https://example.invalid/a(b)>\n"
                            "    [indented](not-a-link)\n> ~~~\n> https://ignored\n> ~~~\n"))
       (data (markdown-link-index text))
       (ls (vector->list (md-links data))))
  (check (equal? (map (lambda (link) (markdown-link-target data link)) ls)
                 '("a(b)/c.md#part" "img(1).png" "file name.md" "file name.md" "file name.md" #f
                   "file name.md" "https://example.invalid/a(b)")) ls)
  (let ((links (filter (lambda (span) (= (vector-ref span 2) #x108))
                       (vector->list (syntax-styles (analyze-source 'markdown text))))))
    (check (equal? line (substring text (vector-ref (car links) 0) (vector-ref (car links) 1))) links))
  (let ((s "# [Title](ignored) **例** ###\nTitle 例\n===\n# Title 例-1\n"))
    (check (= 0 (markdown-anchor s "title-例")))
    (check (= (find-string s "Title 例" 1) (markdown-anchor s "title-例-1")))
    (check (= (find-string s "# Title" 1) (markdown-anchor s "title-例-1-1")))))
(let* ((text (string-append "# 标题 😀\r\nOne\n===\n- [x] **bold** _em_ ~~old~~ [text](url) "
                            "\x60;*code*\x60;\n~~~md\n# no heading\n~~~\n\\*escaped* a_b_c\n"))
       (data (analyze-source 'markdown text))
       (runs (vector->list (syntax-styles data))))
  (check (and (not (code-mode? 'markdown)) (not (syntax-issue data))))
  (check (equal? (map cdr (syntax-definitions data)) '("标题 😀" "One")))
  (let loop ((rest runs) (end 0))
    (unless (null? rest)
      (let ((r (car rest)))
        (check (<= end (vector-ref r 0) (vector-ref r 1) (string-length text)) r)
        (loop (cdr rest) (vector-ref r 1)))))
  (check (equal? (map (lambda (r) (substring text (vector-ref r 0) (vector-ref r 1))) runs)
                 '("#" "标题 😀" "One" "===" "-" "[x]" "**bold**" "_em_" "~~old~~"
                   "[text](url)" "\x60;*code*\x60;" "~~~" "md" "# no heading" "~~~")) runs))
(let* ((s (string-append "   ## One# ##  \r\n##    ###\r\n#name\n    # code\n"
                         " > ~~~\n > # literal\nOutside\n---\n"
                         "\x60;\x60;\x60;wrong\x60;tag\n# Last\n"))
       (data (analyze-source 'markdown s)))
  (check (equal? (map cdr (syntax-definitions data)) '("One#" "Outside" "Last")))
  (for-each (lambda (d)
              (check (equal? (cdr d) (substring s (car d) (+ (car d) (string-length (cdr d)))))))
            (syntax-definitions data)))
(for-each
  (lambda (example)
    (let* ((header (string-append "# One\n~~~ " (car example) "\n")) (start (string-length header))
           (body (caddr example)) (stop (+ start (string-length body)))
           (s (string-append header body "~~~\n## Two\n"))
           (data (analyze-source 'markdown s))
           (inside (filter (lambda (v) (<= start (vector-ref v 0) (vector-ref v 1) stop))
                           (vector->list (syntax-styles data)))))
      (check (pair? inside) example)
      (check (equal? inside (vector->list (syntax-window (cadr example) body start #f))) example)
      (check (equal? (map cdr (syntax-definitions data)) '("One" "Two")))
      (let-values (((defs refs issue) (language-index 'markdown s "hidden")))
        (check (and (null? refs) (not issue) (equal? defs (syntax-definitions data)))))))
  '(("chezscheme" scheme "(define (hidden x) x)\n")
    ("rkt" racket "(struct hidden (x))\n")
    ("ML" ocaml "let hidden = {tag|foo|tag}\n")
    ("python" python "def hidden():\n    return True\n")))
(let ((dir (path-build (caddr (command-line)) "cf")))
  (for-each
    (lambda (file)
      (when (equal? "scm" (path-extension file))
        (let* ((s (call-with-input-file (path-build dir file) get-string-all)))
          (let-values (((defs refs issue) (scheme-index s #f)))
            (check (and (pair? defs) (not issue)) file issue)))))
    (directory-list dir)))
;; Archive dating is driven by metadata of this heading alone.
(check (equal? (org-datetree (parse-day "2021-01-01") '(year quarter week day))
               '("2020" "2020-Q4" "2020-W53" "2021-01-01 Friday")))
(check (equal? (org-datetree (parse-day "2024-12-30") '(year quarter month week day))
               '("2025" "2025-Q1" "2025-01 January" "2025-W01" "2024-12-30 Monday")))
(check (equal? (org-datetree (parse-day "2024-04-01") 'week)
               '("2024" "2024-W14" "2024-04-01 Monday")))
(define now (make-date 0 0 0 12 14 3 2032 0))
(for-each
  (lambda (metadata expected)
    (let* ((s (string-append "* TODO Parent\n**** Child\n" metadata
                             "Body [2023-09-28]\n***** Nested\nCLOSED: [2018-01-04]"))
           (old "* 2028\n** 2028 April\n* 2029\n"))
      (let-values (((a b title result) (org-archive-plan s 20 old now)))
        (check (and (= a 14) (= b (string-length s)) (equal? title expected)
                    (find-string result ":PATH: Parent\n" 0)
                    (find-string result "**** Nested\n" 0)
                    (find-string result "*** Child\n" 0))
               expected result))))
  '("DEADLINE: <2028-11-03 Fri> CLOSED: [2028-02-29 Tue 11:01]\n"
    "SCHEDULED: <2020-05-01> DEADLINE: <2028-06-10>\n"
    ":PROPERTIES:\n:DATE: [2027-12-09]\n:END:\n"
    "SCHEDULED: <2026-01-06>\n" "CLOSED: [2026-02-29]\n" "")
  '("2028 February" "2028 June" "2027 December" "2032 March" "2032 March" "2032 March"))
(define (archive-entry old)
  (let-values (((a b title result) (org-archive-plan "* Task\n" 0 old now))) result))
(define (rejects? thunk)
  (guard (e ((error? e) #t)) (thunk) #f))
(let ((odd (archive-entry "#+STARTUP: odd\n")))
  (check (starts? odd "#+STARTUP: odd\n* 2032\n*** 2032 March\n***** Task\n"))
  (check (rejects? (lambda () (archive-entry odd)))))
(let* ((header "* 2032\n** 2032 March\n")
       (entry "*** Task\n:PROPERTIES:\n:PATH: \n:END:\n")
       (once (string-append header entry)))
  (check (string=? once (archive-entry "")))
  (check (rejects? (lambda () (archive-entry once))))
  (check (rejects? (lambda () (archive-entry (substring once 0 (- (string-length once) 1))))))
  (for-each
    (lambda (rest)
      (check (string=? (archive-entry (string-append header rest))
                       (string-append once rest))))
    (list (string-append "** 2032 April\n" entry)
          (string-append "** 2033 March\n" entry)))
  (let ((example (string-append header "#+begin_src org\n" entry "#+end_src\n")))
    (check (string=? (archive-entry example) (string-append example entry))))
  (check (rejects? (lambda () (org-scan "* Task\n:LOGBOOK:\n* Other task\n:END:\n")))))
(let ((pick (path-filter
              (append (map (lambda (n) (cons (format "misc/a-b-c-~a" n) n)) (iota 250))
                      '(("abc/notes.scm" . fragment) ("lib/abc.scm" . prefix) ("xyz/ABC" . exact))))))
  (let-values (((labels targets total) (pick "aBc")))
    (check (and (= total 253 (vector-length labels)) (= (vector-ref targets 252) 249)
                (equal? (vector-ref targets 0) 'exact) (equal? (vector-ref targets 1) 'prefix)
                (equal? (vector-ref targets 2) 'fragment))))
  (let-values (((labels targets total) (pick "abc !misc !lib")))
    (check (and (= total 2) (equal? targets '#(exact fragment))))))
(let ((pick (path-filter '(("other/src/café.md" . suffix) ("src/cafe\x301;.md" . exact)))))
  (let-values (((labels targets total) (pick "./src/café.md")))
    (check (equal? targets '#(exact suffix)) targets)))
(let ((pick (path-filter (map (lambda (i) (cons (format "src/~a/file.txt" i) i)) (iota 225)))))
  (for-each
    (lambda (query)
      (let-values (((labels targets total) (pick query)))
        (check (and (= 225 total (vector-length labels)) (= 224 (vector-ref targets 224))))))
    '("" "file.txt")))
;; Count characters fetched for a jump into a large, nested-looking
;; example. Folds, other buffers and restrictions can interleave requests.
(let ()
  (define at (* 32 20000))
  (define text (make-string (+ at 32) #\space))
  (define read-count 0)
  (define changed 0)
  (define (view op . args)
    (case op
      ((change-start) changed)
      ((read)
       (set! read-count (+ read-count (- (cadr args) (car args))))
       (substring text (car args) (cadr args)))
      ((line-at) (let ((i (quotient (car args) 32))) (vector i 20001 (* i 32) (+ 31 (* i 32)))))
      (else (error 'test "unexpected query" op))))
  (define context (make-org-context view))
  (define fontify (make-org-fontifier))
  (define (expect id version scope pos face budget)
    (set! read-count 0)
    (let ((runs (fontify "** Probe" pos '() (context id version scope pos) view)))
      (check (= (vector-ref (vector-ref runs 0) 2) (cdr (assq face org-faces))) runs face)
      (check (<= read-count budget) read-count budget)))
  (do ((i 31 (+ i 32))) ((>= i (string-length text))) (string-set! text i #\newline))
  (string-copy! "#+begin_example" 0 text 0 15)
  (string-copy! "#+begin_src c" 0 text 32 13)
  (string-copy! "#+end_src" 0 text 64 9)
  (expect 1 7 0 at 'org-block at)
  (expect 1 7 0 (- at 96) 'org-block 16384)
  (expect 1 7 0 at 'org-block 16384)
  (set! changed (+ at 5))
  (expect 1 8 0 at 'org-block 0)
  (string-set! text 0 #\!)
  (expect 2 8 0 at 'org-level-2 at)
  (expect 1 8 1 at 'org-level-2 at)
  (string-set! text 0 #\#)
  (expect 1 8 0 at 'org-block 0)
  (set! changed (- at 4096))
  (string-copy! "#+end_example" 0 text changed 13)
  (expect 1 9 0 at 'org-level-2 (+ 16384 4096))
  (string-set! text changed #\!)
  (expect 1 8 0 at 'org-block (+ 16384 4096))
  (set! changed 0)
  (string-set! text 0 #\!)
  (expect 1 12 0 at 'org-level-2 at))

;; Visible line numbers from Org 9.8.13 in GNU Emacs -Q, (invisible-p (point)).
(let ()
  (define fixture
    (string-append "\npre\n* A\nbody\n** B\nsub\n*** C\nnested\n* P\n:PROPERTIES:\n"
      ":VISIBILITY: children\n:END:\ntext\n** Q\nqtext\n*** D\ndtext\n* Archived :ARCHIVE:\n"
      "old\n** hidden\n* Tail\n#+begin_src ruby\nputs 1\n#+end_src\n:FOO:\nprivate\n:END:\nlast\n"))
  (define (visible text)
    (define rows (org-scan text))
    (define options (org-startup-options rows))
    (define (get key default) (cond ((assq key options) => cdr) (else default)))
    (define folds (org-startup-ranges rows (get 'visibility 'showeverything)
                    (get 'drawers #t) (get 'blocks #f)))
    (filter (lambda (n)
              (let ((p (org-pos rows (- n 1))))
                (and (< p (string-length text))
                     (not (exists (lambda (r) (< (car r) p (+ 1 (cdr r)))) folds)))))
            (cdr (iota (+ 1 (vector-length rows))))))
  (for-each
    (lambda (case)
      (let ((actual (visible (string-append "#+STARTUP: " (car case) fixture))))
        (check (equal? actual (cdr case)) case actual)))
    (list (cons "showeverything" (cdr (iota 29))) (cons "hideblocks" (cdr (iota 29)))
          '("showall" 1 2 3 4 5 6 7 8 9 10 13 14 18 21 22 23 24 25 28)
          '("nofold" 1 2 3 4 5 6 7 8 9 10 13 14 18 21 22 23 24 25 28)
          '("showall hideblocks" 1 2 3 4 5 6 7 8 9 10 13 14 18 21 22 25 28)
          '("content" 1 2 3 5 7 9 10 13 14 18 21)
          '("overview" 1 2 3 9 10 13 14 18 21)
          '("fold" 1 2 3 9 10 13 14 18 21)
          '("show2levels" 1 2 3 5 9 10 13 14 18 21)
          '("show3levels" 1 2 3 5 7 9 10 13 14 18 21)
          '("showall nohidedrawers" 1 2 3 4 5 6 7 8 9 10 11 12 13 14 18 21 22 23 24 25 26 27 28)))
  (check (equal? (visible "#+STARTUP: fold\n* Root\nbody\n** Child\n:PROPERTIES:\n:VISIBILITY: all\n:END:\nbody2\n*** Grand\nbody3\n* Tail\n")
                 '(1 2 4 5 8 9 10 11)))
  (check (equal? (visible "#+startup: show5levels\r\n#+StartUp: unknown SHOW4LEVELS\r\n#+begin_example\r\n#+STARTUP: showall\r\n#+end_example\r\n* 中😀\r\n**** Four\r\n***** Five\r\n隐藏")
                 '(1 2 3 4 5 6 7))))

;; (mapcar #'car org-startup-options) from GNU ELPA Org 9.8.13.
(let ((names '(
    fold overview nofold showall show2levels show3levels show4levels show5levels showeverything
    content indent noindent num nonum hidestars showstars odd oddeven align noalign shrink
    descriptivelinks literallinks inlineimages noinlineimages linkpreviews nolinkpreviews
    latexpreview nolatexpreview customtime logdone lognotedone nologdone lognoteclock-out
    nolognoteclock-out logrepeat lognoterepeat logdrawer nologdrawer logstatesreversed
    nologstatesreversed nologrepeat logreschedule lognotereschedule nologreschedule
    logredeadline lognoteredeadline nologredeadline logrefile lognoterefile nologrefile
    fninline nofninline fnlocal fnauto fnprompt fnconfirm fnplain fnadjust nofnadjust fnanon
    constcgs constSI noptag hideblocks nohideblocks hidedrawers nohidedrawers beamer
    entitiespretty entitiesplain)))
  (check (= 71 (length names)))
  (for-each
    (lambda (name)
      (let ((options (org-startup-options (org-scan (string-append "#+STARTUP: " (symbol->string name))))))
        (check (= 1 (length options)) name)))
    names)
  (let* ((rows (org-scan "#+STARTUP: inlineimages nolinkpreviews latexpreview nolatexpreview constcgs constSI\n"))
         (settings (org-startup-options rows)))
    (check (not (cdr (assq 'org-startup-with-link-previews settings))))
    (check (not (cdr (assq 'org-startup-with-latex-preview settings))))
    (check (eq? (cdr (assq 'constants-unit-system settings)) 'SI))))

;; The incremental Cocoa path only reuses an index for unchanged structure.
(check (org-stable-line "** 计划\r\n" "** 💡计划\r\n"))
(check (org-stable-line "body" ""))
(check (not (org-stable-line "** Title" "* Title")))
(check (not (org-stable-line "* Title" "*Title")))
(check (not (org-stable-line "begin" "  #+begin_src text")))
(check (not (org-stable-line ":END:" "done")))
(check (not (org-stable-line "body" "  :custom:")))

;; Incomplete input should not expose all stars or turn source into headings.
(let* ((s "* A\n:PROPERTIES:\n** B\n#+begin_src text\n*** literal\n")
       (index (org-layout (org-display-scan s) #t #f #f #f 2)))
  (check (rejects? (lambda () (org-scan s))))
  (check (equal? (vector-map hidden-stars index) '#(0 1)))
  (check (equal? (vector-map body-pad index) '#(2 4))))

;; org-indent-add-properties and org-num-mode in Org 9.8.13, including skipped levels.
(let* ((rows (org-scan "pre\n* One\nbody\n*** Three\nbody\n***** Five\ntext\n*** Next\n* Two\n** Third\nbody\n"))
       (index (org-layout rows #t #f #t #f 2))
       (odd (org-layout rows #t #f #t #t 2)))
  (check (not (org-line-layout index 0)))
  (check (equal? (vector-map heading-label index) '#("1 " "1.0.1 " "1.0.1.0.1 " "1.0.2 " "2 " "2.1 ")))
  (check (equal? (vector-map heading-label odd) '#("1 " "1.1 " "1.1.1 " "1.2 " "2 " "2.1 ")))
  (check (equal? (vector-map heading-pad index) '#(0 2 4 2 0 1)))
  (check (equal? (vector-map body-pad index) '#(2 6 10 6 2 4)))
  (check (equal? (vector-map hidden-stars odd) '#(0 2 4 2 0 1)))
  (check (= 6 (body-pad (org-line-layout index (org-pos rows 4))))))
(fresh-runtime
  (lambda ()
    (with-buffer 'images 'org
      (lambda ()
        (define s (string-append "* One\n[[file:a.png]] [[file:b.png][B]]\n** Two\n"
                                 "[[file:c\\[1\\].png]] [[https://example.org][<file:a b.png>]]\n"))
        (define rows (org-scan s))
        (define p 0)
        (define mark #f)
        (define (ctx op . args)
          (case op ((mode) 'org) ((selection) (values p mark)) ((absolute-point) p)
                ((view) (case (car args) ((scope) 0) ((size) (string-length s)) ((visible) s)))))
        (define (verify expected)
          (let ((data (org-inline-index rows #t #f #f #f (preview-options 0) #f)))
            (let ((images
                   (apply append
                     (vector->list
                       (vector-map
                         (lambda (r) (map (lambda (v) (vector-ref v 2))
                                       (filter (lambda (v) (eq? (vector-ref v 3) 'image))
                                               (hashtable-ref data (row-start r) '())))) rows)))))
              (check (equal? expected images) expected images))))
        (define preview (preview-command 'preview))
        (verify '())
        (preview ctx)
        (verify '("a.png"))
        (set! p (find-string s "file:c" 0))
        (preview ctx)
        (verify '("a.png" "c[1].png"))
        (preview ctx)
        (verify '("a.png"))
        (parameterize ((current-prefix-argument 11)) (preview ctx))
        (verify '("a.png" "b.png" "c[1].png" "a b.png"))
        (set! mark (find-string s "file:b" 0))
        ((preview-command 'clear) ctx)
        (verify '("a.png" "a b.png"))
        (set! mark #f)
        ((preview-command 'refresh) ctx)
        (verify '("a.png" "c[1].png" "a b.png"))
        (forget-buffer! 'images)
        (check (null? (runtime-ref 'tracked-points)))))))
(display "Scheme, Org and Workbench source checks passed\n")
