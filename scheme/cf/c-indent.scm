;; SPDX-License-Identifier: GPL-3.0-or-later
;; One forward pass over the requested lines and a bounded prefix.
;; The lexer distinguishes comments from literals so a '*' at the
;; beginning of a raw string line can never become a comment leader.
(library (cf c-indent)
  (export make-c-indenter c-next-column)
  (import (chezscheme) (only (cf syntax) c-structure) (only (cf source) find-string)
          (only (cf cells) cell columns))

  (define (blank? ch) (memv ch '(#\space #\tab #\return)))
  (define (open? ch) (memv ch '(#\{ #\( #\[)))
  (define (close? ch) (memv ch '(#\} #\) #\])))
  (define (tail code start end)
    (let loop ((i end))
      (and (> i start)
           (let ((c (string-ref code (- i 1))))
             (if (or (blank? c) (char=? c #\x1)) (loop (- i 1)) (- i 1))))))

  (define (make-c-indenter mode text width . preserve)
    (define code (c-structure mode text #t))
    (define keep? (and (pair? preserve) (car preserve)))
    (define brace-offset? (memq mode '(c cpp objc objcpp)))
    (define cpp? (memq mode '(cpp objcpp)))
    (define csharp? (eq? mode 'csharp))
    (define preprocessor? (memq mode '(c cpp objc objcpp csharp idl pike)))
    (define stack '())
    (define depth 0)
    (define pending #f)
    (define single-body? #f)
    (define previous-end #f)
    (define unmatched-ifs '())
    (define chain-column #f)
    (define member-column #f)
    (define in-expression? #f)
    (define ternary? #f)
    (define case-column #f)
    (define comment-column #f)
    (define continued-macro? #f)
    ;; A class, struct or union head whose brace is on a later line.
    (define class-head? #f)
    (define (identifier-char? c)
      (or (char-alphabetic? c) (char-numeric? c) (char=? c #\_)))
    ;; Does code[from, to) introduce a class body? Only a key outside
    ;; template brackets and before any parameter list counts, so
    ;; template<class T> void f() { ... } still opens a function body.
    (define (class-key? from to)
      (let loop ((k from) (angle 0))
        (and (< k to)
             (let ((c (string-ref code k)))
               (cond ((char=? c #\() #f)
                     ((char=? c #\<) (loop (+ k 1) (+ angle 1)))
                     ((char=? c #\>) (loop (+ k 1) (max 0 (- angle 1))))
                     ((identifier-char? c)
                      (let word ((e k))
                        (if (and (< e to) (identifier-char? (string-ref code e))) (word (+ e 1))
                            (or (and (zero? angle) (> e k)
                                     (member (substring code k e) '("class" "struct" "union")))
                                (loop e angle)))))
                     (else (loop (+ k 1) angle)))))))
    ;; An unfinished C++ declaration at end of input can still be a
    ;; declaration prefix. Look for a terminator in the bounded context
    ;; once, without treating a literal or a comment as a terminator.
    (define last-boundary
      (and keep? cpp?
           (let loop ((i (- (string-length code) 1)))
             (cond ((< i 0) -1)
                   ((memv (string-ref code i) '(#\; #\})) i)
                   (else (loop (- i 1)))))))
    (define (track! head stop indent block-column body?)
      ;; A single line can have thousands of delimiters. Advance this
      ;; cursor only as far as the next column we actually need.
      (define cursor head)
      (define x indent)
      (define lambda-init? #f)
      (define signature? (and body? #t))
      (define (column i)
        (let loop ()
          (when (and (< cursor i) (<= x 4096))
            (let ((c (char->integer (string-ref text cursor))))
              (if (<= 32 c 126)
                  (begin (set! x (+ x 1)) (set! cursor (+ cursor 1)))
                  (let-values (((w glyph next) (cell text cursor x)))
                    (set! x (+ x w)) (set! cursor next))))
            (loop)))
        x)
      (do ((i head (+ i 1))) ((>= i stop))
        (let ((ch (string-ref code i)))
          (cond
            ((char=? ch #\?) (set! ternary? #t))
            ((char=? ch #\;) (set! lambda-init? #f) (set! signature? #f))
            ((and cpp? (not chain-column) (memv ch '(#\< #\>)) (< (+ i 1) stop)
                  (char=? ch (string-ref code (+ i 1))))
             (set! chain-column (column i)))
            ((open? ch)
             (when (and cpp? (null? stack) (char=? ch #\[))
               (let ((prev (tail code head i)))
                 (set! lambda-init? (and prev (char=? (string-ref code prev) #\=)))))
             (let* ((brace? (char=? ch #\{))
                    (next (let skip ((j (+ i 1)))
                            (if (and (< j stop) (blank? (string-ref code j))) (skip (+ j 1)) j)))
                    (argument? (and (< next stop) (not (memv (string-ref code next) '(#\x1 #\) #\])))))
                    (hanging? (and csharp? (not brace?) (not argument?)))
                    (col (cond ((and brace? (or (= head i) keep?)) indent)
                               ((and brace? block-column) block-column)
                               ((and brace? (pair? stack) (not (eqv? (vector-ref (car stack) 3) #\{)))
                                ;; A lambda passed to a function hangs from
                                ;; the statement, not the argument column.
                                (+ indent (if (eqv? (string-ref code (- i 1)) #\() width 0)))
                               ((or brace? hanging?) (or case-column depth))
                               (else (column i)))))
               ;; The close delimiter's column and the enclosing block's
               ;; indentation are different for a hanging argument list.
               ;; CC Mode gives the closer of a file-scope lambda a
               ;; half step while keeping its body at the usual depth.
               ;; Inside an initializer or enum, another element aligns
               ;; with its siblings. Only a statement in a function or
               ;; control body should incur a continuation indent.
               (let ((close (if (and brace? lambda-init? (null? stack))
                                (+ col (quotient width 2)) col))
                     (statements?
                      (and brace? keep?
                           (or signature?
                               (and (= i head)
                                    (or (eqv? previous-end #\)) single-body?
                                        (and (pair? stack) (vector-ref (car stack) 5)
                                             (memv previous-end '(#\{ #\} #\; #\:)))))))))
                 ;; Index 6 marks a class body. Members there can end
                 ;; with a colon, but a goto label cannot occur.
                 (set! stack (cons (vector depth close case-column ch unmatched-ifs statements?
                                           (and brace? (if (= i head) class-head? (class-key? head i))))
                                   stack)))
               (when brace? (set! signature? #f))
               (when brace? (set! unmatched-ifs '()))
               (set! case-column #f)
               (set! depth (+ col (cond ((or brace? hanging?) width)
                                       (argument? (- next i)) (else 1))))))
            ((close? ch)
             (when (eqv? ch #\)) (set! signature? #t))
             (if (null? stack)
                 (set! depth (max 0 (- depth width)))
                 (let ((frame (car stack)))
                   (set! depth (vector-ref frame 0))
                   (set! case-column (vector-ref frame 2))
                   (when (char=? (vector-ref frame 3) #\{)
                     (set! unmatched-ifs (vector-ref frame 4)))
                   (set! stack (cdr stack)))))))))
    (lambda (i head stop seed)
      (define (prefix? s)
        (and (<= (+ head (string-length s)) stop)
             (string=? s (substring code head (+ head (string-length s))))))
      (define (skip-space k)
        (if (and (< k stop) (blank? (string-ref code k))) (skip-space (+ k 1)) k))
      (define (identifier? c)
        (or (char-alphabetic? c) (char-numeric? c) (char=? c #\_)))
      (define (word-at? s at)
        (let ((k (+ at (string-length s))))
          (and (<= k stop) (string=? s (substring code at k))
               (or (= k stop) (not (identifier? (string-ref code k)))))))
      (define (word? s) (word-at? s head))
      (define lead (and (< head stop) (string-ref code head)))
      (define prev (and (> i 0) (string-ref code (- i 1))))
      (define last (tail code head stop))
      (define end (and last (string-ref code last)))
      (define blank-line? (or (not lead) (eqv? lead #\return)))
      (define inside-comment? (eqv? prev #\x1))
      (define inside-body? (and (pair? stack) (vector-ref (car stack) 5)))
      (define star? (and inside-comment? (< head stop) (char=? (string-ref text head) #\*)))
      (define macro? continued-macro?)
      (define directive? (or macro? (and preprocessor? (eqv? lead #\#))))
      (define label? (or (prefix? "default:") (prefix? "case ") (prefix? "case\t")))
      (define colon
        (and last
             (let loop ((k head))
               (and (<= k last)
                    (cond ((not (char=? (string-ref code k) #\:)) (loop (+ k 1)))
                          ((and (< k last) (char=? (string-ref code (+ k 1)) #\:)) (loop (+ k 2)))
                          (else k))))))
      (define class-scope? (and (pair? stack) (vector-ref (car stack) 6)))
      ;; An access label is the keyword, an optional Qt "slots"
      ;; qualifier and a single colon. "public static int x;" is a
      ;; member declaration, so it keeps the member column.
      (define access?
        (and cpp? (not member-column) colon
             (exists (lambda (s)
                       (and (word? s)
                            (let ((k (skip-space (+ head (string-length s)))))
                              (or (= k colon)
                                  (and (or (word-at? "slots" k) (word-at? "Q_SLOTS" k))
                                       (= (skip-space (+ k (if (word-at? "slots" k) 5 7))) colon))))))
                     '("public" "private" "protected"))))
      ;; "name:" alone. In a class body it is a member-level label such
      ;; as Qt's "signals:", ends the statement and keeps the member column.
      (define bare-label?
        (and colon (> colon head) (not ternary?) (not label?) (not access?)
             (let loop ((k head))
               (if (and (< k colon) (identifier? (string-ref code k))) (loop (+ k 1))
                   (= (skip-space k) colon)))))
      (define goto-label? (and bare-label? (not class-scope?)))
      (define else? (word? "else"))
      (define conditional? (or (word? "if") (and else? (word-at? "if" (skip-space (+ head 4))))))
      (define controls? (or conditional? else? (exists word? '("for" "while" "switch" "catch" "foreach" "using"))))
      (define expression-column (+ (or case-column depth) width))
      (define stream? (and cpp? (or (prefix? "<<") (prefix? ">>"))))
      (define col
        (cond (directive? 0)
              (star? (or comment-column (+ depth 1)))
              ((close? lead) (if (pair? stack) (vector-ref (car stack) 1) (max 0 (- depth width))))
              (label? (if csharp? depth (max 0 (- depth width))))
              (access? (max 0 (- depth width)))
              ((and brace-offset? goto-label?) (max 0 (- depth (quotient width 2))))
              ((and else? (pair? unmatched-ifs)) (car unmatched-ifs))
              ((and in-expression? stream?) (or chain-column expression-column))
              ((and in-expression? (or (eqv? lead #\?) (eqv? colon head)
                                       (prefix? "->") (and (eqv? lead #\.) (not (prefix? "...")))))
               expression-column)
              ((and (eqv? lead #\{) (not brace-offset?)) depth)
              (else (or pending case-column depth))))
      (define current (if keep? (columns (substring text i head)) col))
      (define (unbraced?)
        (or (and (eqv? end #\)) controls?)
            (and (not (memv end '(#\{ #\;))) (or (word? "else") (word? "do") (word? "try")))))
      (define (continuation?)
        (and (memv end '(#\+ #\- #\* #\/ #\% #\= #\& #\| #\^ #\? #\. #\< #\>))
             (or (null? stack) (char=? (vector-ref (car stack) 3) #\{))
             (not (and (memv end '(#\+ #\-)) (> last head) (char=? end (string-ref code (- last 1)))))
             (not (and (eqv? end #\>) (word? "template")))))
      (when seed (set! depth seed))
      (let ((k (if (and (> stop i) (char=? (string-ref text (- stop 1)) #\return)) (- stop 2) (- stop 1))))
        (set! continued-macro? (and directive? (>= k i) (char=? (string-ref text k) #\\))))
      (unless directive?
        (when (and (not inside-comment?) (eqv? lead #\x1))
          (set! comment-column (+ current 1)))
        (when (and keep? inside-comment? (not blank-line?) (positive? current))
          (set! comment-column current))
        (when last
          ;; RET inherits the column of sibling statements in the
          ;; surrounding block. TAB deliberately recomputes that column.
          (when (and keep? (not pending) (not in-expression?) (not label?) (not access?) (not case-column)
                     (not (close? lead)) (not (eqv? lead #\{))
                     (pair? stack) (char=? (vector-ref (car stack) 3) #\{))
            (set! depth current))
          ;; Match a dangling else with the nearest if in this block.
          ;; An unbraced nested statement can introduce another candidate.
          (cond ((and else? (pair? unmatched-ifs)) (set! unmatched-ifs (cdr unmatched-ifs)))
                ((not pending) (set! unmatched-ifs '())))
          (when conditional? (set! unmatched-ifs (cons current unmatched-ifs)))
          (unless stream? (set! chain-column #f))
          (track! head stop current (and (or label? controls? access? (eqv? lead #\})) current)
                  (or controls? (word? "do") (word? "try") (word? "finally")
                      (and (eq? mode 'java) (word? "class"))))
          (when (and csharp? label?) (set! case-column (+ current width)))
          ;; For a constructor or base-class list, align the remaining
          ;; entries with the first entry, not with the preceding comma.
          (when (and cpp? colon (not label?) (not access?) (not bare-label?)
                     (or (eqv? colon head) (word? "class") (word? "struct")
                         (let ((left (tail code head colon)))
                           (and left (char=? (string-ref code left) #\))))))
            (let ((first (skip-space (+ colon 1))))
              (set! member-column
                (if (> first last) expression-column
                    (+ current (columns (substring text head first)))))))
          (set! in-expression? (not (or (memv end '(#\; #\{ #\})) label? access? bare-label?)))
          (unless in-expression? (set! member-column #f) (set! ternary? #f))
          (set! pending
            (cond ((unbraced?) (+ current width))
                  ((and label? keep?) (+ current width))
                  ((and member-column (memv end '(#\, #\:))) member-column)
                  ((and (eqv? end #\:) in-expression?) expression-column)
                  ;; A hand-aligned argument line supplies the next
                  ;; column even before the comma has been typed.
                  ((and keep? (pair? stack) (not (char=? (vector-ref (car stack) 3) #\{))
                        (> head i) (not (memv end '(#\( #\[)))
                        (not (find-string (substring code head stop) "(" 0))) current)
                  ((and keep? (null? stack) (> head i) (not (close? lead)) (not (eqv? end #\;)))
                   (+ current (if (memv end '(#\) #\,)) width 0)))
                  ((and keep? in-expression? (pair? stack) (vector-ref (car stack) 5))
                   (cond (single-body? (+ current width))
                         ((and cpp? (< last-boundary stop) (not (word? "return")))
                          (if (and inside-body? (eqv? previous-end #\,)) current (or case-column depth)))
                         (else (+ (or case-column depth) width))))
                  ((continuation?) (+ (or case-column depth) width))
                  (else #f)))
          (set! previous-end end)
          (set! class-head?
            (or (and class-head? (not (memv end '(#\; #\{ #\}))))
                (and (not (memv end '(#\; #\{ #\}))) (class-key? head stop))))
          (set! single-body? (or label? (unbraced?)))))
      (values (if (and keep? inside-comment? (not star?)) (or comment-column col) col) blank-line?
              (or (and (eqv? prev #\nul) 'string) macro? (and inside-comment? (not star?)))
              (memv lead '(#\nul #\x1)))))

  ;; Reindent the text after RET, including a closer or an access label
  ;; which will now start the line. Leave literal contents untouched.
  (define (c-next-column mode prefix line suffix width)
    (define text (string-append prefix line "\n" suffix))
    (define target (+ 1 (string-length prefix) (string-length line)))
    (define indent (make-c-indenter mode text width #t))
    (define n (string-length text))
    (let loop ((i 0))
      (let* ((end (or (find-string text "\n" i) n))
             (head (let skip ((k i)) (if (and (< k end) (blank? (string-ref text k))) (skip (+ k 1)) k))))
        (let-values (((col empty? protected? literal?) (indent i head end #f)))
          (cond
            ((= i target) (and (not (eq? protected? 'string)) col))
            ((and (= i (string-length prefix)) literal? (< (+ head 1) end)
                  (string=? (substring text head (+ head 2)) "/*")
                  (not (find-string text "*/" (+ head 2))))
             (+ 3 (columns (substring text i head))))
            (else (loop (+ end 1)))))))))
