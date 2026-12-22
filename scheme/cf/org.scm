;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf org)
  (export org-commands)
  (import (chezscheme) (cf hooks) (cf interactive) (cf org-outline) (cf org-archive) (cf org-edit)
          (cf org-table) (cf org-sort) (cf org-clock) (cf org-capture) (cf org-links)
          (only (cf org-planning) org-task-edits) (cf orderless))

  (define (require-org ctx)
    (unless (eq? (ctx 'mode) 'org) (error 'org "Select an Org buffer"))
    (unless (zero? (ctx 'view 'scope)) (error 'org "Widen the Org buffer first")))

  (define (with-outline ctx action)
    (require-org ctx)
    (let*-values (((p m) (ctx 'selection))
                  ((rows) (org-scan (ctx 'view 'visible)))
                  ((i) (org-row-at rows p)))
      (action rows i p (org-parents rows i))))

  (define (heading parents)
    (if (null? parents) (error 'org "No Org heading at point") (car parents)))

  (define (digit? c) (char<=? #\0 c #\9))
  (define (digits s i)
    (if (and (< i (string-length s)) (digit? (string-ref s i))) (digits s (+ i 1)) i))

  ;; Return the state character's column. A checkbox in prose is literal.
  (define (checkbox row)
    (define s (row-body row))
    (define n (string-length s))
    (define (after-marker a)
      (let ((c (string-ref s a)))
        (cond ((memv c '(#\+ #\- #\*)) (+ a 1))
              ((or (digit? c) (char-alphabetic? c))
               (let ((b (if (digit? c) (digits s a) (+ a 1))))
                 (and (< b n) (memv (string-ref s b) '(#\. #\))) (+ b 1))))
              (else #f))))
    (and (not (row-literal? row)) (zero? (row-level row))
         (let* ((a (skip-space s 0)) (b (and (< a n) (after-marker a)))
                (c (and b (skip-space s b)))
                (d (and c (> c b)
                        (if (and (< (+ c 1) n) (char=? (string-ref s c) #\[)
                                 (char=? (string-ref s (+ c 1)) #\@))
                            (let ((e (find-string s "]" (+ c 2))))
                              (and e (< (+ e 1) (skip-space s (+ e 1))) (skip-space s (+ e 1))))
                            c))))
           (and d (<= (+ d 3) n) (char=? (string-ref s d) #\[)
                (memv (string-ref s (+ d 1)) '(#\space #\x #\X #\-))
                (char=? (string-ref s (+ d 2)) #\])
                (or (= (+ d 3) n) (> (skip-space s (+ d 3)) (+ d 3)))
                (+ d 1)))))

  (define (checked? row col) (memv (string-ref (row-body row) col) '(#\x #\X)))

  ;; Update the heading's first fraction or percentage cookie. Count
  ;; checkboxes in this section only, stopping at the next heading.
  (define (cookie row done total)
    (define s (row-body row))
    (let loop ((i 0))
      (let ((a (find-string s "[" i)))
        (and a
             (let* ((b (digits s (+ a 1)))
                    (kind (and (< b (string-length s)) (string-ref s b)))
                    (c (if (eqv? kind #\/) (digits s (+ b 1)) (+ b 1))))
               (if (and (memv kind '(#\/ #\%)) (< c (string-length s))
                        (char=? (string-ref s c) #\]))
                   (let ((text (if (eqv? kind #\/) (format "[~a/~a]" done total)
                                   (format "[~a%]" (quotient (* 100 done) total)))))
                     (and (not (equal? text (substring s a (+ c 1))))
                          (vector (+ (row-start row) a) (+ (row-start row) c 1) text)))
                   (loop (+ a 1))))))))
  (define (update-count rows head item)
    (let loop ((i (+ head 1)) (done 0) (total 0))
      (if (or (= i (vector-length rows)) (> (row-level (vector-ref rows i)) 0))
          (and (> total 0) (cookie (vector-ref rows head) done total))
          (let* ((row (vector-ref rows i)) (col (checkbox row)))
            (if col
                (let ((ok (checked? row col)))
                  (loop (+ i 1) (if (if (= i item) (not ok) ok) (+ done 1) done) (+ total 1)))
                (loop (+ i 1) done total))))))

  (define (toggle-box ctx rows i parents col p)
    (let* ((row (vector-ref rows i)) (pos (+ (row-start row) col))
           (next (if (checked? row col) " " "X"))
           (edit (vector pos (+ pos 1) next))
           (count (and (pair? parents) (update-count rows (car parents) i)))
           (delta (if count (+ (string-length (vector-ref count 2))
                               (- (vector-ref count 0) (vector-ref count 1))) 0)))
      (ctx 'apply (if count (vector count edit) (vector edit)) (+ p delta) #f)
      (if (equal? next "X") "Checked" "Unchecked")))

  (define (todo ctx rows parents p)
    (let-values (((edits message)
                  (org-task-edits rows (heading parents) (org-task-keywords rows) #f (current-date))))
      (let ((point
              (fold-left
                (lambda (point edit)
                  (let ((a (vector-ref edit 0)) (b (vector-ref edit 1))
                        (n (string-length (vector-ref edit 2))))
                    (cond ((< p a) point)
                          ((>= p b) (+ point n (- a b)))
                          (else (- point (max 0 (- p a n)))))))
                p edits)))
        (ctx 'apply (list->vector edits) point #f)
        message)))

  (define (toggle op)
    (lambda (ctx)
      (with-outline ctx
        (lambda (rows i p parents)
          (let* ((row (vector-ref rows i)) (col (checkbox row))
                 (hit (ctx 'click)))
            (cond ((and hit (not (and col (<= (abs (- hit (row-start row) col)) 1)))) "")
                  ((and (eq? op 'auto) (org-table-line? (row-body row)))
                   (org-table-edit ctx rows i p 'align))
                  ((and col (not (eq? op 'todo))) (toggle-box ctx rows i parents col p))
                  ((or (eq? op 'todo) (and (eq? op 'auto) (> (row-level row) 0)))
                   (todo ctx rows parents p))
                  (else (error 'org "Place point on a checkbox or heading"))))))))

  (define (mark-subtree ctx)
    (with-outline ctx
      (lambda (rows i p parents)
        (let ((j (heading parents)))
          (ctx 'apply '#() (org-pos rows j) (org-pos rows (org-end rows j)))
          "Org subtree"))))

  (define (archive ctx file)
    (require-org ctx)
    (let-values (((p m) (ctx 'selection)))
      (let* ((source (ctx 'view 'visible))
             (target (if (or (path-absolute? file) (starts? file "~/")) file
                         (path-build (path-parent (ctx 'path)) file))))
        (ctx 'with-output target
          (lambda (old write!)
            (let-values (((a b month next) (org-archive-plan source p (or old "") (current-date))))
              (unless (ctx 'confirm (format "Archive to ~a / ~a?" target month))
                (error 'archive "Cancelled"))
              (ctx 'apply (vector (vector a b "")) a #f (lambda () (write! next)))
              (format "Archived to ~a. Save the source to finish" month)))))))

  (define org-commands
    (case-lambda
      (() (org-commands "archive.org"))
      ((file) (org-commands file #f))
      ((file path) (org-commands file path #f))
      ((file path templates) (make-commands file path templates))))

  (define (make-commands file path templates)
    (define (nonempty? s) (and (string? s) (positive? (string-length s))))
    (unless (and (nonempty? file) (or (not path) (nonempty? path)))
      (error 'org "Expected archive and optional capture file names"))
    (editor-mode! 'org '(".org" ".org_archive") "#" 0)
    (append (org-edit-commands require-org) (org-table-commands with-outline)
      (org-sort-commands require-org) (org-clock-commands with-outline)
      (org-capture-commands require-org path templates (toggle 'auto))
      (org-link-commands require-org with-outline)
      (list
        (session-command "org-toggle-checkbox" "Toggle a list checkbox and refresh its count."
                         '#("mouse-1") (toggle 'box))
        (session-command "org-todo" "Cycle the enclosing heading through TODO, DONE and no state."
                         '#("C-c C-t" "s-T") (toggle 'todo))
        (session-command "org-mark-subtree" "Select the current heading and its children."
                         '#("C-c , m" "C-c @") mark-subtree)
        (session-command "org-archive-subtree-by-month" "Archive this subtree by year and month."
                         '#("C-c $" "C-c C-x C-s" "s-A") (lambda (ctx) (archive ctx file))))))
)
