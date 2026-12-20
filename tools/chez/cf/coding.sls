;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf coding)
  (export coding-commands)
  (import (chezscheme) (cf daily) (cf editor) (cf peer) (cf hooks))

  (define (insert! v a b s)
    (editor-request v 'submit (vector (vector a b s)))
    (vector (+ a (string-length s)) '#() 0))

  (define (space? c) (memv c '(#\space #\tab)))
  (define (unit) (max 1 (mode-indent (current-edit-mode))))

  ;; Find leading whitespace in bounded reads, including on long lines.
  (define (leading v a b)
    (let loop ((i a))
      (let* ((end (min b (+ i 256))) (s (editor-query v 'read i end)))
        (let scan ((j 0))
          (cond ((= (+ i j) b) b)
                ((= (+ i j) end) (loop end))
                ((space? (string-ref s j)) (scan (+ j 1)))
                (else (+ i j)))))))

  (define (newline-indent v p m)
    (let*-values (((a) (min p (or m p))) ((b) (max p (or m p)))
                  ((row n start end) (buffer-line-at v a))
                  ((head) (leading v start a))
                  ((prev) (and (> a head) (string-ref (editor-query v 'read (- a 1) a) 0)))
                  ((name) (mode-name (current-edit-mode)))
                  ((change)
                   (cond ((not prev) 0)
                         ((eq? name 'scheme) (scheme-depth v head a))
                         ((memv prev '(#\( #\[ #\{)) 1)
                         ((and (eq? name 'python) (char=? prev #\:)) 1)
                         (else 0)))
                  ((edge) (if (< (+ row 1) n) end start))
                  ((eol) (if (and (>= edge 2)
                                  (equal? (editor-query v 'read (- edge 2) edge) "\r\n"))
                             "\r\n" "\n")))
      (let ((keep (max start (+ head (* (min 0 change) (unit))))))
        (insert! v a b (string-append eol (editor-query v 'read start keep)
                                     (make-string (if (> change 0) (unit) 0) #\space))))))

  ;; Compute every edit against the original line table. Map both ends
  ;; of a reversed selection and exclude a final line ending at column 0.
  (define (shift v p m right?)
    (let*-values (((lo) (min p (or m p))) ((hi) (max p (or m p)))
                  ((first n a b) (buffer-line-at v lo))
                  ((last rows x y) (buffer-line-at v (max lo (- hi 1))))
                  ((width) (unit)) ((padding) (make-string width #\space)))
      (let loop ((line first) (edits '()))
        (if (> line last)
            (let ()
              (define (adjust z)
                (fold-left
                  (lambda (pos edit)
                    (let ((a (vector-ref edit 0)) (b (vector-ref edit 1)))
                      (cond ((< pos a) pos)
                            ((and m (= pos lo a)) pos)
                            (else (+ a (string-length (vector-ref edit 2)) (max 0 (- pos b)))))))
                  z edits))
              (if (null? edits) (editor-request v 'submit)
                  (editor-request v 'submit (list->vector (reverse edits))))
              (vector (adjust p) (if m (adjust m) '#()) 0))
            (let*-values (((start end) (buffer-line-range v line))
                          ((s) (editor-query v 'read start (min end (+ start width))))
                          ((strip)
                           (let scan ((i 0))
                             (cond ((= i (string-length s)) i)
                                   ((char=? #\space (string-ref s i)) (scan (+ i 1)))
                                   ((and (zero? i) (char=? #\tab (string-ref s 0))) 1)
                                   (else i)))))
              (loop (+ line 1)
                    (cond (right? (cons (vector start start padding) edits))
                          ((zero? strip) edits)
                          (else (cons (vector start (+ start strip) "") edits)))))))))

  (define (tab v p m)
    (if (and m (not (= m p)))
        (shift v p m #t)
        (let-values (((row n a b) (buffer-line-at v p)))
          (insert! v p p (make-string (- (unit) (modulo (- p a) (unit))) #\space)))))

  ;; Lex delimiters without invoking the Scheme reader. An explicit
  ;; structural command scans the accessible prefix, RET only one line.
  (define (scan v from n visit)
    (define page "") (define start 0)
    (define (at i)
      (if (>= i n) #f
          (begin
            (unless (and (<= start i) (< i (+ start (string-length page))))
              (set! start i)
              (set! page (editor-query v 'read i (min n (+ i 8192)))))
            (string-ref page (- i start)))))
    (let loop ((i from) (quote-end #f) (depth 0))
      (let ((c (at i)) (j (+ i 1)))
        (cond
          ((not c) #t)
          ((positive? depth)
           (cond ((and (eqv? c #\#) (eqv? (at j) #\|)) (loop (+ j 1) #f (+ depth 1)))
                 ((and (eqv? c #\|) (eqv? (at j) #\#)) (loop (+ j 1) #f (- depth 1)))
                 (else (loop j #f depth))))
          (quote-end
           (cond ((eqv? c quote-end) (loop j #f 0))
                 ((and (eqv? c #\\) (not (eqv? quote-end #\newline)))
                  (loop (+ j 1) quote-end 0))
                 (else (loop j quote-end 0))))
          ((eqv? c #\;) (loop j #\newline 0))
          ((memv c '(#\" #\|)) (loop j c 0))
          ((and (eqv? c #\#) (eqv? (at j) #\|)) (loop (+ j 1) #f 1))
          ((and (eqv? c #\#) (eqv? (at j) #\\)) (loop (+ j 2) #f 0))
          ((and (eqv? c #\#) (eqv? (at j) #\;))
           #f)
          (else
           (when (memv c '(#\( #\[ #\) #\])) (visit i c))
           (loop j #f 0))))))

  (define (opening? c) (memv c '(#\( #\[)))

  (define (scheme-depth v start end)
    (let ((depth 0))
      (if (scan v start end
                (lambda (i c) (set! depth (+ depth (if (opening? c) 1 -1)))))
          depth 0)))

  (define (enclosing v p m expand?)
    (define lo (min p (or m p))) (define hi (max p (or m p)))
    (define stack '())
    (unless (eq? (mode-name (current-edit-mode)) 'scheme)
      (error 'form "Requires Scheme mode"))
    (call/cc
      (lambda (found)
        (unless
          (scan v 0 (peer-size v)
            (lambda (i c)
              (if (opening? c)
                  (set! stack (cons (cons c i) stack))
                  (begin
                    (unless (and (pair? stack) (eqv? (caar stack) (if (eqv? c #\)) #\( #\[)))
                      (error 'form "Mismatched Scheme delimiter" i))
                    (let ((a (cdar stack)) (b (+ i 1)))
                      (when (and (<= a lo hi b)
                                 (not (and expand? (= a lo) (= b hi))))
                        (found a b)))
                    (set! stack (cdr stack))))))
          (error 'form "Datum comments require the Scheme reader"))
        (error 'form "No enclosing complete Scheme form"))))

  (define (select-form v p m)
    (let-values (((a b) (enclosing v p m #t)))
      (editor-request v 'submit)
      (vector b a 0)))

  ;; Keep the body as a rope slice. A pair of boundary edits shares one
  ;; transaction, even when the region spans thousands of lines.
  (define (wrap-form v p m)
    (let ((a (min p (or m p))) (b (max p (or m p))))
      (if (= a b)
          (begin
            (editor-request v 'submit (vector (vector a a "()")))
            (vector (+ a 1) '#() 0))
          (begin
            (editor-request v 'submit (vector (vector a a "(") (vector b b ")")))
            (vector (+ b 2) a 0)))))

  (define (splice-form v p m)
    (let-values (((a b) (enclosing v p m #f)))
      (editor-request v 'submit
                      (vector (vector a (+ a 1) "") (vector (- b 1) b "")))
      (vector (- b 2) (if (= (+ a 2) b) '#() a) 0)))

  (define (coding-commands prefix)
    (define (entry name doc keys fn)
      (command name doc keys '#()
        (lambda (views args)
          (let ((v (vector-ref views 0)))
            (fn v (peer-cursor v) (vector-ref args 0))))))
    (list
      (entry "newline-indent" "Newline with leading indentation." '#() newline-indent)
      (entry "indent-tab" "Indent to the next stop or shift selected lines." '#() tab)
      (entry "shift-right" "Indent lines." (vector (string-append prefix " >"))
             (lambda (v p m) (shift v p m #t)))
      (entry "shift-left" "Unindent lines." (vector (string-append prefix " <"))
             (lambda (v p m) (shift v p m #f)))
      (entry "wrap-form" "Wrap the region or insert a pair of parentheses."
             (vector (string-append prefix " w")) wrap-form)
      (entry "splice-form" "Remove the enclosing Scheme delimiters."
             (vector (string-append prefix " S")) splice-form)
      (entry "select-form" "Select or expand an enclosing Scheme form."
             (vector (string-append prefix " e") "s-e") select-form))))
