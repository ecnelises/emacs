;; SPDX-License-Identifier: GPL-3.0-or-later
;; Unlike project patterns, regular expressions typed in a buffer use
;; Emacs quoting. In particular unescaped parentheses and | are literals.
(library (cf buffer-regexp)
  (export regexp-find regexp-hits regexp-case-override regexp-fold? regexp-extended? for-each-regexp-match)
  (import (chezscheme) (cf regexp) (only (cf runtime) buffer-value))

  (define create (foreign-procedure "cf_regexp_new" (string int) void*))
  (define destroy (foreign-procedure "cf_regexp_free" (void*) void))
  (define range (foreign-procedure "cf_regexp_range"
                  (void* u8* size_t u8* int int int int int) int))
  (define (regexp-extended?) (positive? ((foreign-procedure "cf_regexp_pcre" () int))))
  ;; A caller with explicit case flags can bypass smart case locally.
  (define regexp-case-override (make-parameter 'smart))
  (define (regexp-fold? s)
    (if (boolean? (regexp-case-override)) (regexp-case-override) (smart-fold? s)))
  (define (smart-fold? s)
    (and (buffer-value 'case-fold-search #t)
         (let loop ((i 0))
           (or (>= i (string-length s))
               (let ((c (string-ref s i)))
                 (and (not (char-upper-case? c)) (loop (+ i (if (char=? c #\\) 2 1)))))))))

  (define (translate s extended?)
    (define n (string-length s))
    (define out (open-output-string))
    (define (at i) (and (< i n) (string-ref s i)))
    (define (emit s) (display s out))
    (define (boundary what)
      (case what
        ((#\<) (if extended? "(?<![[:alnum:]])(?=[[:alnum:]])" "[[:<:]]"))
        ((#\>) (if extended? "(?<=[[:alnum:]])(?![[:alnum:]])" "[[:>:]]"))
        ((left) (if extended? "(?<!\\w)(?=\\w)" "[[:<:]]"))
        ((right) (if extended? "(?<=\\w)(?!\\w)" "[[:>:]]"))))
    (let loop ((i 0) (class? #f))
      (let ((c (at i)) (next (at (+ i 1))) (after (at (+ i 2))))
        (cond
          ((not c) (get-output-string out))
          ((and (char=? c #\\) (not next)) (error 'regexp "Trailing backslash"))
          ((and (char=? c #\\) (not class?))
           (cond
             ((and (char=? next #\_) (memv after '(#\< #\>)))
              (emit (boundary (if (char=? after #\<) 'left 'right))) (loop (+ i 3) #f))
             ((and (memv next '(#\s #\S)) after)
              (let ((set (case after
                           ((#\- #\space) "[:space:]") ((#\w) "[:alnum:]") ((#\_) "_")
                           ((#\.) "[:punct:]") ((#\() "([{") ((#\)) ")]}")
                           ((#\") "\"") ((#\\) "\\\\") (else #f))))
                (unless set (error 'regexp "Unsupported syntax class"))
                (emit (string-append (if (char=? next #\s) "[" "[^") set "]"))
                (loop (+ i 3) #f)))
             ((and (eqv? next #\() (eqv? after #\?) (eqv? (at (+ i 3)) #\:))
              (emit (if extended? "(?:" "(")) (loop (+ i 4) #f))
             ((and (eqv? next #\() (eqv? after #\?)) (error 'regexp "Invalid Emacs group"))
             (else
              (case next
                ((#\( #\) #\| #\{ #\}) (emit next))
                ((#\< #\>) (emit (boundary next)))
                ((#\x60) (emit (if extended? "\\A" "^")))
                ((#\') (emit (if extended? "\\z" "$")))
                ((#\w) (emit "[[:alnum:]]"))
                ((#\W) (emit "[^[:alnum:]]"))
                ((#\b #\B #\\ #\. #\$ #\^ #\[ #\] #\* #\+ #\? #\1 #\2 #\3 #\4 #\5 #\6 #\7 #\8 #\9)
                 (emit c) (emit next))
                (else (emit next)))
              (loop (+ i 2) #f))))
          ((and (not class?) (memv c '(#\( #\) #\| #\{ #\})))
           (emit #\\) (emit c) (loop (+ i 1) #f))
          ((and class? (eqv? c #\[) (eqv? next #\:))
           (let find ((j (+ i 2)))
             (cond ((>= j n) (error 'regexp "Unclosed character class"))
                   ((and (eqv? (at j) #\:) (eqv? (at (+ j 1)) #\]))
                    (emit (substring s i (+ j 2))) (loop (+ j 2) #t))
                   (else (find (+ j 1))))))
          (else (emit c) (loop (+ i 1) (case c ((#\[) #t) ((#\]) #f) (else class?))))))))

  (define (scan pattern s from to direction groups use . stream)
    (define ext? (regexp-extended?))
    (define cap (if (zero? direction) (min 10000 (+ 1 (- to from))) 1))
    (define results (make-bytevector (* cap groups 8)))
    (define compiled #f)
    (unless (and (<= 0 from to (string-length s))
                 (<= 1 (string-length pattern) 2048) (not (memv #\nul (string->list pattern))))
      (error 'regexp "Expected a nonempty regular expression up to 2048 characters"))
    (dynamic-wind
      (lambda ()
        (set! compiled (create (translate pattern ext?) (+ (if (regexp-fold? pattern) 1 0) (if ext? 2 0))))
        (when (zero? compiled) (error 'regexp "Invalid regular expression")))
      (lambda ()
        (define (pos i k) (bytevector-u32-native-ref results (+ (* 8 i groups) (* 4 k))))
        (let ((bytes (string->utf8 s)) (end (if (= to (string-length s)) -1 to)))
          (let loop ((at from))
            (let ((n (range compiled bytes (bytevector-length bytes) results cap groups at end direction)))
              (cond
                ((negative? n) (error 'regexp "Invalid match or regexp resource limit reached"))
                ((<= n cap) (use n pos))
                ((null? stream) (error 'regexp "Over 10000 matches. Narrow or refine the pattern"))
                (else
                 ;; Resume at the end of the last whole match, advancing
                 ;; one scalar after an empty match just like the native loop.
                 (let ((a (pos (- cap 1) 0)) (b (pos (- cap 1) 1)))
                   (use cap pos)
                   (loop (if (= a b) (+ b 1) b)))))))))
      (lambda () (destroy compiled))))

  ;; Redisplay consumes one capture in bounded batches. Commands that
  ;; construct a complete edit vector still use the strict limit below.
  (define (for-each-regexp-match pattern s group visit)
    (unless (and (fixnum? group) (<= 0 group 9)) (error 'regexp "Choose a group from 0 to 9"))
    (scan pattern s 0 (string-length s) 0 (+ group 1)
      (lambda (n pos)
        (do ((i 0 (+ i 1))) ((= i n))
          (let ((a (pos i (* group 2))))
            (unless (= a #xffffffff) (visit a (pos i (+ 1 (* group 2))))))))
      #t))
  (define (regexp-find pattern s from to backward?)
    (scan pattern s from to (if backward? -1 1) 1
      (lambda (n pos) (and (> n 0) (cons (pos 0 0) (pos 0 1))))))

  ;; A replacement string returns edits. An integer returns the positions
  ;; of that capture, useful to align a column of matching lines.
  (define (regexp-hits pattern s from to replacement)
    (define replace? (or (procedure? replacement) (string? replacement)))
    (define group (if (integer? replacement) replacement 0))
    (unless (<= 0 group 9) (error 'regexp "Choose a group from 0 to 9"))
    (scan pattern s from to 0 (if replace? 10 (+ group 1))
      (lambda (n pos)
        (let loop ((i (- n 1)) (out '()) (total 0))
          (define (bounds j) (values (pos i (* 2 j)) (pos i (+ 1 (* 2 j)))))
          (define (read-group j)
            (let-values (((a b) (bounds j))) (if (= a #xffffffff) "" (substring s a b))))
          (when (> total 67108864) (error 'regexp "Replacement text too large"))
          (if (< i 0) out
              (let-values (((a b) (bounds group)))
                (cond ((= a #xffffffff) (loop (- i 1) out total))
                      (replace?
                       (let ((text (if (procedure? replacement) (replacement read-group i)
                                       (regexp-substitute replacement read-group i))))
                         (loop (- i 1) (cons (vector a b text) out) (+ total (string-length text)))))
                      (else (loop (- i 1) (cons (vector a b) out) total)))))))))
)
