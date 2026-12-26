;; SPDX-License-Identifier: GPL-3.0-or-later
;; Reusable staging area for one editor session. Only touched slots own
;; handles. Reads outside those slots borrow from the live frame.
(library (cf edit-drafts)
  (export make-draft-store call-with-drafts draft-frame draft-read draft-write!
          draft-stage! draft-slots)
  (import (chezscheme))

  (define-record-type (store make-draft-store store?)
    (fields branch release (mutable frame) (mutable busy?))
    (protocol (lambda (new) (lambda (branch release) (new branch release (cons '#() '#()) #f)))))
  (define-record-type draft (fields store base frame (mutable slots)))
  (define (draft-read tx i)
    (or (vector-ref (car (draft-frame tx)) i) (vector-ref (car (draft-base tx)) i)))
  (define (draft-stage! tx i handle mark)
    (let* ((frame (draft-frame tx)) (old (vector-ref (car frame) i)))
      (if old ((store-release (draft-store tx)) old)
          (draft-slots-set! tx (cons i (draft-slots tx))))
      (vector-set! (car frame) i handle)
      (vector-set! (cdr frame) i mark)
      handle))
  (define (draft-write! tx i)
    (or (vector-ref (car (draft-frame tx)) i)
        (let ((base (draft-base tx)))
          (draft-stage! tx i ((store-branch (draft-store tx)) (vector-ref (car base) i))
                        (vector-ref (cdr base) i)))))

  (define (call-with-drafts store base proc)
    (when (store-busy? store) (error 'edit "Nested draft transaction"))
    (let ((count (vector-length (car base))) (capacity (vector-length (car (store-frame store)))))
      (when (> count capacity)
        (let ((n (max count (* 2 capacity))))
          (store-frame-set! store (cons (make-vector n #f) (make-vector n #f))))))
    (let* ((frame (store-frame store)) (tx (make-draft store base frame '()))
           (publish? #f) (expired? #f))
      (dynamic-wind
        (lambda ()
          (when expired? (error 'edit "Expired draft transaction"))
          (store-busy?-set! store #t))
        (lambda ()
          (let ((answer (proc tx)))
            (set! publish? #t)
            answer))
        (lambda ()
          ;; No user callbacks here. On success transfer ownership to the
          ;; live frame. On any other exit discard only the private copies.
          (set! expired? #t)
          (for-each
            (lambda (i)
              (let ((d (vector-ref (car frame) i)))
                (if publish?
                    (begin
                      ((store-release store) (vector-ref (car base) i))
                      (vector-set! (car base) i d)
                      (vector-set! (cdr base) i (vector-ref (cdr frame) i)))
                    ((store-release store) d))
                (vector-set! (car frame) i #f)
                (vector-set! (cdr frame) i #f)))
            (draft-slots tx))
          (store-busy?-set! store #f))))))
