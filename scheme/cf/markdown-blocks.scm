;; SPDX-License-Identifier: GPL-3.0-or-later
;; Line and marker offsets are Unicode scalars. A fence can span any
;; number of redisplay windows or editing checkpoints.
(library (cf markdown-blocks)
  (export markdown-blocks markdown-headings advance-markdown markdown-return markdown-language
          md-heading-row md-heading-start md-heading-level md-heading-title
          md-heading-end md-heading-suffix md-heading-setext?
          md-item-start md-item-end md-item-check md-item-body md-item-quote?)
  (import (chezscheme) (only (cf source) find-string code-block-language))

  (define-record-type md-heading
    (fields row start level title end suffix setext?))
  (define-record-type md-item
    (fields start end check body quote?))
  (define-record-type fence (fields char width quotes))
  (define (space? c) (memv c '(#\space #\tab)))
  (define (indent s a b)
    (if (and (< a b) (space? (string-ref s a))) (indent s (+ a 1) b) a))
  (define (trim s a b)
    (if (and (< a b) (space? (string-ref s (- b 1)))) (trim s a (- b 1)) b))
  (define (run s a b c)
    (if (and (< a b) (char=? c (string-ref s a))) (run s (+ a 1) b c) a))

  ;; Only the first language tag can select a built-in mode. Ignore
  ;; attributes and never turn an info string into a library name.
  (define (markdown-language s a b)
    (let* ((p (indent s a b))
           (class? (and (<= (+ p 2) b) (string=? (substring s p (+ p 2)) "{.")))
           (i (if class? (+ p 2) p)))
      (let token ((k i))
        (cond ((> (- k i) 32) #f)
              ((or (= k b) (space? (string-ref s k)) (and class? (char=? (string-ref s k) #\})))
               (code-block-language (substring s i k)))
              (else (token (+ k 1)))))))

  (define (list-item s i end quote-at)
    (define (at k) (and (< k end) (string-ref s k)))
    (let* ((c (at i))
           (j (cond ((memv c '(#\- #\+ #\*)) (+ i 1))
                    (else
                     (let digits ((j i))
                       (cond ((and (< j end) (char<=? #\0 (at j) #\9) (< (- j i) 9))
                              (digits (+ j 1)))
                             ((and (> j i) (memv (at j) '(#\. #\)))) (+ j 1))
                             (else #f)))))))
      (cond ((and j (space? (at j)))
             (let* ((k (indent s j end))
                    (check (and (eqv? (at k) #\[) (memv (at (+ k 1)) '(#\space #\x #\X))
                                (eqv? (at (+ k 2)) #\])
                                (or (= (+ k 3) end) (space? (at (+ k 3)))) (+ k 1))))
               (make-md-item i j check (if check (indent s (+ k 3) end) k) #f)))
            (quote-at (make-md-item quote-at (+ quote-at 1) #f i #t))
            (else #f))))

  (define (atx s a i j b)
    ;; Trailing hashes are markup only when separated from the title.
    (let* ((title (indent s j b))
           (tail (let loop ((k b))
                   (if (and (> k title) (char=? #\# (string-ref s (- k 1)))) (loop (- k 1)) k)))
           (closing (and (< tail b) (space? (string-ref s (- tail 1))) (cons tail b))))
      (make-md-heading a i (- j i) title (if closing (trim s title tail) b) closing #f)))

  (define (setext s a i b next n)
    (and (< next n)
         (let* ((u (run s next (min n (+ next 4)) #\space))
                (ch (and (< u n) (string-ref s u))))
           (and (< (- u next) 4) (memv ch '(#\= #\-))
                (let* ((j (run s u n ch)) (end (indent s j n)))
                  (and (or (= end n) (char=? (string-ref s end) #\newline)
                           (and (char=? (string-ref s end) #\return) (< (+ end 1) n)
                                (char=? (string-ref s (+ end 1)) #\newline)))
                       (make-md-heading a i (if (char=? ch #\=) 1 2) i b (cons u j) #t)))))))

  ;; STEP sees the block kind, line start, marker bounds, trimmed content
  ;; limit and parsed heading or item. Passing #f advances only fence state.
  (define (markdown-blocks s prior step)
    (define n (string-length s))
    (define (send kind a i j b data) (when step (step kind a i j b data)))
    (let loop ((a 0) (state prior))
      (if (>= a n) state
          (let* ((lf (or (find-string s "\n" a) n)) (next (+ lf 1))
                 (end (if (and (> lf a) (char=? (string-ref s (- lf 1)) #\return)) (- lf 1) lf))
                 (b (trim s a end)))
            (let container ((start a) (quotes 0) (quote-at #f))
              (let* ((i (indent s start end)) (ch (and (< i b) (string-ref s i)))
                     (shallow? (and (< (- i start) 4) (= i (run s start i #\space))))
                     (inside (and state (= quotes (fence-quotes state)) state))
                     (j (if (memv ch '(#\# #\x60 #\~)) (run s i b ch) i)) (w (- j i))
                     (block? (and shallow? (memv ch '(#\x60 #\~)) (>= w 3))))
                (cond
                  (inside
                   (if (and block? (eqv? ch (fence-char inside)) (>= w (fence-width inside)) (= j b))
                       (begin (send 'close a i j b #f) (loop next #f))
                       (begin (send 'code a start start b #f) (loop next inside))))
                  ((and shallow? (eqv? ch #\>))
                   (let ((k (+ i 1)))
                     (container (if (and (< k end) (space? (string-ref s k))) (+ k 1) k)
                                (+ quotes 1) i)))
                  ((and block? (or (eqv? ch #\~) (= j b)
                                   (let check ((k j))
                                     (or (= k b) (and (not (char=? #\x60 (string-ref s k)))
                                                      (check (+ k 1)))))))
                   (send 'open a i j b quotes)
                   (loop next (make-fence ch w quotes)))
                  ((not step) (loop next #f))
                  ((and shallow? (not quote-at) (eqv? ch #\#) (<= w 6)
                        (or (= j b) (space? (string-ref s j))))
                   (send 'heading a i j b (atx s a i j b)) (loop next #f))
                  ((and (memv ch '(#\- #\* #\_))
                        (let rule ((k i) (count 0))
                          (cond ((>= k b) (>= count 3))
                                ((char=? ch (string-ref s k)) (rule (+ k 1) (+ count 1)))
                                ((space? (string-ref s k)) (rule (+ k 1) count))
                                (else #f))))
                   (send 'rule a i j b #f) (loop next #f))
                  ((list-item s i end quote-at)
                   => (lambda (item)
                        (send 'item a (md-item-start item) (md-item-end item) b item)
                        (loop next #f)))
                  ((not ch) (loop next #f))
                  ((not shallow?) (send 'code a a a b #f) (loop next #f))
                  ((setext s a i b next n)
                   => (lambda (h)
                        (send 'heading a i i b h)
                        (loop (+ 1 (or (find-string s "\n" next) n)) #f)))
                  (else (send 'text a i j b #f) (loop next #f)))))))))

  (define (advance-markdown text base state) (markdown-blocks text state #f))
  (define (markdown-headings text)
    (let ((out '()))
      (markdown-blocks text #f
        (lambda (kind a i j b data)
          (when (eq? kind 'heading) (set! out (cons data out)))))
      (list->vector (reverse out))))

  (define (next-prefix s item)
    (let* ((i (md-item-start item)) (j (md-item-end item))
           (k (md-item-body item)) (check (md-item-check item))
           (digits (and (not (md-item-quote? item)) (> j (+ i 1)) (substring s i (- j 1))))
           (prefix (if digits
                       (let ((num (number->string (+ 1 (string->number digits)))))
                         (string-append (substring s 0 i)
                           (make-string (max 0 (- (string-length digits) (string-length num))) #\0)
                           num (substring s (- j 1) j)))
                       (substring s 0 j))))
      (string-append prefix
        (if check
            (string-append (substring s j check) " " (substring s (+ check 1) k))
            (substring s j k))
        (if (and (> k 0) (space? (string-ref s (- k 1)))) "" " "))))

  ;; Return a line-local edit or #f to use ordinary newline indentation.
  (define (markdown-return s p eol prior force?)
    (define item #f)
    (define code? prior)
    (define end (string-length s))
    (markdown-blocks s prior
      (lambda (kind a i j b data)
        (case kind
          ((open close code) (set! code? #t))
          ((item) (set! item data)))))
    (cond
      (code? (when force? (error 'markdown "Inside a code block")) #f)
      ((and item (>= p (md-item-body item)))
       (cond ((and (= (md-item-body item) end) (not force?))
              (vector (md-item-start item) end ""))
             (else (vector p (indent s p end) (string-append eol (next-prefix s item))))))
      ((and force? (= (indent s 0 end) end)) (vector end end "- "))
      (force? (vector end end (string-append eol (if item (next-prefix s item) "- "))))
      (else #f))))
