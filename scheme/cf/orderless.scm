;; SPDX-License-Identifier: GPL-3.0-or-later
;; Keep matching and candidate identity identical in both interactive hosts.
(library (cf orderless)
  (export orderless-filter orderless-exact-filter orderless-matcher path-filter display-label)
  (import (chezscheme) (cf daily))

  (define (components s)
    (let loop ((i 0) (start #f) (out '()))
      (let ((end (= i (string-length s))))
        (if (or end (char-whitespace? (string-ref s i)))
            (let ((next (if start (cons (substring s start i) out) out)))
              (if end (reverse next) (loop (+ i 1) #f next)))
            (loop (+ i 1) (or start i) out)))))

  (define (compile-word w)
    (let* ((n (string-length w)) (exclude? (and (> n 1) (char=? (string-ref w 0) #\!)))
           (scan (literal-scanner (if exclude? (substring w 1 n) w))))
      (lambda (s)
        (call/cc
          (lambda (return)
            (scan s 0 (string-length s) (lambda (a b) (return (not exclude?))))
            exclude?)))))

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
                        (string=? w (substring s base (+ base n))))
                   (if (= (+ base n) (string-length s)) 0 1))
                  ((test s) 2)
                  (else
                   (let loop ((i 0) (k 0))
                     (cond ((= k n) 3)
                           ((= i (string-length s)) #f)
                           (else (loop (+ i 1) (if (char=? (string-ref s i) (string-ref w k))
                                                  (+ k 1) k)))))))))))

  (define (path-rank query)
    ;; Accept a pasted ./path and keep an exact relative path ahead of
    ;; hundreds of other matches with the same basename.
    (let* ((q (string-normalize-nfc (string-foldcase query)))
           (q (if (and (>= (string-length q) 2) (string=? (substring q 0 2) "./"))
                  (substring q 2 (string-length q)) q))
           (tests (map path-term (components q))))
      (lambda (s)
        (let ((base (let loop ((i (string-length s)))
                      (if (or (zero? i) (char=? (string-ref s (- i 1)) #\/))
                          i (loop (- i 1))))))
          (if (string=? s q) 0
              (let loop ((rest tests) (rank 0))
                (if (null? rest) (+ rank 1)
                    (let ((k ((car rest) s base)))
                      (and k (loop (cdr rest) (max rank k)))))))))))

  (define (path-filter rows)
    ;; Project traversal is already bounded. Let the user scroll to every
    ;; matching path, including the last of many identical basenames.
    (make-filter rows path-rank 5 (lambda (row) (string-normalize-nfc (car row))) #f))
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
