;; SPDX-License-Identifier: GPL-3.0-or-later
;; Character metadata for trusted Scheme commands. Coordinates in the
;; table are absolute so a restriction never hides data from an edit in a
;; different view. No text, file paths or native handles are retained here.
(library (cf text-properties)
  (export set-property! property-at properties-at property-change rebase-properties!)
  (import (chezscheme) (cf runtime))

  ;; Runs are ordered, disjoint and nonempty. Each field has a stack of
  ;; assignments, newest first. Unloading a package reveals its predecessor.
  (define-record-type run (fields start end fields))
  (define (table id stamp)
    (let ((entry (assq id (runtime-ref 'text-properties))))
      (if (and entry (= stamp (cadr entry))) (cddr entry) '#())))
  (define (store! id stamp runs)
    (let ((rest (remp (lambda (entry) (eq? id (car entry))) (runtime-ref 'text-properties))))
      (runtime-set! 'text-properties
        (if (zero? (vector-length runs)) rest (cons (cons* id stamp runs) rest)))))
  (define (build fill)
    (define out '())
    (define (emit a b fields)
      (when (and (< a b) (pair? fields))
        (if (and (pair? out) (= a (run-end (car out))) (equal? fields (run-fields (car out))))
            (set! out (cons (make-run (run-start (car out)) b fields) (cdr out)))
            (set! out (cons (make-run a b fields) out)))))
    (fill emit)
    (list->vector (reverse out)))
  (define (unload! owner)
    (define (owned? binding) (eq? (cadr binding) owner))
    (for-each
      (lambda (entry)
        (store! (car entry) (cadr entry)
          (build
            (lambda (emit)
              (vector-for-each
                (lambda (r) (emit (run-start r) (run-end r) (remp owned? (run-fields r))))
                (cddr entry))))))
      (runtime-ref 'text-properties)))

  (define (assign runs a b key value owner)
    (define (update fields)
      (let ((rest (remp (lambda (row) (and (eq? key (car row)) (eq? owner (cadr row)))) fields)))
        (if value (cons (cons* key owner value) rest) rest)))
    (build
      (lambda (emit)
        (define pos a)
        (define gap (update '()))
        (define (fill-to! end)
          (when (< pos end) (emit pos end gap) (set! pos end)))
        (vector-for-each
          (lambda (r)
            (let ((lo (run-start r)) (hi (run-end r)) (fields (run-fields r)))
              (cond ((<= hi a) (emit lo hi fields))
                    ((>= lo b) (fill-to! b) (emit lo hi fields))
                    (else
                     (emit lo a fields)
                     (fill-to! lo)
                     (set! pos (min b hi))
                     (emit (max a lo) pos (update fields))
                     (emit b hi fields)))))
          runs)
        (fill-to! b))))

  (define (check-key key)
    (unless (symbol? key) (error 'text-property "Expected a property symbol")))
  (define (position start size p)
    (unless (and (fixnum? p) (<= 0 p size)) (error 'text-property "Outside accessible text" p))
    (+ start p))
  (define (set-property! ctx from to key value)
    (check-key key)
    (let*-values (((start size) (ctx 'accessible-bounds))
                  ((a) (position start size from)) ((b) (position start size to))
                  ((id) (editor-buffer-id)) ((stamp) (ctx 'stamp)) ((owner) (current-scope)))
      (when (> a b) (error 'text-property "Reversed range"))
      (when (< a b)
        (when (and value owner) (scope-track! (lambda () (unload! owner)) 'text-properties))
        (store! id stamp (assign (table id stamp) a b key value owner)))
      value))

  ;; Find the first run ending strictly after p, or the end of the vector.
  (define (locate runs p)
    (let loop ((lo 0) (hi (vector-length runs)))
      (if (= lo hi) lo
          (let ((i (quotient (+ lo hi) 2)))
            (if (<= (run-end (vector-ref runs i)) p)
                (loop (+ i 1) hi) (loop lo i))))))
  (define (at runs p)
    (let ((i (locate runs p)))
      (if (and (< i (vector-length runs)) (<= (run-start (vector-ref runs i)) p))
          (run-fields (vector-ref runs i)) '())))
  (define (lookup fields key)
    (cond ((assq key fields) => cddr) (else #f)))
  (define (fields-at ctx p)
    (let*-values (((start size) (ctx 'accessible-bounds)) ((pos) (position start size p)))
      (if (= p size) '() (at (table (editor-buffer-id) (ctx 'stamp)) pos))))
  (define (property-at ctx p key)
    (check-key key)
    (lookup (fields-at ctx p) key))
  (define (properties-at ctx p)
    (fold-left
      (lambda (out row)
        (if (assq (car row) out) out (cons (cons (car row) (cddr row)) out)))
      '() (fields-at ctx p)))

  ;; A boundary of a different field or of an obscured layer does not
  ;; count as a change of the requested property.
  (define (property-change ctx pos key limit forward?)
    (check-key key)
    (let*-values (((start size) (ctx 'accessible-bounds))
                  ((p) (position start size pos))
                  ((stop) (position start size (or limit (if forward? size 0))))
                  ((runs) (table (editor-buffer-id) (ctx 'stamp))))
      (define (character q) (if forward? q (- q 1)))
      (define (boundary q)
        (let* ((i (locate runs (character q)))
               (r (and (< i (vector-length runs)) (vector-ref runs i))))
          (cond (forward? (and r (if (< q (run-start r)) (run-start r) (run-end r))))
                ((and r (< (run-start r) q)) (run-start r))
                ((positive? i) (run-end (vector-ref runs (- i 1))))
                (else #f))))
      (when (if forward? (> p stop) (< p stop)) (error 'text-property "Reversed limit"))
      (let ((base (lookup (at runs (character p)) key)))
        (let loop ((q (boundary p)))
          (cond ((or (not q) (if forward? (>= q stop) (<= q stop))) limit)
                ((equal? base (lookup (at runs (character q)) key)) (loop (boundary q)))
                (else (- q start)))))))

  ;; Sweep the intact parts of the actual transaction and the interval
  ;; map together. Inserted characters start without properties.
  (define (rebase-properties! id before after visit)
    (let ((runs (table id before)))
      (unless (zero? (vector-length runs))
        (store! id after
          (build
            (lambda (emit)
              (define i 0)
              (visit
                (lambda (a b to)
                  (let ((shift (- to a)))
                    (let loop ()
                      (when (< i (vector-length runs))
                        (let ((r (vector-ref runs i)))
                          (when (< (run-start r) b)
                            (emit (+ shift (max a (run-start r))) (+ shift (min b (run-end r)))
                                  (run-fields r))
                            (when (<= (run-end r) b) (set! i (+ i 1)) (loop)))))))))))))))
)
