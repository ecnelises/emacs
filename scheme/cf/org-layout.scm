;; SPDX-License-Identifier: GPL-3.0-or-later
;; Virtual Org prefixes. The editor, clipboard and disk always see source
;; offsets. Both renderers use one sparse index entry per real heading.
(library (cf org-layout)
  (export org-layout org-line-layout make-org-layout-reader
          heading-start heading-stars heading-pad body-pad hidden-stars heading-label)
  (import (chezscheme) (cf org-outline) (cf runtime))

  (define-record-type org-prefix
    (fields (immutable start heading-start) (immutable stars heading-stars)
            (immutable pad heading-pad) (immutable body body-pad)
            (immutable hide hidden-stars) (immutable label heading-label)))

  (define (org-layout rows indent? hide? number? odd-levels? step)
    ;; Counters for skipped levels start at zero. The same physical
    ;; depth can have a different logical level in an odd-only file.
    (define counters (make-vector 16 0))
    (define previous 0)
    (define entries '())
    (define (label depth)
      (when (> depth (vector-length counters))
        (set! counters (vector-append counters (make-vector depth 0))))
      (do ((i previous (+ i 1))) ((>= i depth))
        (vector-set! counters i 0))
      (set! previous depth)
      (vector-set! counters (- depth 1) (+ 1 (vector-ref counters (- depth 1))))
      (let ((out (open-output-string)))
        (do ((i 0 (+ i 1))) ((= i depth))
          (unless (zero? i) (write-char #\. out))
          (display (vector-ref counters i) out))
        (write-char #\space out)
        (get-output-string out)))
    (vector-for-each
      (lambda (row)
        (let ((stars (row-level row)))
          (when (positive? stars)
            (let* ((level (if odd-levels? (+ 1 (div stars 2)) stars))
                   (pad (if indent? (* (- stars 1) (- step 1)) 0))
                   (title (and number? (< stars (string-length (row-body row))) (label level))))
              (set! entries
                (cons (make-org-prefix (row-start row) stars pad (if indent? (+ 1 stars pad) 0)
                                   (if (or hide? indent?) (- stars 1) 0) (or title "")) entries))))))
      rows)
    (list->vector (reverse entries)))

  (define (org-line-layout index start)
    (let loop ((a 0) (b (vector-length index)))
      (if (= a b)
          (and (> a 0) (vector-ref index (- a 1)))
          (let ((mid (div (+ a b) 2)))
            (if (<= (heading-start (vector-ref index mid)) start)
                (loop (+ mid 1) b) (loop a mid))))))

  ;; Cache by document revision, narrowing and options. Moving point,
  ;; folding and scrolling never renumber a document. Bound the cache
  ;; independently of the number of files opened over a session.
  (define (make-org-layout-reader view)
    (define cache '())
    (lambda (slot)
      (let ((indent? (buffer-value 'org-startup-indented))
            (hide? (buffer-value 'org-hide-leading-stars))
            (number? (buffer-value 'org-startup-numerated)))
        (and (or indent? hide? number?)
             (let* ((step (buffer-value 'org-indent-indentation-per-level))
                    (odd? (buffer-value 'org-odd-levels-only))
                    (key (list (editor-buffer-id) (view 'stamp slot) (view 'scope)
                               indent? hide? number? odd? step)))
               (cond ((assoc key cache) => cdr)
                     (else
                      (let ((layout (guard (e (else '#()))
                                      (org-layout (org-scan (view 'visible)) indent? hide? number? odd? step))))
                        (set! cache (cons (cons key layout)
                                          (if (< (length cache) 4) cache (list-head cache 3))))
                        layout))))))))
)
