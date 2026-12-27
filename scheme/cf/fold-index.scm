;; SPDX-License-Identifier: GPL-3.0-or-later
;; A fold hides lines after its heading, through its last body line.
;; Record the heading's logical and visible row. Their difference is
;; the number of hidden lines before it.
(library (cf fold-index)
  (export fold-lines step-line visible-line folded-row fold-at-end fold-edge fold-containing)
  (import (chezscheme))

  (define-record-type entry (fields start end visible range))
  (define (index-lines view ranges)
    (define (row p) (vector-ref (view 'line-at p) 0))
    (define rows (make-vector (length ranges)))
    (let loop ((tail ranges) (i 0) (hidden 0))
      (unless (null? tail)
        (let* ((r (car tail)) (a (row (car r))) (b (row (cdr r))) (v (- a hidden)))
          (vector-set! rows i (make-entry a b v r))
          (loop (cdr tail) (+ i 1) (- b v)))))
    rows)

  ;; An immutable list of display ranges can be shared by several
  ;; windows. Keep neither the view nor the list spine alive. An edit or
  ;; restriction change can move rows even when scalar offsets agree.
  (define cache (make-weak-eq-hashtable))
  (define (cached ranges stamp scope)
    (let ((value (hashtable-ref cache ranges #f)))
      (and value (= stamp (vector-ref value 0)) (= scope (vector-ref value 1))
           (vector-ref value 2))))
  (define (fold-lines view ranges stamp)
    (if (null? ranges) '#()
        (let ((scope (view 'scope)))
          (or (cached ranges stamp scope)
              (let ((rows (index-lines view ranges)))
                (hashtable-set! cache ranges (vector stamp scope rows))
                rows)))))

  ;; The intervals are sorted and disjoint, so both endpoints as well
  ;; as the projected heading rows are nondecreasing.
  (define (floor-entry rows key x)
    (let loop ((lo -1) (hi (vector-length rows)))
      (if (= (+ 1 lo) hi) (and (>= lo 0) (vector-ref rows lo))
          (let ((mid (quotient (+ lo hi) 2)))
            (if (<= (key (vector-ref rows mid)) x) (loop mid hi) (loop lo mid))))))
  (define (visible-line rows row)
    (let ((e (floor-entry rows entry-start row)))
      (if e (+ (entry-visible e) (max 0 (- row (entry-end e)))) row)))
  (define (step-line rows row)
    (let ((e (floor-entry rows entry-visible (- row 1))))
      (if e (+ row (- (entry-end e) (entry-visible e))) row)))
  (define (folded-row rows row)
    (let ((e (floor-entry rows entry-start row)))
      (and e (= row (entry-start e)) (entry-range e))))
  (define (left e) (car (entry-range e)))
  (define (right e) (cdr (entry-range e)))
  (define (fold-at-end rows p)
    (let ((e (floor-entry rows left p)))
      (and e (= p (left e)) (entry-range e))))
  (define (fold-edge rows bol p)
    (let ((e (floor-entry rows right p)))
      (and e (<= bol (right e)) (entry-range e))))
  (define (fold-containing ranges stamp scope p)
    (let ((rows (and (pair? ranges) (cached ranges stamp scope))))
      (if rows
          (let ((e (floor-entry rows left (- p 1))))
            (and e (< p (right e)) (entry-range e)))
          (find (lambda (r) (< (car r) p (cdr r))) ranges)))))
