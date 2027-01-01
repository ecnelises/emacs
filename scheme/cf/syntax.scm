;; SPDX-License-Identifier: GPL-3.0-or-later
;; Span coordinates are Unicode scalars. No project code is evaluated.
(library (cf syntax)
  (export code-mode? c-modes c-source-mode c-structure ocaml-structure comment-start syntax-literals
          language-index language-name-at analyze-source source-outline syntax-styles
          syntax-backend syntax-issue syntax-definitions advance-syntax syntax-window
          syntax-grammar-directory syntax-grammar-status language-completions completion-name-at
          walk-literals advance-literals literal-at
          method-face type-face parameter-face macro-face)
  (import (chezscheme) (cf source) (cf scheme-forms) (cf document-syntax) (cf ocaml) (cf dune)
          (only (cf ocaml-stdlib) ocaml-stdlib-names)
          (only (cf eldoc-builtins) racket-documentation-names)
          (only (cf scribble) scribble-commands scribble-lex advance-scribble scribble-literal))

  (define-record-type syntax-data (fields backend styles definitions references issue))
  (define syntax-backend syntax-data-backend)
  (define syntax-styles syntax-data-styles)
  (define syntax-issue syntax-data-issue)
  (define syntax-definitions syntax-data-definitions)

  ;; The project picker and idle completion must offer the same defaults.
  (define racket-words
    (delay
      (let ((seen (make-hashtable string-hash string=?)))
        (for-each (lambda (s) (hashtable-set! seen s #t))
                  (append racket-completions (force racket-documentation-names)))
        (list-sort string<? (vector->list (hashtable-keys seen))))))
  (define ocaml-words (delay (append ocaml-keywords (force ocaml-stdlib-names))))
  (define (language-completions mode chez)
    (case mode
      ((scheme) (force chez))
      ((racket) (force racket-words))
      ((scribble) (append scribble-commands (force racket-words)))
      ((ocaml) (force ocaml-words))
      ((dune) dune-keywords)
      (else '())))

  (define (code-mode? mode)
    (memq mode '(scheme racket elisp lisp conf perl sql xml prog c cpp objc objcpp java csharp idl pike awk
                 go gomod python rust ruby shell swift javascript ocaml dune scribble
                 typescript json jsonc yaml typst cmake dockerfile make toml llvm mir tablegen
                 ssh-config asm cperl diff lisp-interaction outline fortran f90 pascal sgml
                 latex plain-tex rst verilog tcl makefile-gmake conf-space js-json)))
  (define (grammar mode)
    (case mode
      ((cperl) 'perl) ((conf-space) 'conf) ((sgml html) 'xml) ((makefile-gmake) 'make)
      ((js-json) 'json) ((lisp-interaction) 'elisp) ((f90) 'fortran)
      (else mode)))
  (define c-modes '(c cpp objc objcpp java csharp idl pike awk))
  (define (id-char? c)
    (or (char-alphabetic? c) (char-numeric? c) (memv c '(#\_ #\$))))
  ;; In Ruby, square, square?, square!, @square and @@square are
  ;; distinct names. The ! in != and !~ still starts an operator.
  (define (ruby-suffix? s i)
    (and (< 0 i (string-length s)) (memv (string-ref s i) '(#\! #\?))
         (id-char? (string-ref s (- i 1)))
         (or (= (+ i 1) (string-length s))
             (not (memv (string-ref s (+ i 1)) '(#\= #\~))))))
  (define (language-name-at mode s p)
    (define ruby? (eq? mode 'ruby))
    (define (part? i)
      (let ((c (string-ref s i)))
        (or (id-char? c) (and ruby? (eqv? c #\@)))))
    (cond
      ((lisp-mode? mode) (source-name-at s p mode))
      ((eq? mode 'scribble) (source-name-at s p 'racket))
      ((eq? mode 'ocaml) (ocaml-name-at s p))
      (else
       (let* ((start (if (and ruby? (> p 1) (ruby-suffix? s (- p 1))) (- p 1) p))
              (a (let left ((i start))
                   (if (and (> i 0) (part? (- i 1))) (left (- i 1)) i)))
              (b (let right ((i start))
                   (if (and (< i (string-length s)) (part? i)) (right (+ 1 i)) i))))
         (and (< a b) (substring s a (if (and ruby? (ruby-suffix? s b)) (+ b 1) b)))))))

  (define (completion-name-at mode s p)
    (if (eq? mode 'ocaml) (ocaml-completion-name-at s p) (language-name-at mode s p)))

  ;; The optional native parser is looked up lazily. The Scheme scanner
  ;; remains usable in the source tests and with no installed grammars.
  (define parser
    (delay (and (foreign-entry? "cf_parse_source")
                (or (not (foreign-entry? "cf_tree_sitter_enabled"))
                    (positive? ((foreign-procedure "cf_tree_sitter_enabled" () int))))
                (foreign-procedure "cf_parse_source" (string string u8* size_t u8* size_t) int))))
  (define (grammar-name mode)
    (case mode
      ((shell) "bash") ((csharp) "c_sharp") ((objcpp) "cpp")
      (else (symbol->string mode))))
  (define (supports-grammar? mode)
    (not (or (lisp-mode? mode) (memq mode '(markdown ocaml scribble)))))
  ;; Cache hits must respect the same profile input as fresh analysis.
  ;; Org uses this key for the programming languages in source blocks.
  (define (syntax-grammar-directory mode)
    (and (supports-grammar? mode)
         (let ((dir (getenv "CHEZ_EDITOR_GRAMMARS")))
           (and dir (path-absolute? dir) (force parser) dir))))
  ;; The health page must not load native code to test a filename.
  (define (syntax-grammar-status mode)
    (define dir (getenv "CHEZ_EDITOR_GRAMMARS"))
    (define language (grammar mode))
    (cond
      ((not (and (code-mode? mode) (supports-grammar? language))) "Scheme")
      ((not (force parser)) "Scheme  (Tree-sitter runtime not built)")
      ((or (not dir) (string=? dir "")) "Scheme  (CHEZ_EDITOR_GRAMMARS unset)")
      ((not (path-absolute? dir)) "Scheme  (set an absolute CHEZ_EDITOR_GRAMMARS path)")
      (else
       (let* ((suffix (case (machine-type)
                        ((i3nt ti3nt a6nt ta6nt arm64nt tarm64nt) ".dll")
                        ((a6osx ta6osx arm64osx tarm64osx) ".dylib")
                        (else ".so")))
              (file (path-build dir (string-append "libtree-sitter-" (grammar-name language) suffix))))
         (if (file-regular? file) (string-append "Grammar file found  " file)
             (string-append "Scheme  (missing " file ")"))))))
  (define (parse mode s emit)
    (let ((dir (syntax-grammar-directory mode)))
      (and dir
           (<= (string-length s) 524288)
           (let* ((bytes (string->utf8 s)) (sz (bytevector-length bytes)))
             ;; Avoid allocating a span table for an over-budget UTF-8
             ;; input. The editor and output positions count scalars.
             (and (<= sz 524288)
                  (let* ((capacity (min 131072 (+ 16 (string-length s))))
                         (out (make-bytevector (* 12 capacity)))
                         (language (grammar-name mode))
                         (n ((force parser) dir language bytes sz out capacity)))
                    (and (>= n 0)
                         (do ((i 0 (+ i 12))) ((= i (* 12 n)) #t)
                           (emit (bytevector-u32-native-ref out i)
                                 (bytevector-u32-native-ref out (+ i 4))
                                 (bytevector-u32-native-ref out (+ i 8)))))))))))

  (define keywords
    '("and" "as" "async" "await" "begin" "break" "case" "catch" "class" "cond" "const"
      "continue" "def" "define" "define-syntax" "defun" "do" "elif" "else" "end" "enum"
      "except" "export" "extern" "false" "finally" "fn" "for" "from" "func" "function"
      "if" "impl" "import" "in" "inline" "int" "interface" "lambda" "let" "let*" "letrec"
      "library" "match" "mod" "module" "mut" "namespace" "new" "nil" "not" "null" "or"
      "package" "pass" "private" "pub" "public" "raise" "return" "self" "set!" "static"
      "struct" "switch" "throw" "trait" "true" "try" "type" "typedef" "unless" "use"
      "var" "void" "when" "while" "with" "yield"))
  (define (keyword-set words)
    (let ((table (make-hashtable string-hash string=?)))
      (for-each (lambda (word) (hashtable-set! table word #t)) words)
      table))
  (define common-keywords (keyword-set keywords))
  (define ruby-keywords
    (keyword-set '("BEGIN" "END" "alias" "and" "begin" "break" "case" "class" "def" "defined?"
                   "do" "else" "elsif" "end" "ensure" "false" "for" "if" "in" "module" "next"
                   "nil" "not" "or" "redo" "rescue" "retry" "return" "self" "super" "then"
                   "true" "undef" "unless" "until" "when" "while" "yield"
                   "__FILE__" "__LINE__" "__ENCODING__")))
  (define heads '("class" "def" "defun" "enum" "fn" "func" "function" "interface" "module"
                  "namespace" "struct" "trait" "type"))
  (define (scheme-lex mode s emit literals-only? context)
    (define (observe kind a b)
      (case kind
        ((comment) (emit a b 3))
        ((literal) (emit a b 2))
        ((definition) (unless literals-only? (emit a b 5)))
        ((atom quoted-atom)
         (unless literals-only?
           (emit a b
             (cond ((char-numeric? (string-ref s a)) 4)
                   ((and (eq? kind 'atom) (<= (- b a) 32) (scheme-form mode (substring s a b))) 1)
                   (else 7)))))))
    (walk-scheme s observe context mode))
  (define (lex mode s emit . literals-only)
    (case mode
      ((scheme racket) (scheme-lex mode s emit (pair? literals-only) #f))
      ((scribble)
       (scribble-lex s 0 #f (lambda (a b k) (when (or (null? literals-only) (memv k '(2 3)))
                                              (emit a b k))) #f))
      ((dune) (dune-lex s emit (pair? literals-only) #f #f))
      ((ocaml) (ocaml-lex s emit (pair? literals-only) #f #f))
      (else (lex-other mode s emit (pair? literals-only) #f #f))))
  (define (lex-other mode s emit literals-only? context save)
    (define n (string-length s))
    (define lisp? (lisp-mode? mode))
    (define ruby? (eq? mode 'ruby))
    (define semicolon? (or lisp? (memq mode '(llvm asm))))
    (define cpp? (memq mode '(cpp objcpp)))
    (define c-family? (memq mode '(c cpp objc objcpp)))
    (define hash? (memq mode '(python shell ruby awk perl conf yaml cmake make dockerfile toml mir ssh-config tcl)))
    (define slash? (not (or semicolon? hash? (memq mode '(sql xml fortran json)))))
    (define local-words
      (case mode
        ((asm) '("add" "adr" "adrp" "and" "b" "beq" "bne" "bl" "call" "cmp" "dec" "inc" "jmp"
                 "ld" "ldr" "ldp" "lea" "li" "mov" "mul" "nop" "pop" "push" "ret" "stp" "str" "sub" "xor"))
        ((perl) '("sub" "my" "our" "local" "use" "require" "foreach" "package" "elsif" "die" "print" "say"))
        ((fortran) '("program" "subroutine" "function" "contains" "module" "end" "implicit" "none"
                     "use" "integer" "real" "double" "precision" "character" "logical" "parameter"
                     "write" "read" "print" "call" "do" "if" "then" "else" "endif" "stop" "return"))
        ((pascal) '("program" "unit" "begin" "end" "procedure" "function" "type" "uses" "integer"
                    "record" "array" "of" "var" "const" "if" "then" "else" "for" "to" "repeat" "until"))
        ((verilog) '("module" "endmodule" "always" "always_ff" "always_comb" "wire" "reg" "logic" "assign"
                     "input" "output" "inout" "initial" "posedge" "negedge" "parameter" "localparam"
                     "begin" "end" "generate" "endgenerate" "case" "endcase" "task" "endtask"))
        ((tcl) '("set" "unset" "proc" "namespace" "variable" "global" "puts" "foreach" "expr" "switch"
                 "elseif" "upvar" "uplevel" "package" "require" "source" "catch"))
        ((make) '("include" "define" "endef" "ifdef" "ifndef" "ifeq" "ifneq" "endif" "override"
                  "export" "unexport" "wildcard" "shell" "foreach" "patsubst" "call" "eval"))
        (else '())))
    (define declarations
      (case mode
        ((fortran) '("program" "subroutine" "function" "module"))
        ((pascal) '("program" "unit" "procedure" "function"))
        ((tcl) '("proc")) ((perl) '("sub" "package"))
        ((verilog) '("module" "task")) ((elisp lisp) '("defmacro" "defvar" "defcustom" "defconst"))
        (else '())))
    (define (keyword? word)
      (or (hashtable-contains? (if ruby? ruby-keywords common-keywords) word)
          (and (pair? local-words) (member (string-downcase word) local-words))
          (and cpp? (member word '("alignas" "alignof" "concept" "constinit" "co_await" "co_return"
                                   "co_yield" "decltype" "requires" "static_assert" "thread_local"
                                   "static_cast" "dynamic_cast" "const_cast" "reinterpret_cast")))
          (and (memq mode c-modes)
               (member word '("auto" "bool" "char" "constexpr" "consteval" "default" "delete"
                              "double" "explicit" "extends" "final" "float" "friend" "implements"
                              "long" "noexcept" "nullptr" "operator" "override" "protected" "short"
                              "signed" "sizeof" "super" "template" "this" "typename" "union"
                              "unsigned" "using" "virtual" "volatile")))
          (and (eq? mode 'sql)
               (member (string-downcase word)
                       '("select" "as" "from" "where" "and" "or" "not" "null" "in" "is" "join"
                         "left" "right" "on" "create" "table" "delete" "insert" "into" "values"
                         "update" "set" "drop" "alter" "with" "order" "group" "by" "limit" "having")))))
    (define (at i) (and (< i n) (string-ref s i)))
    (define (word? c)
      (or (id-char? c) (and ruby? (eqv? c #\@))
          (and lisp? (memv c '(#\- #\! #\? #\* #\+ #\/ #\: #\> #\< #\=)))))
    (define (skip i)
      (if (and (< i n) (char-whitespace? (at i))) (skip (+ i 1)) i))
    (define (quoted i c w)
      (cond ((>= i n) #f)
            ((and (eq? mode 'yaml) (eqv? c #\') (eqv? c (at i)) (eqv? c (at (+ i 1))))
             (quoted (+ 2 i) c w))
            ((and (eqv? (at i) #\\) (not (and (memq mode '(toml yaml)) (eqv? c #\'))))
             (quoted (+ 2 i) c w))
            ((and (eqv? c (at i))
                  (or (= w 1) (and (eqv? (at (+ i 1)) c) (eqv? (at (+ i 2)) c)))) (+ i w))
            (else (quoted (+ 1 i) c w))))
    (define stack '())
    (define issue #f)
    (define (problem i msg) (unless issue (set! issue (cons i msg))))
    ;; An incomplete display chunk can end inside a quoted string, a
    ;; delimited token (including a C++ raw string) or a nested comment.
    ;; Save just the closing rule to continue at the next line start.
    (define (string-end i from c w)
      (or (quoted from c w)
          (begin
            (problem i "Unterminated string")
            (when save (save (cons c w)))
            #f)))
    (define (until i from token kind msg)
      (let ((end (find-string s token from)))
        (if end (+ end (string-length token))
            (begin
              (problem i msg)
              (when save (save (cons token kind)))
              n))))
    (define (nested i start depth)
      (let block ((k start) (level depth))
        (cond ((>= k n)
               (problem i "Unterminated comment")
               (when save (save level))
               n)
              ((and (eqv? (at k) #\#) (eqv? (at (+ k 1)) #\|))
               (block (+ k 2) (+ level 1)))
              ((and (eqv? (at k) #\|) (eqv? (at (+ k 1)) #\#))
               (if (= level 1) (+ k 2) (block (+ k 2) (- level 1))))
              (else (block (+ k 1) level)))))
    (define (resume)
      (define (finish end kind) (emit 0 end kind) end)
      (cond ((not context) 0)
            ((number? context) (finish (nested 0 0 context) 3))
            ((eq? (car context) 'yaml-block) (finish (yaml-block-end 0 (cdr context)) 2))
            ((char? (car context)) (finish (or (string-end 0 0 (car context) (cdr context)) n) 2))
            (else (finish (until 0 0 (car context) (cdr context) "Incomplete token") (cdr context)))))
    ;; Only a top-level [name] at the start of a line is a table.
    ;; Quoted path segments may contain both # and closing brackets.
    (define (table-header i)
      (and (null? stack)
           (let start ((k (- i 1)))
             (or (< k 0) (char=? (at k) #\newline)
                 (and (memv (at k) '(#\space #\tab)) (start (- k 1)))))
           (let* ((width (if (eqv? (at (+ i 1)) #\[) 2 1)) (a (+ i width)))
             (let scan ((k a) (q #f))
               (let ((c (at k)))
                 (cond ((or (not c) (memv c '(#\return #\newline))) #f)
                       ((and (eqv? q #\") (eqv? c #\\)) (scan (+ k 2) q))
                       (q (scan (+ k 1) (and (not (eqv? q c)) q)))
                       ((memv c '(#\" #\')) (scan (+ k 1) c))
                       ((eqv? c #\]) (and (> k a) (or (= width 1) (eqv? (at (+ k 1)) #\]))
                                          (begin (emit a k 5) (+ k width))))
                       ((memv c '(#\# #\[ #\=)) #f)
                       (else (scan (+ k 1) #f))))))))
    ;; Ignore map-like text inside literal and folded scalar values.
    ;; Carry the margin through the same line checkpoints as strings.
    (define (yaml-block-end start margin)
      (let line ((i start))
        (let spaces ((k i))
          (cond ((>= k n) (when save (save (cons 'yaml-block margin))) n)
                ((memv (at k) '(#\space #\tab #\return)) (spaces (+ k 1)))
                ((eqv? (at k) #\newline) (line (+ k 1)))
                ((<= (- k i) margin) i)
                (else (let ((end (find-string s "\n" k))) (line (if end (+ end 1) n))))))))
    (define (yaml-block i)
      (and (let before ((k (- i 1)))
             (and (>= k 0) (case (at k)
                             ((#\space #\tab) (before (- k 1)))
                             ((#\: #\-) (< k (- i 1)))
                             (else #f))))
           (let start ((a (- i 1)))
             (if (and (>= a 0) (not (eqv? (at a) #\newline))) (start (- a 1))
                 (let* ((base (+ a 1)) (end (find-string s "\n" i)))
                   ;; In "- run: |" subsequent keys align with run.
                   (let margin ((k (skip base)))
                     (if (and (eqv? (at k) #\-) (memv (at (+ k 1)) '(#\space #\tab))
                              (< (skip (+ k 1)) i))
                         (margin (skip (+ k 1)))
                         (yaml-block-end (if end (+ end 1) n) (- k base)))))))))
    ;; A mapping can start on its own line, in a sequence, or inside
    ;; a flow collection. A colon inside a URL or a time is scalar text.
    (define (yaml-key-end i)
      (define (start? k)
        (or (< k 0)
            (case (at k)
              ((#\newline #\return #\{ #\[ #\,) #t)
              ((#\space #\tab) (start? (- k 1)))
              ((#\-) (and (< (+ k 1) i) (start? (- k 1))))
              (else #f))))
      (and (not (and (eqv? (at i) #\-) (< (+ i 1) n) (char-whitespace? (at (+ i 1)))))
           (start? (- i 1))
           (if (memv (at i) '(#\" #\'))
               (let ((end (quoted (+ i 1) (at i) 1)))
                 (and end
                      (let spaces ((j end))
                        (case (at j)
                          ((#\space #\tab) (spaces (+ j 1)))
                          ((#\:) end)
                          (else #f)))))
               (let scan ((j i) (end i))
                 (let ((c (at j)))
                   (cond ((or (not c) (memv c '(#\return #\newline #\# #\{ #\} #\[ #\] #\,))) #f)
                         ((and (eqv? c #\:) (or (= (+ j 1) n) (char-whitespace? (at (+ j 1)))))
                          (and (> end i) end))
                         (else (scan (+ j 1) (if (char-whitespace? c) end (+ j 1))))))))))
    (define (toml-key? end)
      (let loop ((k end))
        (case (at k)
          ((#\space #\tab) (loop (+ k 1)))
          ((#\= #\.) #t)
          (else #f))))
    ;; A C++ raw literal may contain quotes, comments and entire lines
    ;; of code. Only a matching )delimiter" (up to 16 d-chars) ends it.
    (define (raw-end start)
      (define r (case (at start)
                  ((#\R) start)
                  ((#\u) (+ start (if (eqv? (at (+ start 1)) #\8) 2 1)))
                  ((#\U #\L) (+ start 1))
                  (else #f)))
      (and r (eqv? (at r) #\R) (eqv? (at (+ r 1)) #\")
           (or (zero? start) (not (id-char? (at (- start 1)))))
           (let scan ((i (+ r 2)))
             (let ((ch (at i)))
               (cond ((or (not ch) (> i (+ r 18)) (char-whitespace? ch) (memv ch '(#\) #\\))) #f)
                     ((char=? ch #\()
                      (until start (+ i 1) (string-append ")" (substring s (+ r 2) i) "\"")
                             2 "Unterminated raw string"))
                     (else (scan (+ i 1))))))))
    (define (directive-end i)
      (and (let back ((k (- i 1)))
             (or (< k 0) (eqv? (at k) #\newline)
                 (and (char-whitespace? (at k)) (back (- k 1)))))
           (let spaces ((a (+ i 1)))
             (if (memv (at a) '(#\space #\tab)) (spaces (+ a 1))
                 (let word ((b a))
                   (if (and (< b n) (id-char? (at b))) (word (+ b 1))
                       (and (member (substring s a b)
                              '("if" "ifdef" "ifndef" "elif" "elifdef" "elifndef" "else" "endif"
                                "define" "undef" "include" "include_next" "import" "pragma"
                                "line" "error" "warning" "embed")) b)))))))
    (let loop ((i (resume)) (prev #f))
      (let* ((c (at i)) (j (+ 1 i)) (d (at j)))
        (cond
          ((not c) (or issue (and (pair? stack) (cons (cdar stack) "Unclosed delimiter"))))
          ((char-whitespace? c) (loop j prev))
          ((and (eq? mode 'yaml) (memv c '(#\| #\>)) (yaml-block i))
           => (lambda (end) (emit i end 2) (loop end #f)))
          ((and (eq? mode 'yaml) (not literals-only?) (yaml-key-end i))
           => (lambda (end) (emit i end 1) (loop end #f)))
          ((and c-family? (not literals-only?) (eqv? c #\#) (directive-end i))
           => (lambda (end) (emit i end 1) (loop end #f)))
          ((or (and semicolon? (eqv? c #\;)) (and hash? (eqv? c #\#))
               (and (eq? mode 'fortran) (eqv? c #\!))
               (and (eq? mode 'asm) (or (and (eqv? c #\#) (not (and d (char-numeric? d))))
                                        (and (eqv? c #\/) (eqv? d #\/))))
               (and (eq? mode 'conf) (eqv? c #\;))
               (and (eq? mode 'sql) (eqv? c #\-) (eqv? d #\-))
               (and slash? (not (eq? mode 'css)) (eqv? c #\/) (eqv? d #\/)))
           (let ((end (or (find-string s "\n" j) n))) (emit i end 3) (loop end prev)))
          ((and (eq? mode 'pascal) (or (eqv? c #\{) (and (eqv? c #\() (eqv? d #\*))))
           (let ((end (until i j (if (eqv? c #\{) "}" "*)") 3 "Unterminated Pascal comment")))
             (emit i end 3) (loop end prev)))
          ((and (eq? mode 'xml) (eqv? c #\<) (eqv? d #\!)
                (eqv? (at (+ i 2)) #\-) (eqv? (at (+ i 3)) #\-))
           (let ((end (until i (+ i 4) "-->" 3 "Unterminated XML comment")))
             (emit i end 3) (loop end prev)))
          ((or (and (or slash? (eq? mode 'sql)) (eqv? c #\/) (eqv? d #\*))
               (and lisp? (eqv? c #\#) (eqv? d #\|)))
           (let ((end (if lisp? (nested i (+ j 1) 1) (until i (+ j 1) "*/" 3 "Unterminated comment"))))
             (emit i end 3) (loop end prev)))
          ((and lisp? (eqv? c #\#) (eqv? d #\\))
           (let ((end (let scan ((k (min n (+ i 3))))
                        (if (and (< k n) (char-alphabetic? (at k))) (scan (+ k 1)) k))))
             (when literals-only? (emit i end 2)) (loop end #f)))
          ((and cpp? (raw-end i)) =>
           (lambda (end) (emit i end 2) (loop end #f)))
          ((and (eq? mode 'toml) (not literals-only?) (eqv? c #\[) (table-header i))
           => (lambda (end) (loop end #f)))
          ;; C23 and C++14 use apostrophes inside numbers. Keep them
          ;; distinct from character literals such as u8'X'.
          ((and c-family? (char-numeric? c)
                (or (zero? i) (not (id-char? (at (- i 1))))))
           (let number ((k j))
             (cond ((and (< k n) (id-char? (at k))) (number (+ k 1)))
                   ((and (eqv? (at k) #\') (< (+ k 1) n) (id-char? (at (+ k 1))))
                    (number (+ k 2)))
                   (else (unless literals-only? (emit i k 4)) (loop k #f)))))
          ((and (eq? mode 'yaml) (eqv? c #\') (> i 0) (id-char? (at (- i 1))))
           (loop j #f))
          ((or (eqv? c #\") (and (not lisp?) (not (memq mode '(verilog xml json make tcl)))
                                  (memv c '(#\' #\x60))))
           (let* ((w (if (and (memq mode '(python toml)) (eqv? c d) (eqv? c (at (+ j 1)))) 3 1))
                  (end (string-end i (+ i w) c w)))
             (emit i (or end n) (if (and end (eq? mode 'toml) (toml-key? end) (not literals-only?)) 1 2))
             (loop (or end n) #f)))
          (literals-only? (loop j #f))
          ((and (eq? mode 'toml) (or (word? c) (memv c '(#\- #\+))))
           (let* ((end (let scan ((k j))
                         (if (and (< k n) (or (word? (at k)) (memv (at k) '(#\- #\+ #\. #\:))))
                             (scan (+ k 1)) k)))
                  (word (substring s i end)))
             (emit i end (cond ((toml-key? end) 1) ((member word '("true" "false")) 1)
                               (else 4)))
             (loop end #f)))
          ((word? c)
           (let* ((base (let next ((k j)) (if (and (< k n) (word? (at k))) (next (+ k 1)) k)))
                  (end (if (and ruby? (ruby-suffix? s base)) (+ base 1) base))
                  (word (substring s i end))
                  (symbol? (and ruby?
                                (or (and (positive? i) (eqv? (at (- i 1)) #\:)
                                         (or (= i 1) (not (eqv? (at (- i 2)) #\:))))
                                    (and (eqv? (at end) #\:) (not (eqv? (at (+ end 1)) #\:))))))
                  (definition? (or (member prev (if ruby? '("class" "def" "module") heads))
                                   (and prev (pair? declarations) (member (string-downcase prev) declarations))
                                   (and (memq mode '(asm make)) (eqv? (at end) #\:))
                                   (and (memq mode '(javascript typescript swift)) (member prev '("const" "let" "var")))
                                   (and (memq mode c-modes) (null? stack) prev
                                        (eqv? (at (skip end)) #\()))))
             (emit i end (cond (symbol? 2) ((char-numeric? c) 4)
                               ((and (eq? mode 'xml) (> i 0) (memv (at (- i 1)) '(#\< #\/))) 1)
                               ((keyword? word) 1)
                               (definition? 5) (else 7)))
             (if (and ruby? (equal? prev "def") (equal? word "self") (eqv? (at end) #\.))
                 (loop (+ end 1) prev)
                 (loop end (and (not symbol?) word)))))
          (else
           (cond ((memv c '(#\( #\[ #\{)) (set! stack (cons (cons c i) stack)))
                 ((memv c '(#\) #\] #\}))
                  (if (and (pair? stack)
                           (eqv? (caar stack) (case c ((#\)) #\() ((#\]) #\[) (else #\{))))
                      (set! stack (cdr stack))
                      (problem i "Unexpected closing delimiter"))))
           (loop j (and (eqv? c #\*) prev)))))))

  ;; Preserve offsets but mask delimiters, labels and embedded newlines
  ;; inside comments and strings. Indentation can recognize a continuation
  ;; by testing the preceding LF without a second lexer.
  (define (masked-source text comments? scan)
    (define out (string-copy text))
    (scan
      (lambda (a b kind)
        (let ((mask (if (and (= kind 3) comments?) #\x1 #\nul)))
          (do ((i a (+ i 1))) ((= i b)) (string-set! out i mask)))))
    out)
  (define (c-structure mode text . mark-comments)
    (masked-source text (and (pair? mark-comments) (car mark-comments))
      (lambda (emit) (lex (grammar mode) text emit #t))))
  (define (ocaml-structure text previous save)
    (masked-source text #t (lambda (emit) (ocaml-lex text emit #t previous save))))

  ;; Pair editing and matching share lexical checkpoints. Report only
  ;; strings and comments, without a tree or a definition index.
  (define (walk-literals mode text base previous emit save)
    (case mode
      ((ocaml) (ocaml-lex text emit #t previous save))
      ((scribble)
       (scribble-lex text base previous
         (and emit (lambda (a b k) (when (memv k '(2 3)) (emit a b k)))) save))
      ((scheme racket dune)
       (scan-scheme-fragment text
         (lambda (kind a b) (when (and emit (eq? kind 'literal)) (emit a b 2)))
         mode (and emit (lambda (a b) (emit a b 3))) previous save))
      (else
       (when (and (or (code-mode? mode) (memq mode '(css html)))
                  (not (memq mode '(diff outline rst latex plain-tex))))
         (lex-other (grammar mode) text (or emit (lambda (a b k) (void))) #t previous save)))))
  (define (advance-literals text base previous mode)
    (let ((next #f))
      (walk-literals mode text base previous #f (lambda (s) (set! next s)))
      next))
  (define (literal-at mode previous text)
    (let ((state (advance-literals text 0 previous mode)))
      (case mode
        ((ocaml) (ocaml-literal-at text state))
        ((scribble) (scribble-literal state))
        ((dune) (and state (car state)))
        ((scheme racket)
         (or (and state (car state))
             (let ((n (string-length text)))
               (and (>= n 2) (string=? (substring text (- n 2) n) "#\\")))))
        (else #f))))

  (define (syntax-literals mode text)
    (define spans '())
    (define issue
      (lex (grammar mode) text
        (lambda (a b kind) (set! spans (cons (vector a b kind) spans))) #t))
    (values (reverse spans) issue))

  (define (comment-start mode text)
    (call/cc
      (lambda (found)
        (lex (grammar mode) text (lambda (a b k) (when (= k 3) (found a))) #t)
        #f)))

  ;; Header names alone often cannot distinguish the languages. Use the
  ;; lexer so "class" in a comment or a string is not a C++ declaration.
  (define (c-source-mode text)
    (define prev #f)
    (define (next i)
      (and (< i (string-length text))
           (let ((c (string-ref text i)))
             (if (memv c '(#\tab #\space)) (next (+ i 1)) c))))
    (call/cc
      (lambda (found)
        (lex 'cpp text
          (lambda (a b kind)
            (unless (memv kind '(2 3))
              (let ((word (substring text a b)) (after (next b)))
                (when (or (member word '("constexpr" "noexcept" "decltype" "static_cast" "nullptr"))
                          (and (member word '("namespace" "class" "using" "typename"))
                               after (or (char-alphabetic? after) (char=? after #\_)))
                          (and (equal? word "namespace") (eqv? after #\{))
                          (and (equal? word "template") (eqv? after #\<))
                          (and (or (equal? prev "struct") (equal? word "final")) (eqv? after #\:))
                          ;; Match the complete header. <string.h> and
                          ;; <string> are very different signals here.
                          (and (equal? prev "include") (> a 0) (char=? #\< (string-ref text (- a 1)))
                               (< b (string-length text)) (char=? #\> (string-ref text b))
                               (member word '("iostream" "string" "string_view" "vector" "tuple"
                                              "map" "memory" "set" "unordered_map" "unordered_set"))))
                  (found 'cpp))
                (set! prev (if (and (eqv? (string-ref text a) #\#) (>= (- b a) 8)
                                    (string=? (substring text (- b 7) b) "include"))
                               "include" word))))))
        'c)))

  ;; Keep embedded definitions and diagnostics out of the prose index.
  ;; Like the host document, fenced source uses the window-safe lexer.
  (define (markdown text base prior emit paint)
    (markdown-styles text emit prior
      (and (or paint (not emit))
           (lambda (mode a b context)
             (let ((source (substring text a b)))
               (if paint
                   (vector-for-each
                     (lambda (v) (paint (vector-ref v 0) (vector-ref v 1) (vector-ref v 2)))
                     (syntax-window mode source a context))
                   (advance-syntax source a context mode))))) base))

  ;; Redisplay never sends a fragment to a whole-document parser, or
  ;; publishes a diagnostic for a delimiter outside the visible slice.
  (define (advance-syntax text base previous mode)
    (case mode
      ((scheme racket) (advance-scheme text previous mode))
      ((scribble) (advance-scribble text base previous))
      ((ocaml dune)
       (let ((next #f))
         ((if (eq? mode 'ocaml) ocaml-lex dune-lex) text #f #f previous (lambda (s) (set! next s)))
         next))
      ((markdown) (markdown text base previous #f #f))
      ((diff dired git-rebase outline rst latex plain-tex) #f)
      (else
       (let ((next #f))
         (lex-other (grammar mode) text (lambda (a b k) (void)) #t previous (lambda (s) (set! next s)))
         next))))
  ;; Color calls at display time only. Identifiers remain references
  ;; for the index, even when they look like a function declarator.
  (define (call-after? mode text end)
    (define n (string-length text))
    (define (paren? i)
      (and (< i n)
           (let ((c (string-ref text i)))
             (or (char=? c #\() (and (char-whitespace? c) (paren? (+ i 1)))))))
    (and (memq mode '(c cpp objc objcpp))
         (or (paren? end)
             ;; Bound lookahead on ambiguous '<' in comparisons. Accept
             ;; adjacent template arguments such as cast<T> and f<A<B>>.
             (and (memq mode '(cpp objcpp)) (< end n) (char=? (string-ref text end) #\<)
                  (let loop ((i (+ end 1)) (depth 1))
                    (and (< i n) (< (- i end) 256)
                         (case (string-ref text i)
                           ((#\>) (if (= depth 1) (paren? (+ i 1))
                                     (loop (+ i 1) (- depth 1))))
                           ((#\<) (loop (+ i 1) (+ depth 1)))
                           ((#\; #\{ #\} #\( #\) #\= #\/ #\" #\' #\newline #\return) #f)
                           (else (loop (+ i 1) depth)))))))))
  ;; Extended colors 1..8 belong to Org. Keep token classification
  ;; independent of palette selection and of the definition index.
  (define method-face #x900)
  (define type-face #xa00)
  (define parameter-face #xb00)
  (define macro-face #xc00)
  (define (c-identifier-face mode text a b kind)
    (define n (string-length text))
    (define (at i) (and (<= 0 i) (< i n) (string-ref text i)))
    (define (skip i step)
      (if (and (at i) (char-whitespace? (at i))) (skip (+ i step) step) i))
    (define left (skip (- a 1) -1))
    (define before (at left))
    ;; A name on the next line is weak evidence for a declaration.
    ;; Keep the local hint consistent across viewport boundaries.
    (define after
      (let loop ((i b))
        (if (memv (at i) '(#\space #\tab)) (loop (+ i 1)) (at i))))
    (define (member-call?)
      (or (eqv? before #\.) (and (eqv? before #\>) (eqv? (at (- left 1)) #\-))))
    (define (upper-name?)
      (and (> (- b a) 1) (char-upper-case? (at a))
           (let loop ((i (+ a 1)))
             (or (= i b) (and (not (char-lower-case? (at i))) (loop (+ i 1)))))))
    (define (word-start i)
      (if (and (>= i 0) (id-char? (at i))) (word-start (- i 1)) (+ i 1)))
    (define (previous-word? words)
      (and before (id-char? before)
           (member (substring text (word-start left) (+ left 1)) words)))
    ;; Only recognize simple typed parameters locally. A language
    ;; server can also resolve uses of the parameter inside the body.
    (define (parameter?)
      (and (memv after '(#\, #\) #\=))
           (let pointer ((i left))
             (cond ((memv (at i) '(#\& #\*)) (pointer (skip (- i 1) -1)))
                   ((and (at i) (id-char? (at i)))
                    (let* ((start (word-start i)) (prior (skip (- start 1) -1)))
                      (and (or (char-upper-case? (at start))
                               (member (substring text start (+ i 1))
                                 '("int" "char" "bool" "float" "double" "long" "short"
                                   "unsigned" "signed" "void" "auto" "size_t")))
                           (or (memv (at prior) '(#\( #\,))
                               (and (at prior) (id-char? (at prior))
                                    (equal? (substring text (word-start prior) (+ prior 1)) "const")
                                    (memv (at (skip (- (word-start prior) 1) -1)) '(#\( #\,)))))))
                   (else #f)))))
    (cond
      ((and (previous-word? '("define" "ifdef" "ifndef" "undef"))
            (eqv? (at (skip (- (word-start left) 1) -1)) #\#)) macro-face)
      ((previous-word? '("class" "struct" "enum" "union" "typename")) type-face)
      ((call-after? mode text b)
       (cond ((member-call?) method-face) ((upper-name?) macro-face) (else 5)))
      ((parameter?) parameter-face)
      ((and (char-upper-case? (at a))
            (or (and after (char-alphabetic? after) (not (memv before '(#\. #\>))))
                (memv after '(#\& #\*))
                (and (eqv? before #\<) (memv after '(#\> #\,)))))
       type-face)
      ((= kind 5) 5)
      (else #f)))
  (define (paint-token mode text paint a b k)
    (when (< a b)
      (cond ((and (memv k '(5 7)) (memq mode '(c cpp objc objcpp)))
             (let ((face (c-identifier-face mode text a b k)))
               (when face (paint a b face))))
            ((= k 7) (void))
            ((and (eq? mode 'markdown) (= k 5)) (paint a b #x120))
            (else (paint a b k)))))
  (define (syntax-window mode text base context)
    (define spans '())
    (define (paint a b k)
      (set! spans (cons (vector (+ base a) (+ base b) k) spans)))
    (define (emit a b k)
      (paint-token mode text paint a b k))
    (case mode
      ((scheme racket) (scheme-lex mode text emit #f context))
      ((scribble) (scribble-lex text base context emit #f))
      ((dune) (dune-lex text emit #f context #f))
      ((ocaml) (ocaml-lex text emit #f context #f))
      ((markdown) (markdown text base context emit paint))
      ((diff dired git-rebase outline rst latex plain-tex) (document-styles mode text emit))
      (else (lex-other (grammar mode) text emit #f context #f)))
    (list->vector (reverse spans)))

  (define (scan-syntax mode s paint? needle)
    (define spans '()) (define defs '()) (define refs '()) (define issue #f)
    (define (paint a b k) (set! spans (cons (vector a b k) spans)))
    (define (emit a b k)
      (when (and (= k 6) (not issue)) (set! issue (cons a "Syntax error")))
      (when (= k 5) (set! defs (cons (cons a (substring s a b)) defs)))
      (when (and needle (or (memv k '(5 7)) (and (= k 1) (memq mode '(ocaml scribble))))
                 (= (- b a) (string-length needle))
                 (string=? needle (substring s a b)))
        (set! refs (cons a refs)))
      (when paint? (paint-token mode s paint a b k)))
    (let ((native? (and (not (eq? mode 'markdown)) (parse (grammar mode) s emit))))
      ;; YAML keys need the same face in a viewport and a whole file.
      ;; Keep native parser diagnostics, but leave display policy in Scheme.
      (when (and native? paint? (eq? mode 'yaml))
        (set! spans (reverse (vector->list (syntax-window mode s 0 #f)))))
      (unless native?
        (case mode
          ((markdown) (markdown s 0 #f emit (and paint? paint)))
          ((scribble)
           (set! issue
             (scribble-lex s 0 #f emit #f
               (lambda (a b level title) (set! defs (cons (cons a title) defs))))))
          ((diff dired git-rebase outline rst latex plain-tex) (document-styles mode s emit))
          (else (set! issue (lex (grammar mode) s emit)))))
      (make-syntax-data (if native? "Tree-sitter" "Scheme")
                        (list->vector (reverse spans)) (reverse defs) (reverse refs) issue)))

  (define (analyze-source mode s) (scan-syntax mode s #t #f))
  ;; Command status and clients need symbols and the backend, but never
  ;; color the source. Keep the same issue and definition coordinates.
  (define (source-outline mode s)
    (if (memq mode '(scheme racket))
        (let-values (((defs refs issue) (scheme-index s #f mode)))
          (make-syntax-data "Scheme" '#() defs refs issue))
        (scan-syntax mode s #f #f)))
  (define (language-index mode s needle)
    (if (memq mode '(scheme racket)) (scheme-index s needle mode)
        (let ((data (scan-syntax mode s #f needle)))
          (values (syntax-definitions data) (syntax-data-references data) (syntax-issue data))))))
