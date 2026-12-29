;; SPDX-License-Identifier: GPL-3.0-or-later
;; Keep matching and candidate identity identical in both interactive hosts.
(library (cf orderless)
  (export orderless-filter orderless-exact-filter orderless-matcher path-filter
          path-filter-cancelled? display-label)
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

  ;; Rank contiguous hits before scattered ones. Among literal path
  ;; fragments, the start of a component beats an interior match. For
  ;; subsequences, walk back from the first end to discount any earlier
  ;; loose start. Stop after six skips, since larger gaps share a bucket.
  (define (path-term w)
    (define n (string-length w))
    (define (literal-rank s i)
      (cond ((zero? i) 3)
            ((memv (string-ref s (- i 1)) '(#\/ #\- #\_ #\. #\space)) 4)
            (else 5)))
    (define (gap-rank s end)
      (let loop ((i (- end 1)) (k (- n 1)) (gaps 0))
        (cond ((> gaps 6) 8)
              ((negative? k) (if (<= gaps 2) 6 7))
              ((char=? (string-ref s i) (string-ref w k)) (loop (- i 1) (- k 1) gaps))
              (else (loop (- i 1) k (+ gaps 1))))))
    (if (and (> n 1) (char=? (string-ref w 0) #\!))
        (let ((test (compile-word w))) (lambda (s base) (and (test s) 0)))
        (let ((literal (literal-finder w)))
          (lambda (s base)
            (cond ((and (<= (+ base n) (string-length s))
                        (let prefix ((i 0))
                          (or (= i n) (and (char=? (string-ref w i) (string-ref s (+ base i)))
                                           (prefix (+ 1 i))))))
                   (if (= (+ base n) (string-length s)) 1 2))
                  (else
                   (let loop ((i 0) (k 0) (first 0))
                     (cond ((= k n)
                            (cond ((= (- i first) n) (literal-rank s first))
                                  ;; A later contiguous match outranks a gapped first hit.
                                  ((literal s (+ first 1)) => (lambda (at) (literal-rank s at)))
                                  ((<= (- i first n) 2) 6)
                                  (else (gap-rank s i))))
                           ((> (- n k) (- (string-length s) i)) #f)
                           ((char=? (string-ref s i) (string-ref w k))
                            (loop (+ i 1) (+ k 1) (if (zero? k) i first)))
                           (else (loop (+ i 1) k first))))))))))

  (define (path-query query)
    (let ((q (string-normalize-nfc (string-foldcase query))))
      (if (and (>= (string-length q) 2) (string=? (substring q 0 2) "./"))
          (substring q 2 (string-length q)) q)))

  ;; Common source trees have many printable ASCII paths. Scan these
  ;; once for basename and case, avoiding normalization and extra copies.
  ;; Unicode case folding can change offsets, so find the basename after it.
  (define (path-entry row)
    (let* ((name (car row)) (n (string-length name)))
      (let loop ((i 0) (base 0) (upper? #f))
        (if (= i n)
            (vector (if upper? (string-foldcase name) name) base
                    (if (> n 260) (display-label name) name) (cdr row))
            (let ((c (string-ref name i)))
              (if (char<=? #\space c #\~)
                  (loop (+ i 1) (if (char=? c #\/) (+ i 1) base)
                        (or upper? (char<=? #\A c #\Z)))
                  (let* ((s (string-normalize-nfc (string-foldcase name)))
                         (start (let find ((k (string-length s)))
                                  (if (or (zero? k) (char=? (string-ref s (- k 1)) #\/))
                                      k (find (- k 1))))))
                    (vector s start (display-label name) (cdr row)))))))))

  ;; A picker owns a fixed set of paths. Its cached arrays are read-only
  ;; and never shared with the next project scan. Matching must preserve
  ;; traversal order even when a longer query changes the ranking.
  (define path-filter-cancelled? (make-parameter #f))
  (define-record-type path-result (fields query indices labels targets))
  (define (path-filter rows)
    (define entries (list->vector (map path-entry rows)))
    (define n (vector-length entries))
    (define indices (make-vector n))
    (define ranks (make-bytevector n))
    (define recent '())
    (define initial
      (delay
        (let ((labels (make-vector n)) (targets (make-vector n)))
          (do ((i 0 (+ i 1))) ((= i n) (make-path-result "" #f labels targets))
            (let ((row (vector-ref entries i)))
              (vector-set! labels i (vector-ref row 2))
              (vector-set! targets i (vector-ref row 3)))))))
    ;; Bound both the query count and total cached row count. Empty and
    ;; very selective queries must not leave an unbounded string history.
    (define (remember! result)
      (define (keep rest left space previous)
        (if (or (null? rest) (zero? left)) '()
            (let* ((labels (path-result-labels (car rest)))
                   (size (if (eq? labels previous) 0 (vector-length labels))))
              (if (> size space) '()
                  (cons (car rest) (keep (cdr rest) (- left 1) (- space size) labels))))))
      (set! recent (keep (cons result recent) 8 (* n 2) #f))
      result)
    (define (candidates q)
      (fold-left
        (lambda (best saved)
          (let* ((prior (path-result-query saved)) (length (string-length prior))
                 (ids (path-result-indices saved)))
            (if (and ids (or (not best) (< (vector-length ids) (vector-length best)))
                     (< length (string-length q)) (string=? prior (substring q 0 length)))
                ids best)))
        #f recent))
    (define (search q)
      (define words (components q))
      (define tests (map path-term words))
      ;; Extending an exclusion can reintroduce previously hidden files.
      (define narrow? (not (exists (lambda (w) (char=? #\! (string-ref w 0))) words)))
      ;; Ranks and indices describe the last computed query in traversal
      ;; order. Cache hits leave both untouched. Extending a single plain
      ;; word cannot promote a non-prefix to a basename or path prefix.
      (define k (- (string-length q) 1))
      (define prior
        (and (pair? recent) (> k 0) narrow? (pair? words) (null? (cdr words))
             (string=? q (car words))
             (string=? (substring q 0 k) (path-result-query (car recent)))
             (car recent)))
      (define last (and prior (string-ref q k)))
      (define subset (if prior (path-result-indices prior) (candidates q)))
      (define limit (if subset (vector-length subset) n))
      (define cancel? (and (>= limit 8192) (path-filter-cancelled?)))
      (define (poll i)
        (when (and cancel? (fxzero? (fxand i 8191)) (cancel?))
          ;; A partially compacted rank vector can no longer be used
          ;; to extend the previous query, even if the caller retries.
          (set! recent '())
          (error 'minibuffer "Cancelled")))
      (define buckets (if (and (pair? tests) (pair? (cdr tests))) 81 9))
      (define offsets (make-vector buckets 0))
      (define survivors 0)
      (define stable? prior)
      (define (score row old)
        (let ((s (vector-ref row 0)) (base (vector-ref row 1)))
          (cond ((and (eqv? old 2) (char=? last (string-ref s (+ base k))))
                 (if (= (+ base k 1) (string-length s)) (if (zero? base) 0 1) 2))
                ((and (eqv? old 3) (char=? last (string-ref s k)))
                 (if (= (+ k 1) (string-length s)) 0 3))
                ((or (null? tests) (string=? s q)) 0)
                ((null? (cdr tests))
                 (let ((rank ((car tests) s base))) (and rank (max rank 1))))
                (else
                 ;; Break a tie on the weakest term by the strongest.
                 ;; A shared directory should not bury a filename hit.
                 (let loop ((rest tests) (worst 0) (best 8))
                   (if (null? rest) (if (zero? worst) 1 (+ (* worst 9) best))
                       (let ((rank ((car rest) s base)))
                         (and rank (loop (cdr rest) (max worst rank)
                                         (if (zero? rank) best (min best rank)))))))))))
      (do ((i 0 (+ i 1))) ((= i limit))
        (poll i)
        ;; Read the previous score before compacting survivors in place.
        (let* ((j (if subset (vector-ref subset i) i))
               (old (and prior (bytevector-u8-ref ranks i)))
               (rank (score (vector-ref entries j) old)))
          (unless (eqv? rank old) (set! stable? #f))
          (when rank
            (vector-set! indices survivors j)
            (bytevector-u8-set! ranks survivors rank)
            (vector-set! offsets rank (+ 1 (vector-ref offsets rank)))
            (set! survivors (+ 1 survivors)))))
      (if stable?
          (remember! (make-path-result q subset (path-result-labels prior) (path-result-targets prior)))
          (let ((labels (make-vector survivors)) (targets (make-vector survivors))
                (ids (and narrow? (< survivors n) (make-vector survivors))))
            (do ((i 1 (+ i 1))) ((= i buckets))
              (vector-set! offsets i (+ (vector-ref offsets i) (vector-ref offsets (- i 1)))))
            (do ((i (- survivors 1) (- i 1))) ((negative? i))
              (poll i)
              (let* ((id (vector-ref indices i)) (row (vector-ref entries id))
                     (rank (bytevector-u8-ref ranks i)) (j (- (vector-ref offsets rank) 1)))
                (when ids (vector-set! ids i id))
                (vector-set! offsets rank j)
                (vector-set! labels j (vector-ref row 2))
                (vector-set! targets j (vector-ref row 3))))
            (remember! (make-path-result q ids labels targets)))))
    (lambda (query)
      (let* ((q (path-query query))
             (result (or (and (string=? q "") (force initial))
                         (find (lambda (r) (string=? q (path-result-query r))) recent)
                         (search q)))
             (labels (path-result-labels result)))
        (values labels (path-result-targets result) (vector-length labels)))))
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
