;; SPDX-License-Identifier: GPL-3.0-or-later
;; Typed editing model: document, selection, immutable view snapshot, and
;; revision-guarded multi-edit transaction.
(library (cf model)
  (export current-model-context
          document? document-id document-name document-path document-mode
          document-dirty? document-untitled?
          current-document document-list document-find-by-name document-find-by-path
          selection? make-selection selection-point selection-mark
          selection-empty? selection-start selection-end current-selection
          view? view-document view-stamp view-revision view-size view-scope view-selection
          current-view view-read view-string view-selection-text view-line-at view-line-range
          transaction? transaction-base transaction-committed? transaction-edits
          make-transaction transaction-replace! transaction-insert! transaction-delete!
          transaction-select! transaction-commit!)
  (import (chezscheme) (only (cf recovery) content-id))

  (define current-model-context (make-parameter #f))
  (define (ctx!)
    (or (current-model-context)
        (error 'model "No active editor command context")))

  (define-record-type document
    (fields id name path mode dirty? untitled?))

  (define (slot->document c i)
    (let ((untitled? (c 'untitled? i)))
      (make-document (c 'buffer-id i)
                     (string->immutable-string (c 'buffer-name i))
                     (if untitled? "" (string->immutable-string (c 'buffer-path i)))
                     (c 'buffer-mode i)
                     (c 'dirty? i)
                     untitled?)))

  (define (current-document)
    (let ((c (ctx!))) (slot->document c (c 'slot))))

  (define (document-list)
    (let ((c (ctx!)))
      (let ((n (c 'count)))
        (let loop ((i 0) (out '()))
          (if (= i n)
              (reverse out)
              (loop (+ i 1)
                    (if (c 'auxiliary i) out (cons (slot->document c i) out))))))))

  (define (document-find-by-name name)
    (find (lambda (d) (equal? name (document-name d))) (document-list)))

  (define (document-find-by-path path)
    (find (lambda (d) (equal? path (document-path d))) (document-list)))

  (define-record-type selection
    (fields point mark))

  (define (current-selection)
    (let-values (((p m) ((ctx!) 'selection)))
      (make-selection p m)))

  (define (selection-empty? s)
    (unless (selection? s) (error 'selection "Expected a selection"))
    (or (not (selection-mark s)) (= (selection-point s) (selection-mark s))))

  (define (selection-start s)
    (unless (selection? s) (error 'selection "Expected a selection"))
    (min (selection-point s) (or (selection-mark s) (selection-point s))))

  (define (selection-end s)
    (unless (selection? s) (error 'selection "Expected a selection"))
    (max (selection-point s) (or (selection-mark s) (selection-point s))))

  (define-record-type view
    (fields document stamp lazy-revision size scope selection reader key))

  (define (current-view)
    (let* ((c (ctx!)) (doc (slot->document c (c 'slot))))
      (let-values (((reader key) (c 'snapshot))
                   ((p m) (c 'selection)))
        (make-view doc (c 'stamp) (delay (string->immutable-string (content-id (reader 'visible))))
                   (c 'view 'size) (c 'view 'scope) (make-selection p m) reader key))))

  (define (view-revision v)
    (unless (view? v) (error 'view "Expected a view"))
    (force (view-lazy-revision v)))

  (define (view-read v from to)
    (unless (view? v) (error 'view "Expected a view"))
    (unless (and (fixnum? from) (fixnum? to) (<= 0 from to (view-size v)))
      (error 'view "Invalid range" from to))
    ((view-reader v) 'read from to))

  (define (view-string v)
    (unless (view? v) (error 'view "Expected a view"))
    ((view-reader v) 'visible))

  (define (view-selection-text v)
    (unless (view? v) (error 'view "Expected a view"))
    (let ((sel (view-selection v)))
      (if (selection-empty? sel) ""
          (view-read v (selection-start sel) (selection-end sel)))))

  (define (view-line-at v offset)
    (unless (view? v) (error 'view "Expected a view"))
    (unless (and (fixnum? offset) (<= 0 offset (view-size v)))
      (error 'view "Invalid offset" offset))
    ((view-reader v) 'line-at offset))

  (define (view-line-range v line)
    (unless (view? v) (error 'view "Expected a view"))
    (unless (and (fixnum? line) (>= line 0))
      (error 'view "Invalid line number" line))
    ((view-reader v) 'line-range line))

  (define-record-type (transaction new-transaction transaction?)
    (fields base (mutable changes) (mutable next-point) (mutable next-mark)
            (mutable has-selection?) (mutable state)))

  (define (make-transaction v)
    (unless (view? v) (error 'transaction "Expected a view"))
    (new-transaction v '() #f #f #f 'open))

  (define (transaction-committed? tx) (eq? 'committed (transaction-state tx)))

  ;; A caller can inspect or annotate its own copy of the plan. Text
  ;; is already immutable and can be shared, unlike the list and vectors.
  (define (transaction-edits tx) (map vector-copy (transaction-changes tx)))

  (define (check-open-tx! tx)
    (unless (transaction? tx) (error 'transaction "Expected a transaction"))
    (case (transaction-state tx)
      ((open) (void))
      ((committed) (error 'transaction "Transaction already committed"))
      (else (error 'transaction "Transaction already submitted"))))

  (define (transaction-replace! tx from to text)
    (check-open-tx! tx)
    (let ((size (view-size (transaction-base tx))))
      (unless (and (fixnum? from) (fixnum? to) (<= 0 from to size))
        (error 'transaction "Invalid edit range" from to))
      (unless (and (string? text)
                   (let loop ((i 0))
                     (or (= i (string-length text))
                         (and (not (char=? (string-ref text i) #\nul)) (loop (+ i 1))))))
        (error 'transaction "Expected text without NUL bytes"))
      (for-each
        (lambda (e)
          (let ((a (vector-ref e 0)) (b (vector-ref e 1)))
            (when (or (and (< from b) (< a to))
                      (and (= from to) (= a b) (= from a)))
              (error 'transaction "Overlapping edit" from to a b))))
        (transaction-changes tx))
      (transaction-changes-set! tx
        (cons (vector from to (string->immutable-string text))
              (transaction-changes tx)))
      tx))

  (define (transaction-insert! tx at text)
    (transaction-replace! tx at at text))

  (define (transaction-delete! tx from to)
    (transaction-replace! tx from to ""))

  (define (transaction-select! tx point . mark)
    (check-open-tx! tx)
    (unless (and (fixnum? point) (>= point 0))
      (error 'transaction "Expected a non-negative point"))
    (let ((m (and (pair? mark) (car mark))))
      (when (and m (not (and (fixnum? m) (>= m 0))))
        (error 'transaction "Expected a non-negative mark or #f"))
      (transaction-next-point-set! tx point)
      (transaction-next-mark-set! tx m)
      (transaction-has-selection?-set! tx #t)
      tx))

  (define (transaction-commit! tx)
    ;; At a shared boundary the empty interval precedes the interval
    ;; consuming text there, regardless of registration order.
    (define (before? x y)
      (let ((a (vector-ref x 0)) (b (vector-ref y 0)))
        (or (< a b) (and (= a b) (< (vector-ref x 1) (vector-ref y 1))))))
    (check-open-tx! tx)
    (let* ((v (transaction-base tx))
           (c (ctx!)))
      (unless (and (c 'owns-snapshot? (view-key v) (document-id (view-document v)))
                   (= (c 'stamp) (view-stamp v))
                   (= (c 'view 'scope) (view-scope v)))
        (error 'transaction "Stale view: command, document or restriction changed"))
      (let* ((sorted (list-sort before? (transaction-changes tx)))
             (new-size (fold-left
                         (lambda (acc e)
                           (+ acc (- (string-length (vector-ref e 2))
                                     (- (vector-ref e 1) (vector-ref e 0)))))
                         (view-size v) sorted))
             (clamp (lambda (p) (max 0 (min new-size p))))
             (pt (if (transaction-has-selection? tx)
                     (clamp (transaction-next-point tx))
                     (clamp (selection-point (view-selection v)))))
             (mk (and (transaction-has-selection? tx)
                      (transaction-next-mark tx)
                      (clamp (transaction-next-mark tx)))))
        ;; Each command can submit only once, even when apply raises.
        (transaction-state-set! tx 'submitted)
        (c 'apply (list->vector sorted) pt mk)
        (transaction-state-set! tx 'committed)
        (length sorted)))))
