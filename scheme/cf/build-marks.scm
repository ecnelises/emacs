;; SPDX-License-Identifier: GPL-3.0-or-later
;; Immutable snapshots for the selected local build in each project.
(library (cf build-marks)
  (export index-build-marks make-build-mark-reader)
  (import (chezscheme) (cf files) (only (cf source) find-string))

  ;; Match a literal diagnostic without opening a path supplied by the
  ;; compiler. Navigation independently checks the real parent on disk.
  (define (key root name)
    (let* ((path (slash-path (if (path-absolute? name) name (path-build root name))))
           (n (string-length path)))
      (let loop ((i 0) (parts '()))
        (if (> i n) parts
            (let* ((end (or (find-string path "/" i) n))
                   (part (substring path i end)))
              (cond ((or (= i end) (string=? part ".")) (loop (+ end 1) parts))
                    ((string=? part "..") (and (pair? parts) (loop (+ end 1) (cdr parts))))
                    (else (loop (+ end 1) (cons part parts)))))))))

  ;; Positions are zero based. A red error (2) takes precedence over
  ;; an amber warning (1) on the same source line.
  (define (index-build-marks root started locations)
    (define files (make-hashtable equal-hash equal?))
    (vector-for-each
      (lambda (loc)
        ;; An unlabelled line from parallel submakes has no safe gutter.
        (when (and loc (string? (car loc)) (pair? (cdddr loc)))
          (let ((path (key root (car loc))) (row (- (cadr loc) 1)) (level (cadddr loc)))
            (when path
              (let ((rows (or (hashtable-ref files path #f)
                              (let ((h (make-eqv-hashtable))) (hashtable-set! files path h) h))))
                (hashtable-set! rows row (max level (hashtable-ref rows row 0))))))))
      locations)
    (and (positive? (hashtable-size files))
         (lambda (path) (values started (hashtable-ref files (key root path) #f)))))

  (define (make-build-mark-reader workspace view root-at jobs)
    (define previous '())
    (define cache (make-weak-eq-hashtable))
    (define (lookup i path reports)
      (guard (c (else #f))
        (let ((entry (assoc (root-at i) reports)))
          (and entry
               (let-values (((started rows) ((cdr entry) (absolute-path path))))
                 (and rows (not (time>? (file-modification-time path) started))
                      (equal? (workspace 'saved-content i) (load-source path))
                      rows))))))
    (lambda (i)
      (let ((reports (jobs 'diagnostics)))
        (unless (eq? reports previous)
          (set! previous reports)
          (hashtable-clear! cache))
        (and (pair? reports) (zero? (view 'scope i))
             (not (or (workspace 'untitled? i) (workspace 'remote? i) (workspace 'dirty? i)))
             (let* ((id (workspace 'id i)) (stamp (view 'stamp i))
                    (path (workspace 'path i)) (prior (hashtable-ref cache id #f)))
               ;; Never stat or re-read a file on each cursor movement.
               (if (and prior (= stamp (vector-ref prior 0)) (equal? path (vector-ref prior 1)))
                   (vector-ref prior 2)
                   (let ((rows (lookup i path reports)))
                     (hashtable-set! cache id (vector stamp path rows))
                     rows))))))))
