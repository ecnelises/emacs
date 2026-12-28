;; SPDX-License-Identifier: GPL-3.0-or-later
;; Keep matching and candidate identity identical in both interactive hosts.
(library (cf orderless)
  (export orderless-filter orderless-exact-filter orderless-matcher path-filter display-label)
  (import (chezscheme) (cf literal))

  (define (components s)
    (let loop ((i 0) (start #f) (out '()))
      (let ((end (= i (string-length s))))
        (if (or end (char-whitespace? (string-ref s i)))
            (let ((next (if start (cons (substring s start i) out) out)))
              (if end (reverse next) (loop (+ i 1) #f next)))
            (loop (+ i 1) (or start i) out)))))

  (define (compile-word w)
    (let* ((n (string-length w)) (exclude? (and (> n 1) (char=? (string-ref w 0) #\!)))
           (match? (literal-matcher (if exclude? (substring w 1 n) w))))
      (if exclude? (lambda (s) (not (match? s))) match?)))

  ;; Input candidates are folded once per picker, outside the keystroke loop.
  (define (orderless-matcher query)
    (let ((tests (map compile-word (components (string-foldcase query)))))
      (lambda (s) (for-all (lambda (test) (test s)) tests))))

  (define (display-label s)
    (let ((label (if (> (string-length s) 260) (string-append (substring s 0 259) "…")
                     (string-copy s))))
      (do ((i 0 (+ i 1))) ((= i (string-length label)) label)
        (when (eq? 'Cc (char-general-category (string-ref label i))) (string-set! label i #\space)))))

  ;; After an exact path, prefer an exact basename, a basename prefix and a
  ;; contiguous path fragment, in that order. Fall back to an ordered
  ;; subsequence per term. Exclusions are always literal.
  (define (path-term w)
    (let ((n (string-length w)) (test (compile-word w)))
      (if (and (> n 1) (char=? (string-ref w 0) #\!))
          (lambda (s base) (and (test s) 0))
          (lambda (s base)
            (cond ((and (<= (+ base n) (string-length s))
                        (let prefix ((i 0))
                          (or (= i n) (and (char=? (string-ref w i) (string-ref s (+ base i)))
                                           (prefix (+ 1 i))))))
                   (if (= (+ base n) (string-length s)) 0 1))
                  ((test s) 2)
                  (else
                   (let loop ((i 0) (k 0))
                     (cond ((= k n) 3)
                           ((= i (string-length s)) #f)
                           (else (loop (+ i 1) (if (char=? (string-ref s i) (string-ref w k))
                                                  (+ k 1) k)))))))))))

  (define (path-query query)
    (let ((q (string-normalize-nfc (string-foldcase query))))
      (if (and (>= (string-length q) 2) (string=? (substring q 0 2) "./"))
          (substring q 2 (string-length q)) q)))

  ;; Keep surviving row indices in traversal order, independent of score.
  ;; Appending positive terms can only narrow this set. Backspacing,
  ;; normalization changes and extended exclusions can reintroduce rows.
  (define (path-filter rows)
    (define entries
      (list->vector
        (map (lambda (row)
               (let* ((s (string-normalize-nfc (string-foldcase (car row))))
                      (base (let loop ((i (string-length s)))
                              (if (or (zero? i) (char=? (string-ref s (- i 1)) #\/))
                                  i (loop (- i 1))))))
                 (vector s base (display-label (car row)) (cdr row)))) rows)))
    (define n (vector-length entries))
    (define indices (make-vector n))
    (define ranks (make-bytevector n))
    (define previous #f)
    (define survivors 0)
    (lambda (query)
      (define q (path-query query))
      (define words (components q))
      (define tests (map path-term words))
      (define narrow? (and previous (<= (string-length previous) (string-length q))
                           (string=? previous (substring q 0 (string-length previous)))))
      (define limit (if narrow? survivors n))
      (define offsets (make-vector 5 0))
      (define (score row)
        (let ((s (vector-ref row 0)) (base (vector-ref row 1)))
          (cond ((null? tests) 0)
                ((string=? s q) 0)
                (else
                 (let loop ((rest tests) (rank 0))
                   (if (null? rest) (+ rank 1)
                       (let ((k ((car rest) s base)))
                         (and k (loop (cdr rest) (max rank k))))))))))
      (set! previous #f)
      (set! survivors 0)
      (do ((i 0 (+ i 1))) ((= i limit))
        (let* ((j (if narrow? (vector-ref indices i) i))
               (rank (score (vector-ref entries j))))
          (when rank
            (vector-set! indices survivors j)
            (bytevector-u8-set! ranks survivors rank)
            (vector-set! offsets rank (+ 1 (vector-ref offsets rank)))
            (set! survivors (+ 1 survivors)))))
      (set! previous (and (not (exists (lambda (w) (char=? #\! (string-ref w 0))) words)) q))
      (let ((labels (make-vector survivors)) (targets (make-vector survivors)))
        (do ((i 1 (+ i 1))) ((= i 5))
          (vector-set! offsets i (+ (vector-ref offsets i) (vector-ref offsets (- i 1)))))
        (do ((i (- survivors 1) (- i 1))) ((negative? i))
          (let* ((row (vector-ref entries (vector-ref indices i)))
                 (rank (bytevector-u8-ref ranks i)) (j (- (vector-ref offsets rank) 1)))
            (vector-set! offsets rank j)
            (vector-set! labels j (vector-ref row 2))
            (vector-set! targets j (vector-ref row 3))))
        (values labels targets survivors))))
  (define orderless-filter
    (case-lambda
      ((rows) (orderless-filter rows car))
      ((rows search-key) (orderless-filter rows search-key 200))
      ((rows search-key limit)
       (make-filter rows
         (lambda (query)
           (let ((match? (orderless-matcher query)))
             (lambda (s) (and (match? s) 0)))) 1 search-key limit))))

  ;; Case matters for named records such as alpha/Alpha and BibTeX keys.
  ;; Prefer the exact identifier while retaining fuzzy matches below it.
  (define (orderless-exact-filter rows key)
    (define index (make-hashtable string-hash string=?))
    (define search (orderless-filter rows))
    (for-each (lambda (r) (hashtable-set! index (key (cdr r)) r)) (reverse rows))
    (lambda (query)
      (let-values (((labels targets count) (search query)))
        (let ((r (hashtable-ref index query #f)) (n (vector-length labels)))
          (when (and r (> n 0))
            (let loop ((i 0))
              (cond ((or (= i n) (eq? (vector-ref targets i) (cdr r)))
                     (let ((k (min i (- n 1))))
                       (do ((j k (- j 1))) ((zero? j))
                         (vector-set! labels j (vector-ref labels (- j 1)))
                         (vector-set! targets j (vector-ref targets (- j 1))))
                       (vector-set! labels 0 (display-label (car r)))
                       (vector-set! targets 0 (cdr r))))
                    (else (loop (+ 1 i))))))
          (values labels targets count)))))

  ;; Each row pairs a label with an opaque value. Two identical labels
  ;; can refer to different lines or buffers. Always match the full text.
  ;; For unlimited pickers, prepare display labels once per picker.
  ;; A caller may include additional searchable fields such as message
  ;; text without displaying that text in a summary row.
  (define (make-filter rows compile ranks search-key window)
    (define entries
      (list->vector
        (map (lambda (r) (cons (string-foldcase (search-key r))
                               (if window r (cons (display-label (car r)) (cdr r))))) rows)))
    (define limit (or window (vector-length entries)))
    (lambda (query)
      (define score (compile query))
      (define hits 0)
      (define buckets (make-vector ranks '()))
      (define counts (make-vector ranks 0))
      (define (add! rank e)
        (when (< (vector-ref counts rank) limit)
          (vector-set! buckets rank (cons (cdr e) (vector-ref buckets rank)))
          (vector-set! counts rank (+ 1 (vector-ref counts rank))))
        (set! hits (+ hits 1)))
      (if (string=? query "")
          (begin
            (do ((i 0 (+ i 1))) ((= i (min limit (vector-length entries))))
              (add! 0 (vector-ref entries i)))
            (set! hits (vector-length entries)))
          (vector-for-each
            (lambda (e) (let ((rank (score (car e)))) (when rank (add! rank e)))) entries))
      (let* ((n (min hits limit)) (labels (make-vector n)) (targets (make-vector n)) (i 0))
        (vector-for-each
          (lambda (bucket)
            (for-each
              (lambda (row)
                (when (< i n)
                  (vector-set! labels i (if window (display-label (car row)) (car row)))
                  (vector-set! targets i (cdr row))
                  (set! i (+ i 1))))
              (reverse bucket))) buckets)
        (values labels targets hits)))))
