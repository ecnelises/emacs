;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf motion)
  (export motion-commands word-range)
  (import (chezscheme) (cf interactive) (cf prose) (only (cf decorations) visible-target)
          (only (cf source) scheme-constituent? dune-constituent?) (only (cf arguments) current-prefix-argument)
          (only (cf runtime) mode-enabled? set-mode! set-default! runtime-ref
                word-motion-style with-variable-bindings))

  (define (symbol-part? mode c)
    (case mode
      ((scheme racket elisp lisp lisp-interaction) (scheme-constituent? c))
      ((dune) (dune-constituent? c))
      ((ocaml) (memv c '(#\_ #\')))
      ((javascript typescript java ruby perl) (memv c '(#\_ #\$)))
      (else (char=? c #\_))))

  ;; Read one small neighborhood at a time, including when a long word
  ;; spans many reads. No project index or full-buffer string is needed.
  (define (make-word-reader n mode read-range)
    (define style (word-motion-style))
    (define a 0)
    (define b 0)
    (define s "")
    (lambda (i)
      (and (<= 0 i) (< i n)
           (begin
             (unless (<= a i (- b 1))
               (set! a (max 0 (- i 512)))
               (set! b (min n (+ i 512)))
               (set! s (read-range a b)))
             (let* ((c (string-ref s (- i a))) (u (char->integer c)))
               (cond
                 ((and (memq (char-general-category c) '(Mn Mc Me))
                       (not (<= #xfe00 u #xfe0f))) 'accent)
                 ((and (eq? style 'superword)
                       (or (char-alphabetic? c) (char-numeric? c) (symbol-part? mode c))) 'word)
                 ((or (<= #x3400 u #x4dbf) (<= #x4e00 u #x9fff)
                      (<= #xf900 u #xfaff) (<= #x20000 u #x323af)) 'han)
                 ((and (eq? style 'subword) (memq (char-general-category c) '(Lu Lt))) 'upper)
                 ((and (eq? style 'subword) (char-lower-case? c)) 'lower)
                 ((and (eq? mode 'org-transpose) (memv c '(#\* #\/ #\_ #\= #\~ #\+))) 'word)
                 ((or (char-alphabetic? c) (char-numeric? c)
                      (and (char=? c #\') (memq mode '(text org markdown)))
                      (and (char=? c #\_) (eq? mode 'markdown) (not style))) 'word)
                 (else #f)))))))

  (define (word-reader ctx)
    (make-word-reader (ctx 'view 'size) (ctx 'mode) (lambda (a b) (ctx 'view 'read a b))))

  (define (edge word? n p backward?)
    ;; Test the same boundary from either side. HTTPServer breaks before
    ;; S, while URL2 stays together. Ignore combining marks in lookahead.
    (define (after i)
      (let ((kind (word? (+ i 1))))
        (if (eq? kind 'accent) (after (+ i 1)) kind)))
    (define (split? left right at)
      (cond ((or (not left) (not right)) #t)
            ((or (eq? left 'han) (eq? right 'han)) (not (eq? left right)))
            ((eq? right 'upper) (or (not (eq? left 'upper)) (eq? (after at) 'lower)))
            (else #f)))
    (let ((delta (if backward? -1 1)))
      (let loop ((i p) (kind #f) (last p))
        (if (if backward? (= i 0) (= i n)) i
            (let* ((at (if backward? (- i 1) i)) (next (word? at)))
              (cond ((eq? next 'accent) (loop (+ i delta) kind last))
                    ((and kind (if backward? (split? next kind last) (split? kind next at)))
                     (if backward? last i))
                    (else (loop (+ i delta) next at))))))))

  ;; Double-click should not jump across punctuation to an adjacent word.
  (define (word-range view mode p)
    (define n (view 'size))
    (define word? (make-word-reader n mode (lambda (a b) (view 'read a b))))
    (let start ((i p))
      (let ((kind (word? i)))
        (cond ((eq? kind 'accent) (and (> i 0) (start (- i 1))))
              (kind (cons (edge word? n (+ i 1) #t) (edge word? n i #f)))
              (else #f)))))

  (define (target ctx unit p backward?)
    (define (view . args) (apply ctx 'view args))
    (define count (ctx 'argument))
    (define reverse? (if (negative? count) (not backward?) backward?))
    (define word? (and (eq? unit 'word) (word-reader ctx)))
    (define size (view 'size))
    (let loop ((i p) (n (abs count)))
      (cond ((zero? n) i)
            ((eq? unit 'buffer) (if reverse? 0 size))
            (else
             (let ((q (if word? (edge word? size i reverse?)
                          (paragraph-target view i (ctx 'mode) reverse?))))
               (if (= q i) i (loop q (- n 1))))))))

  (define (move unit backward? extend?)
    (lambda (ctx)
      (let*-values (((p m) (ctx 'selection))
                    ((q) (target ctx unit p backward?)))
        (ctx 'apply '#() (visible-target ctx p q) (or m (and extend? p)))
        (when (and (not m) (or extend? (eq? unit 'buffer))) (ctx 'remember-mark p))
        "")))

  (define (move-symbol backward?)
    (let ((go (move 'word backward? #f)))
      (lambda (ctx)
        (with-variable-bindings '((subword-mode . #f) (superword-mode . #t)) (lambda () (go ctx))))))

  (define (kill backward?)
    (lambda (ctx)
      (let*-values (((p m) (ctx 'selection))
                    ((q) (if (and m (not (= m p))) m
                             (target ctx 'word p backward?))))
        (ctx 'kill (min p q) (max p q) (< q p))
        "Cut")))

  (define (convert-case convert kind)
    (lambda (ctx)
      (let*-values (((p m) (ctx 'selection))
                    ((region?) (if (eq? kind 'dwim) (and m (not (= m p))) kind))
                    ((q) (if region? (or m (error 'case "Set the mark with C-SPC first"))
                             (target ctx 'word p #f)))
                    ((a) (min p q)) ((b) (max p q))
                    ((s) (ctx 'view 'read a b)) ((text) (convert s))
                    ((point) (if (and region? (= a p)) a (+ a (string-length text)))))
        ;; A case mapping can change the number of Unicode scalars.
        (ctx 'apply (if (string=? s text) '#() (vector (vector a b text))) point #f)
        "")))

  (define (exchange ctx)
    (let-values (((p m) (ctx 'selection)))
      (let ((mark (or m (ctx 'saved-mark) (ctx 'yank-start))))
        (unless mark (error 'exchange "Mark is inactive"))
        (ctx 'apply '#() mark p)
        (ctx 'remember-mark p))
      "Exchanged point and mark"))

  (define (select-prose unit)
    (lambda (ctx)
      (define (view . args) (apply ctx 'view args))
      (let*-values (((p m) (ctx 'selection))
                    ((bounds) (focus-bounds view p (ctx 'mode) unit)))
        (unless bounds (error 'mark "Blank line or paragraph too large"))
        (ctx 'apply '#() (cdr bounds) (car bounds))
        "Marked")))

;; GNU M-h: point at the separator line before the paragraph (or the
  ;; buffer start) and the mark after the paragraph's final newline.
  (define (mark-paragraph ctx)
    (define (view . args) (apply ctx 'view args))
    (let*-values (((p m) (ctx 'selection))
                  ((bounds) (focus-bounds view p (ctx 'mode) 'paragraph)))
      (unless bounds (error 'mark "Blank line or paragraph too large"))
      (let* ((a (car bounds)) (b (cdr bounds)) (n (view 'size))
             (end (if (and (< b n) (equal? (view 'read b (+ b 1)) "\n")) (+ b 1) b))
             (start (if (and (>= a 2) (equal? (view 'read (- a 2) a) "\n\n")) (- a 1) a)))
        (ctx 'apply '#() start end)
        "Marked")))

  (define (mark-word ctx)
    (let*-values (((p m) (ctx 'selection))
                  ((end) (target ctx 'word (or m p) #f)))
      (ctx 'apply '#() p end)
      (ctx 'remember-mark end)
      "Marked"))

  (define (transpose ctx . org)
    (define word? (if (null? org) (word-reader ctx)
                      (make-word-reader (ctx 'view 'size) 'org-transpose (lambda (a b) (ctx 'view 'read a b)))))
    (define n (ctx 'view 'size))
    (let*-values (((p m) (ctx 'selection))
                  ((b) (edge word? n p #t))
                  ((i) (edge word? n b #f))
                  ((j) (edge word? n i #f))
                  ((c) (edge word? n j #t)))
      (unless (and (word? b) (< b i) (<= i c) (< c j)) (error 'transpose "Need a word on each side"))
      (ctx 'apply (vector (vector b i (ctx 'view 'read c j)) (vector c j (ctx 'view 'read b i)))
           j #f)
      "Transposed words"))

  (define (word-toggle name other global? doc)
    (define command (string-append (if global? "global-" "") (symbol->string name)))
    (counted-command command doc '#()
      (lambda (ctx)
        (let ((on? (cond ((current-prefix-argument) (positive? (ctx 'argument)))
                         (global? (not (cond ((assq name (runtime-ref 'defaults)) => cdr) (else #f))))
                         (else (not (mode-enabled? name))))))
          (if global?
              (begin (when on? (set-default! other #f)) (set-default! name on?))
              (set-mode! name on?))
          (format "~a ~a" command (if on? "on" "off"))))))

  (define (motion-commands)
    (list
      (word-toggle 'subword-mode 'superword-mode #f "Recognize parts of camelCase identifiers.")
      (word-toggle 'superword-mode 'subword-mode #f "Treat a complete symbol as one word.")
      (word-toggle 'subword-mode 'superword-mode #t "Use Subword mode by default.")
      (word-toggle 'superword-mode 'subword-mode #t "Use Superword mode by default.")
      (counted-command "forward-symbol" "Move to the end of a symbol." '#() (move-symbol #f))
      (counted-command "backward-symbol" "Move to the start of a symbol." '#() (move-symbol #t))
      (counted-command "backward-word" "Previous word start"
        '#("M-left" "M-b" "C-left") (move 'word #t #f))
      (counted-command "forward-word" "Next word end"
        '#("M-right" "M-f" "C-right") (move 'word #f #f))
      (counted-command "backward-paragraph" "Previous paragraph start"
        '#("M-up" "M-{" "C-up") (move 'paragraph #t #f))
      (counted-command "forward-paragraph" "Next paragraph end"
        '#("M-down" "M-}" "C-down") (move 'paragraph #f #f))
      (counted-command "select-backward-word" "Extend to previous word"
        '#("M-S-left" "C-S-left") (move 'word #t #t))
      (counted-command "select-forward-word" "Extend to next word"
        '#("M-S-right" "C-S-right") (move 'word #f #t))
      (counted-command "select-backward-paragraph" "Extend to previous paragraph"
        '#("M-S-up" "C-S-up") (move 'paragraph #t #t))
      (counted-command "select-forward-paragraph" "Extend to next paragraph"
        '#("M-S-down" "C-S-down") (move 'paragraph #f #t))
      (session-command "beginning-of-buffer" "Beginning of accessible text"
        '#("M-<" "C-home") (move 'buffer #t #f))
      (session-command "end-of-buffer" "End of accessible text"
        '#("M->" "C-end") (move 'buffer #f #f))
      (session-command "select-beginning-of-buffer" "Extend to beginning of accessible text"
        '#("C-S-home") (move 'buffer #t #t))
      (session-command "select-end-of-buffer" "Extend to end of accessible text"
        '#("C-S-end") (move 'buffer #f #t))
      (counted-command "kill-word" "Cut to end of word" '#("M-d" "C-delete") (kill #f))
      (counted-command "backward-kill-word" "Cut to start of word" '#("M-DEL" "C-DEL") (kill #t))
      (counted-command "upcase-word" "Uppercase the next word." '#("M-u") (convert-case string-upcase #f))
      (counted-command "downcase-word" "Lowercase the next word." '#("M-l") (convert-case string-downcase #f))
      (counted-command "capitalize-word" "Capitalize the next word." '#("M-c") (convert-case string-titlecase #f))
      (counted-command "upcase-dwim" "Uppercase the region or next word." '#() (convert-case string-upcase 'dwim))
      (counted-command "downcase-dwim" "Lowercase the region or next word." '#() (convert-case string-downcase 'dwim))
      (counted-command "capitalize-dwim" "Capitalize the region or next word." '#()
                       (convert-case string-titlecase 'dwim))
      (session-command "upcase-region" "Uppercase the region." '#("C-x C-u") (convert-case string-upcase #t))
      (session-command "downcase-region" "Lowercase the region." '#("C-x C-l") (convert-case string-downcase #t))
      (session-command "capitalize-region" "Capitalize the region." '#() (convert-case string-titlecase #t))
      (counted-command "mark-word" "Extend mark to word end" '#("M-@") mark-word)
      (session-command "mark-sentence" "Select the current sentence" '#("C-c , .") (select-prose 'sentence))
      (session-command "mark-paragraph" "Select the current paragraph, point at its start" '#("M-h" "C-c , a") mark-paragraph)
      (session-command "exchange-point-and-mark" "Swap selection ends" '#("C-x C-x") exchange)
      (session-command "org-transpose-words" "Transpose words including Org emphasis characters."
                       '#() (lambda (ctx) (transpose ctx 'org)))
      (session-command "transpose-words" "Swap adjacent words" '#("M-t") transpose))))
