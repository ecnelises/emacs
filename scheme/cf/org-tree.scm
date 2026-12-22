;; SPDX-License-Identifier: GPL-3.0-or-later
;; Shared, pure operations on scanned Org subtrees. Keep syntax and
;; metadata edits independent of the file, buffer or agenda caller.
(library (cf org-tree)
  (export shifted-subtree org-tree-insert-at org-splice org-rewrite org-directive org-join
          org-entry-properties org-aligned-heading org-all-tags)
  (import (chezscheme) (rename (only (cf text-edits) rewrite-text) (rewrite-text org-rewrite)) (cf org-outline) (cf org-tags) (cf org-properties)
          (only (cf org-planning) org-local-tags org-planning-end org-tags-edit)
          (only (cf cells) columns) (only (cf runtime) buffer-value))

  (define (org-splice s edit)
    (string-append (substring s 0 (vector-ref edit 0)) (vector-ref edit 2)
                   (substring s (vector-ref edit 1) (string-length s))))
  (define (org-join xs sep)
    (if (null? xs) ""
        (let ((out (open-output-string)))
          (display (car xs) out)
          (for-each (lambda (s) (display sep out) (display s out)) (cdr xs))
          (get-output-string out))))
  (define (org-directive rows key)
    (define n (string-length key))
    (let loop ((i 0))
      (if (= i (vector-length rows)) #f
          (let* ((r (vector-ref rows i)) (s (trim-left (row-body r))))
            (if (and (not (row-literal? r)) (>= (string-length s) n)
                     (string-ci=? (substring s 0 n) key))
                (trim-left (trim-right (substring s n (string-length s)))) (loop (+ i 1)))))))
  (define (org-all-tags rows head)
    (define local (org-local-tags (vector-ref rows head)))
    (define inherited
      (org-inherited-tags
        (fold-left (lambda (acc i) (append acc (org-local-tags (vector-ref rows i))))
                   (org-file-tags rows) (reverse (cdr (org-parents rows head))))))
    (fold-right (lambda (s all) (if (member s all) all (cons s all))) local inherited))
  (define (org-aligned-heading row tags)
    (define s (row-body row))
    (define prior (org-local-tags row))
    (define end (if (null? prior) (string-length s)
                    (- (vector-ref (org-tags-edit row "-") 0) (row-start row))))
    (define name (trim-right (substring s 0 end)))
    (define field (string-append ":" (org-join tags ":") ":"))
    (define col (buffer-value 'org-tags-column))
    (define target (if (negative? col) (- (- col) (columns field)) col))
    (if (null? tags) name
        (string-append name (make-string (max 1 (- target (columns name))) #\space) field)))
  (define (org-entry-properties s entries)
    ;; S begins at the heading. Each iteration sees the preceding edit,
    ;; including a newly created or removed property drawer.
    (fold-left
      (lambda (text entry)
        (let* ((rows (org-scan text)) (prior (org-planning-end rows 0))
               (key (car entry)) (value (cdr entry)))
          (when (and value (exists (lambda (c) (memv c '(#\newline #\return #\nul))) (string->list value)))
            (error 'org "Expected a single-line property value"))
          (if (or value (assoc key (org-property-values rows prior)))
              (org-splice text (org-drawer-edit rows prior (lambda (names) (values key value))))
              text))) s entries))
  (define (org-tree-insert-at rows parent first?)
    (let ((end (if parent (org-end rows parent) (vector-length rows))))
      (org-pos rows
        (if first?
            (let loop ((i (if parent (+ 1 parent) 0)))
              (if (or (= i end) (positive? (row-level (vector-ref rows i)))) i (loop (+ i 1))))
            end))))

  (define (shifted-subtree rows head end delta eol history)
    (let ((out (open-output-string)))
      (do ((i head (+ i 1))) ((= i end) (get-output-string out))
        (let* ((row (vector-ref rows i)) (s (row-body row)))
          (cond ((zero? (row-level row)) (display s out))
                ((positive? delta) (display (make-string delta #\*) out) (display s out))
                (else (display (substring s (- delta) (string-length s)) out)))
          (when (and history (= (vector-ref history 0) (+ (row-start row) (string-length s))))
            (display (vector-ref history 2) out))
          (unless (equal? (row-eol row) "") (display (or eol (row-eol row)) out))
          (when (> (port-position out) 4194304) (error 'org "Subtree exceeds 4M characters"))))))
)
