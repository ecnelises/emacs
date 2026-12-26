;; SPDX-License-Identifier: GPL-3.0-or-later
;; Choose source text without invoking a reader or evaluating any of it.
(library (cf inferior-input)
  (export interaction-range interaction-bytes load-interaction)
  (import (chezscheme) (only (cf syntax) c-structure) (only (cf ocaml) ocaml-lex ocaml-word?)
          (only (cf structural) scheme-form-range check-interaction))

  (define (space? c) (or (char-whitespace? c) (eqv? c #\x1)))
  (define (ocaml-range text p last?)
    ;; Honor explicit phrase terminators outside literals and blocks.
    ;; In .ml files they are normally omitted. Start a phrase at the
    ;; next declaration at the same margin, keeping "and" groups intact.
    (define s (c-structure 'ocaml text #t))
    (define n (string-length s))
    (define start #f)
    (define margin 0)
    (define previous #f)
    (define selected #f)
    (define (finish end)
      (when (and start (not selected))
        (let ((r (cons start end)))
          (cond ((and last? (<= end p)) (set! previous r))
                ((and (not last?) (<= p end)) (set! selected r))
                ((not last?) (set! previous r)))))
      (set! start #f))
    (let loop ((i 0) (bol 0) (first? #t) (depth 0) (end 0))
      (cond
        ((or selected (= i n))
         (finish end)
         (or selected previous (error 'repl "No complete OCaml phrase")))
        ((eqv? (string-ref s i) #\newline) (loop (+ i 1) (+ i 1) #t depth end))
        ((space? (string-ref s i)) (loop (+ i 1) bol first? depth end))
        ((and (zero? depth) (eqv? #\; (string-ref s i)) (< (+ i 1) n)
              (eqv? #\; (string-ref s (+ i 1))))
         (finish (+ i 2))
         (loop (+ i 2) bol #f depth (+ i 2)))
        (else
         (let* ((c (string-ref s i))
                (word? (ocaml-word? c))
                (j (if word?
                       (let scan ((k (+ i 1)))
                         (if (and (< k n) (ocaml-word? (string-ref s k))) (scan (+ k 1)) k))
                       (+ i 1)))
                (word (and word? (substring s i j))))
           (when (and start (zero? depth) first? (<= (- i bol) margin)
                      (or (eqv? c #\#)
                          (member word '("let" "module" "open" "include" "exception"
                                         "type" "external" "class" "val"))))
             (finish end))
           (unless start (set! start i) (set! margin (- i bol)))
           (loop j bol #f
             (cond ((or (memv c '(#\( #\[ #\{)) (member word '("struct" "sig" "object" "begin" "do")))
                    (+ depth 1))
                   ((or (memv c '(#\) #\] #\})) (member word '("end" "done")))
                    (max 0 (- depth 1)))
                   (else depth))
             j))))))

  (define (interaction-range mode text p last?)
    (if (eq? mode 'ocaml) (ocaml-range text p last?)
        (scheme-form-range mode text p last?)))

  ;; Only a quoted file name crosses into the interpreter. Scheme,
  ;; Racket and OCaml share backslash and quote escapes but differ in
  ;; their escapes for non-ASCII characters. Preserve Unicode verbatim.
  (define (load-interaction mode path)
    (define out (open-output-string))
    (write-char #\" out)
    (string-for-each
      (lambda (c)
        (when (eq? (char-general-category c) 'Cc)
          (error 'repl "File name contains a control character"))
        (when (memv c '(#\\ #\")) (write-char #\\ out))
        (write-char c out))
      path)
    (write-char #\" out)
    (let ((s (get-output-string out)))
      (case mode
        ((scheme) (string-append "(load " s ")"))
        ((racket) (string-append "(require racket/enter)\n(enter! (file " s "))"))
        ((ocaml) (string-append "#use " s ";;"))
        (else (error 'repl "Unknown interpreter" mode)))))

  (define (ocaml-suffix text)
    (define issue (ocaml-lex text (lambda (a b k) (void)) #f #f #f))
    (when issue (error 'repl (cdr issue)))
    (let ((s (c-structure 'ocaml text #t)))
      (let trim ((end (string-length s)))
        (cond ((zero? end) (error 'repl "No OCaml phrase"))
              ((space? (string-ref s (- end 1))) (trim (- end 1)))
              ((and (>= end 2) (string=? ";;" (substring s (- end 2) end))) "")
              (else ";;")))))

  ;; A PTY consumes Return as a key. Sending both bytes of CRLF inserts
  ;; blank lines, including inside literal strings. Never turn control
  ;; characters from a buffer into interrupts, escape sequences or EOF.
  (define (interaction-bytes mode text)
    (define n (string-length text))
    (define out (open-output-string))
    (unless (<= 1 n 262144) (error 'repl "Choose 1 to 262144 characters"))
    (let loop ((i 0))
      (when (< i n)
        (let ((c (string-ref text i)) (next (+ i 1)))
          (cond ((eqv? c #\return)
                 (write-char #\return out)
                 (loop (if (and (< next n) (eqv? (string-ref text next) #\newline)) (+ next 1) next)))
                ((eqv? c #\newline) (write-char #\return out) (loop next))
                ((and (eq? (char-general-category c) 'Cc) (not (eqv? c #\tab)))
                 (error 'repl "Source contains a terminal control character"))
                (else (write-char c out) (loop next))))))
    (let* ((suffix (if (eq? mode 'ocaml) (ocaml-suffix text)
                       (begin (check-interaction mode text) "")))
           (s (get-output-string out))
           (end (let trim ((i (string-length s)))
                  (if (and (> i 0) (eqv? #\return (string-ref s (- i 1)))) (trim (- i 1)) i)))
           (bytes (string->utf8 (string-append (substring s 0 end) suffix "\r"))))
      ;; Stay below the canonical input line limit. A truncated line
      ;; can silently change a program, even if writing to the PTY works.
      (let loop ((i 0) (start 0))
        (cond ((= i (bytevector-length bytes)) bytes)
              ((>= (- i start) 4096) (error 'repl "Line too long for a terminal. Run the saved file"))
              ((= 13 (bytevector-u8-ref bytes i)) (loop (+ i 1) (+ i 1)))
              (else (loop (+ i 1) start)))))))
