;; SPDX-License-Identifier: GPL-3.0-or-later
;; Compute indentation from a bounded prefix, without evaluating source.
(library (cf indent)
  (export lisp-mode? mode-indent-column org-body-column python-indentation python-line-end
          for-each-source-line)
  (import (chezscheme) (only (cf source) scan-source scheme-closer find-string lisp-mode? sexp-reader-mode?)
          (only (cf syntax) c-structure)
          (only (cf cells) columns) (only (cf ocaml-indent) ocaml-column make-ocaml-indenter)
          (only (cf scheme-indent) scheme-column for-each-scheme-line)
          (only (cf scribble) scribble-column make-scribble-indenter)
          (only (cf c-indent) make-c-indenter)
          (only (cf org-outline) skip-space starts? trim-right org-list-marker))

  ;; Source buffers and Org blocks must agree about the indentation of
  ;; earlier lines, including the parts of a multi-line literal to keep.
  ;; TARGET is the first line to edit. The prefix contributes context.
  (define (for-each-source-line mode text width target previous truncated? visit)
    (if (sexp-reader-mode? mode)
        (for-each-scheme-line mode text width target
          (lambda (a head col blank? protected?) (visit a head col blank? protected? #f))
          previous)
        (let ((n (string-length text))
              (indent (case mode
                        ((ocaml) (make-ocaml-indenter text width target previous))
                        ((scribble) (make-scribble-indenter text width previous))
                        (else (make-c-indenter mode text width)))))
          (let loop ((i 0))
            (let*-values (((stop) (or (find-string text "\n" i) n))
                          ((head) (let skip ((k i))
                                    (if (and (< k stop) (memv (string-ref text k) '(#\space #\tab)))
                                        (skip (+ k 1)) k)))
                          ((col blank? protected? literal?)
                           (indent i head stop (and truncated? (zero? i) (- head i)))))
              (when (>= i target) (visit i head col blank? protected? literal?))
              (when (< stop n) (loop (+ stop 1))))))))

  (define (line-start s end)
    (let loop ((i end))
      (if (or (zero? i) (char=? (string-ref s (- i 1)) #\newline)) i (loop (- i 1)))))
  (define (previous s)
    (let loop ((end (string-length s)))
      (if (zero? end) ""
          (let* ((b (- end 1)) (a (line-start s b))
                 (text (trim-right (substring s a (if (and (> b a) (char=? #\return (string-ref s (- b 1))))
                                                       (- b 1) b)))))
            (if (string=? text "") (loop a) text)))))

  ;; Track the operator and first argument of each still-open form.
  ;; Delimiters in comments, strings and character literals are skipped.
  (define (lisp-column mode prefix)
    (define stack '())
    (define (column p) (columns (substring prefix (line-start prefix p) p)))
    (define (token kind a b)
      (let* ((bracket? (and (char? kind) (not (and (eq? mode 'lisp) (memv kind '(#\[ #\]))))))
             (open? (and bracket? (scheme-closer kind))))
        (when (pair? stack)
          (let ((frame (car stack)))
            (cond ((and bracket? (not open?)) (set! stack (cdr stack)))
                  ((not (vector-ref frame 1))
                   (vector-set! frame 1 (if (eq? kind 'atom) (substring prefix a b) "")))
                  ((not (vector-ref frame 2)) (vector-set! frame 2 a)))))
        (when open?
          (set! stack (cons (vector a #f #f) stack)))))
    (let ((issue (scan-source prefix 0 (string-length prefix) token mode)))
      (cond (issue #f)
            ((null? stack) 0)
            (else
             (let* ((top (car stack)) (open (vector-ref top 0))
                    (head (vector-ref top 1)) (arg (vector-ref top 2))
                    (offset (column open)))
               (cond ((member head '("let" "let*" "letrec" "letrec*" "lambda" "when" "unless"
                                     "while" "dolist" "dotimes" "progn" "save-excursion" "defun"
                                     "defmacro" "with-current-buffer" "with-temp-buffer"))
                      (+ offset 2))
                     ((and (eq? mode 'lisp) (string? head) (starts? head "def")) (+ offset 4))
                     ((and arg (not (equal? head ""))) (column arg))
                     (else (+ offset 1))))))))

  ;; Comments have a distinct mask. A string literal, including a
  ;; triple-quoted docstring, counts as a statement at its opening column.
  (define (code-end s a b)
    (if (and (> b a) (memv (string-ref s (- b 1)) '(#\space #\tab #\return #\x1)))
        (code-end s a (- b 1)) b))
  (define (python-line-end line)
    (let* ((s (c-structure 'python line #t)) (end (code-end s 0 (string-length s))))
      (and (> end 0) (string-ref s (- end 1)))))

  ;; A logical statement can span several physical rows. The first
  ;; row sets its indentation, the final row determines if a suite opens.
  ;; Share this rule between guessing the file style, RET and TAB.
  (define (python-lines sample visit)
    (define s (c-structure 'python sample #t))
    (define n (string-length s))
    (let loop ((a 0) (depth 0) (first #f) (head #f) (end #f))
      (if (>= a n)
          (when first (visit (substring s first head) s head end #t))
          (let* ((b (or (find-string s "\n" a) n)) (start (skip-space s a))
                 (k (code-end s start b)))
            (if (<= k start)
                (loop (+ b 1) depth first head end)
                (let scan ((i start) (d depth))
                  (cond ((< i k)
                         (scan (+ i 1) (case (string-ref s i)
                                         ((#\( #\[ #\{) (+ d 1))
                                         ((#\) #\] #\}) (max 0 (- d 1)))
                                         (else d))))
                        ((or (positive? d) (char=? (string-ref s (- k 1)) #\\))
                         (loop (+ b 1) d (or first a) (or head start) k))
                        (else
                         (visit (substring s (or first a) (or head start)) s (or head start) k #f)
                         (loop (+ b 1) 0 #f #f #f)))))))))

  (define (python-indentation sample)
    (define votes '())
    (define suite #f)
    (define (vote! before pad)
      (when (starts? pad before)
        (let* ((extra (substring pad (string-length before) (string-length pad)))
               (width (string-length extra))
               (choice (cond ((equal? extra "\t") '(8 . #t))
                             ((and (<= 1 width 16) (equal? extra (make-string width #\space)))
                              (cons width #f))
                             (else #f))))
          (when choice
            (cond ((assoc choice votes) => (lambda (row) (set-cdr! row (+ 1 (cdr row)))))
                  (else (set! votes (append votes (list (cons choice 1))))))))))
    (python-lines sample
      (lambda (pad s head end continuing?)
        (when suite (vote! suite pad))
        (set! suite (and (not continuing?) (char=? (string-ref s (- end 1)) #\:) pad))))
    ;; Prefer the first observation on ties.
    (car (fold-left (lambda (best row) (if (> (cdr row) (cdr best)) row best)) '(#f . 0) votes)))

  (define (python-column prefix line width)
    (define before "")
    (define head "")
    (define open? #f)
    (python-lines prefix
      (lambda (pad s start end continuing?)
        (set! before pad)
        (set! head (substring s start (min (+ start 16) end)))
        (set! open? (or continuing? (char=? (string-ref s (- end 1)) #\:)))))
    (let ((close? (or (exists (lambda (s) (starts? line s))
                              '(")" "]" "}" "else:" "elif " "except " "except:" "finally:"))
                      (and (not open?) (exists (lambda (s) (or (equal? head s) (starts? head (string-append s " "))))
                                              '("return" "pass" "raise" "break" "continue"))))))
      (max 0 (+ (columns before) (if open? width 0) (if close? (- width) 0)))))

  (define (org-body-column line)
    (let* ((bullet (org-list-marker line)) (i (skip-space line (or bullet 0))))
      (columns (substring line 0 i))))

  (define (mode-indent-column mode prefix line width)
    (cond ((sexp-reader-mode? mode) (scheme-column mode prefix line width))
          ((lisp-mode? mode) (lisp-column mode prefix))
          ((eq? mode 'ocaml) (ocaml-column prefix line width))
          ((eq? mode 'scribble) (scribble-column prefix line width))
          ((eq? mode 'python) (python-column prefix line width))
          ((eq? mode 'org)
           (let ((before (previous prefix)))
             (and (not (org-list-marker line))
                  (not (starts? line "|"))
                  (not (starts? line "#+"))
                  (not (starts? line ":"))
                  (org-body-column before))))
          (else #f))))
