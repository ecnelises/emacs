;; SPDX-License-Identifier: GPL-3.0-or-later
;; Cache scanner state at logical line boundaries. ADVANCE takes a chunk
;; ending at a line start, its base offset, the preceding state or #f and
;; optional scanner settings. Returned state must be safe to share.
(library (cf line-context)
  (export make-line-context current-line-context make-command-context)
  (import (chezscheme))

  ;; Checkpoints address line starts in a single buffer and restriction.
  ;; On very large files thin old checkpoints instead of retaining text
  ;; or allowing unbounded growth. A same-window edit usually needs no
  ;; prefix reads at all. Unknown ancestry invalidates the whole index.
  (define (make-checkpoints view advance limit-size)
    (define stride 16384)
    (define recent (cons 0 #f))
    (define marks (make-vector 2048 recent))
    (define count 1)
    (define stamp #f)
    (define (floor-index at)
      (let loop ((lo 0) (hi count))
        (if (= (+ lo 1) hi) lo
            (let ((mid (quotient (+ lo hi) 2)))
              (if (<= (car (vector-ref marks mid)) at) (loop mid hi) (loop lo mid))))))
    (define (add! at state)
      (when (= count (vector-length marks))
        (set! stride (* stride 2))
        (set! count (quotient count 2))
        (do ((i 1 (+ i 1))) ((= i count))
          (vector-set! marks i (vector-ref marks (* i 2)))))
      (vector-set! marks count (cons at state))
      (set! count (+ count 1)))
    (lambda (version target)
      (unless (eqv? version stamp)
        (when stamp
          (let ((a (view 'change-start stamp)))
            (set! count (+ 1 (floor-index a)))
            (when (> (car recent) a) (set! recent (vector-ref marks (- count 1))))))
        (set! stamp version))
      (let* ((mark (vector-ref marks (floor-index target)))
             (best (if (<= (car mark) (car recent) target) recent mark)))
        (let loop ((a (car best)) (state (cdr best)))
          (cond ((= a target) (set! recent (cons a state)) state)
                (else
                 (let* ((last (car (vector-ref marks (- count 1))))
                        (extend? (>= target (+ last stride)))
                        (limit (min target (+ a 65536) (if extend? (+ last stride) target)))
                        (info (and (< limit target) (view 'line-at limit)))
                        (b (cond ((not info) target)
                                 ((> (vector-ref info 2) a) (vector-ref info 2))
                                 (else (vector-ref (view 'line-range (+ 1 (vector-ref info 0))) 0))))
                        (next (if (and limit-size (> (- b a) limit-size))
                                  state (advance (view 'read a b) a state))))
                   (when (and extend? (>= limit (+ last stride))) (add! b next))
                   (loop b next))))))))

  (define (make-line-context view advance . limit)
    (define buffers '())
    (lambda (id stamp scope at . settings)
      (and (positive? at)
           (let* ((key (cons* id scope settings))
                  (entry (or (assoc key buffers)
                             (cons key
                               (make-checkpoints view
                                 (lambda (text start state)
                                   (apply advance text start state settings))
                                 (if (pair? limit) (car limit) 262144))))))
             (unless (and (pair? buffers) (eq? (car buffers) entry))
               (set! buffers (cons entry (remq entry buffers)))
               (when (> (length buffers) 8) (set-cdr! (list-tail buffers 7) '())))
             ((cdr entry) stamp at)))))

  ;; A text command can request a checkpoint from the pre-edit document
  ;; without retaining a peer or copying the whole buffer. Unlike redisplay,
  ;; an edit cannot skip an unusually long line and guess at its contents.
  (define current-line-context (make-parameter #f))
  (define (make-command-context view)
    (define (step text base state advance . settings)
      (apply advance text base state settings))
    (make-line-context view step #f)))
