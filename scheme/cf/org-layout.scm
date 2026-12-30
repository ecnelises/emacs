;; SPDX-License-Identifier: GPL-3.0-or-later
;; Virtual Org prefixes. The editor, clipboard and disk always see source
;; offsets. Both renderers use one sparse index entry per real heading.
(library (cf org-layout)
  (export org-layout org-line-layout make-org-layout-reader org-stable-line
          heading-start heading-stars heading-pad body-pad hidden-stars heading-label)
  (import (chezscheme) (cf org-outline) (cf runtime) (cf org-planning) (cf org-properties))

  (define-record-type org-prefix
    (fields (immutable start heading-start) (immutable stars heading-stars)
            (immutable pad heading-pad) (immutable body body-pad)
            (immutable hide hidden-stars) (immutable label heading-label)))

  (define (number-options)
    (map buffer-value '(org-num-max-level org-num-skip-tags org-num-skip-commented
                        org-num-skip-footnotes org-num-skip-unnumbered org-footnote-section)))
  (define (org-layout rows indent? hide? number? odd-levels? step . settings)
    (define opts (if (pair? settings) (car settings) '(#f () #f #f #f "Footnotes")))
    (define limit (car opts))
    (define tags (cadr opts))
    (define commented? (caddr opts))
    (define footnotes (and (cadddr opts) (list-ref opts 5)))
    (define properties? (list-ref opts 4))
    (define keywords (delay (org-task-keywords rows)))
    (define skipped #f)
    (define (omit? row i)
      (let ((name (and (or commented? footnotes) (org-heading-name row (force keywords)))))
        (or (and footnotes (equal? name footnotes))
            (and commented? (or (equal? name "COMMENT") (starts? name "COMMENT ")))
            (and (pair? tags) (exists (lambda (tag) (member tag tags)) (org-local-tags row)))
            (and properties?
                 (org-entry-value rows i "UNNUMBERED" 'selective)))))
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
    (define (heading-number level row i)
      (cond ((or (not number?) (and limit (> level limit))
                 (and skipped (> level skipped))) "")
            ((omit? row i) (set! skipped level) "")
            (else (set! skipped #f) (label level))))
    (do ((i 0 (+ 1 i))) ((= i (vector-length rows)))
      (let* ((row (vector-ref rows i)) (stars (row-level row)))
        (when (positive? stars)
          (let* ((level (if odd-levels? (+ 1 (div stars 2)) stars))
                 (pad (if indent? (* (- stars 1) (- step 1)) 0))
                 (title (and number? (< stars (string-length (row-body row))) (heading-number level row i))))
            (set! entries
              (cons (make-org-prefix (row-start row) stars pad (if indent? (+ 1 stars pad) 0)
                                     (if (or hide? indent?) (- stars 1) 0) (or title "")) entries))))))
    (list->vector (reverse entries)))

  (define (org-line-layout index start)
    (let loop ((a 0) (b (vector-length index)))
      (if (= a b)
          (and (> a 0) (vector-ref index (- a 1)))
          (let ((mid (div (+ a b) 2)))
            (if (<= (heading-start (vector-ref index mid)) start)
                (loop (+ mid 1) b) (loop a mid))))))

  ;; A splice contained in one line cannot affect the outline if both
  ;; versions have the same star prefix and neither can open or close
  ;; a block/drawer. Numbering has additional dependencies (tags, task
  ;; keywords and properties), so its callers always rebuild.
  (define (org-stable-line before after)
    (define (classify text)
      (let* ((end (string-length text))
             (n (if (and (> end 0) (char=? (string-ref text (- end 1)) #\newline)) (- end 1) end))
             (body (substring text 0 (if (and (< 0 n end) (char=? (string-ref text (- n 1)) #\return)) (- n 1) n)))
             (i (skip-space body 0)))
        (and (or (= i (string-length body)) (not (memv (string-ref body i) '(#\# #\:))))
             (org-heading-depth body))))
    (let ((old (classify before)) (new (classify after)))
      (and old new (= old new))))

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
                    (options (number-options))
                    (key (list (editor-buffer-id) (view 'stamp slot) (view 'scope)
                               indent? hide? number? odd? step options)))
               (cond ((assoc key cache) => cdr)
                     (else
                      (let ((layout (guard (e (else '#()))
                                      (org-layout (org-display-scan (view 'visible)) indent? hide? number? odd? step options))))
                        (set! cache (cons (cons key layout)
                                          (if (< (length cache) 4) cache (list-head cache 3))))
                        layout))))))))
)
