;; SPDX-License-Identifier: GPL-3.0-or-later
;; A structural command submits one transaction. Selection ends are scalar
;; offsets, including for a backwards region or an unterminated last line.
(library (cf org-edit)
  (export org-edit-commands)
  (import (chezscheme) (cf org-outline) (cf org-planning) (cf org-properties)
          (cf interactive) (cf orderless))

  (define (priority-edit ctx row)
    (define s (row-body row))
    (define n (string-length s))
    (define prefix (if (org-task-state (org-title row))
                       (+ 4 (skip-space s (row-level row))) (row-level row)))
    (define a (skip-space s prefix))
    (define rest (substring s a n))
    (define present? (org-priority? rest))
    (define b (if present? (skip-space s (+ a 4)) a))
    (define (edit from to text)
      (vector (+ (row-start row) from) (+ (row-start row) to) text))
    (when (and (starts? rest "[#")
               (or (not present?) (starts? (substring s b n) "[#")))
      (error 'org "Malformed or duplicate Org priority"))
    (let ((input (string-upcase (trim-right (trim-left (ctx 'prompt "Priority A/B/C, - clears: "))))))
      (cond ((equal? input "-") (edit (if (and present? (= b n)) prefix a) b ""))
            ((not (member input '("A" "B" "C"))) (error 'org "Choose A, B, C or -"))
            (present? (edit (+ a 2) (+ a 3) input))
            (else (edit a a (string-append (if (= prefix a) " " "") "[#" input "]"
                                             (if (= n a) "" " ")))))))

  (define (apply-metadata ctx p m edit message before-title?)
    (define a (vector-ref edit 0))
    (define b (vector-ref edit 1))
    (define text (vector-ref edit 2))
    (define (map-point x)
      (cond ((or (not x) (< x a)) x)
            ((and (= x a) (not (and before-title? (= a b)))) x)
            ((>= x b) (+ x (- a b) (string-length text)))
            (else (min x (+ a (string-length text))))))
    (if (string=? text (ctx 'view 'read a b)) "Org unchanged"
        (begin
          (ctx 'apply (vector edit) (map-point p) (map-point m))
          message)))

  (define (metadata ctx rows head p m key)
    (define tags? (equal? key "tags"))
    (define input
      (trim-right (trim-left
        (ctx 'prompt (if tags? "Tags (a:b, - clears): "
                         (string-append key " YYYY-MM-DD, today, +/-N [HH:MM] [+1w], - clears: "))))))
    (define edit
      (if tags? (org-tags-edit (vector-ref rows head) input)
          (org-plan-edit rows head key input (current-date))))
    (apply-metadata ctx p m edit (if tags? "Tags updated" (string-append key " updated")) #f))

  ;; For adjacent subtrees A B -> B A, keep the document's final newline
  ;; convention. If B ends at an unterminated EOF, transfer A's separator
  ;; to the join. Internal EOLs of each subtree stay intact.
  (define (transpose left right)
    (define n (string-length left))
    (define m (string-length right))
    (if (char=? (string-ref right (- m 1)) #\newline)
        (values (string-append right left) m)
        (let ((k (if (char=? (string-ref left (- n 2)) #\return) 2 1)))
          (values (string-append right (substring left (- n k) n) (substring left 0 (- n k)))
                  (+ m k)))))

  (define (reorder ctx rows head p m op)
    (define depth (row-level (vector-ref rows head)))
    (define end (org-end rows head))
    (define start (org-pos rows head))
    (define stop (org-pos rows end))
    ;; A refile moves the whole subtree under another heading in this
    ;; buffer. A heading inside the source cannot be its new parent.
    (define parent
      (and (eq? op 'refile)
           (let loop ((i 0) (out '()))
             (cond ((= i (vector-length rows))
                    (when (null? out) (error 'org "No other Org heading"))
                    (ctx 'pick "Refile under" (orderless-filter (reverse out))))
                   ((= i head) (loop end out))
                   ((zero? (row-level (vector-ref rows i))) (loop (+ 1 i) out))
                   (else
                    (let ((label (format "~a  ~a" (+ 1 i) (row-body (vector-ref rows i)))))
                      (loop (+ 1 i) (cons (cons label i) out))))))))
    (define destination (and parent (org-pos rows (org-end rows parent))))
    (define delta
      (case op
        ((promote) -1)
        ((demote) 1)
        ((refile) (+ 1 (- (row-level (vector-ref rows parent)) depth)))
        (else 0)))
    (define (previous)
      (let loop ((i (- head 1)))
        (cond ((or (< i 0) (< 0 (row-level (vector-ref rows i)) depth))
               (error 'org "No previous sibling"))
              ((= depth (row-level (vector-ref rows i))) i)
              (else (loop (- i 1))))))
    (define from
      (cond (destination (min start destination))
            ((eq? op 'up) (org-pos rows (previous)))
            (else start)))
    (define to
      (case op
        ((refile)
         (when (and (= stop destination) (zero? delta))
           (error 'org "Already the last child"))
         (max stop destination))
        ((down)
         (unless (and (< end (vector-length rows)) (= depth (row-level (vector-ref rows end))))
           (error 'org "No next sibling"))
         (org-pos rows (org-end rows end)))
        ((demote) (previous) stop)
        ((promote)
         (when (= depth 1) (error 'org "Already a top-level heading"))
         ;; Move past the remaining siblings. Otherwise promoting the
         ;; heading would silently adopt them as its children.
         (org-pos rows (org-end rows head (- depth 1))))
        (else stop)))
    (define (shift out row)
      (let ((s (row-body row)))
        (cond ((zero? (row-level row)) (display s out))
              ((positive? delta) (display (make-string delta #\*) out) (display s out))
              (else (display (substring s (- delta) (string-length s)) out)))
        (display (row-eol row) out)))
    (define moved
      (if (zero? delta) (ctx 'view 'read start stop)
          (let ((out (open-output-string)))
            (do ((i head (+ i 1))) ((= i end) (get-output-string out))
              (when (> (port-position out) 4194304) (error 'org "Subtree exceeds 4M characters"))
              (shift out (vector-ref rows i))))))
    (define-values (replacement offset)
      (cond ((< from start) (transpose (ctx 'view 'read from start) moved))
            ((< stop to) (transpose moved (ctx 'view 'read stop to)))
            (else (values moved 0))))
    (define first (if (< from start) from (+ start offset)))
    (define last (if (< from start) (+ first offset) (+ from (string-length replacement))))
    (define (map-point x)
      (cond ((not x) #f)
            ((= x stop) last)
            (else
             (let loop ((i head) (out (+ first (- x start))))
               (cond ((or (zero? delta) (= i end) (>= (org-pos rows i) x)) (min last out))
                     ((zero? (row-level (vector-ref rows i))) (loop (+ i 1) out))
                     ;; If point was in the deleted stars, clamp it to
                     ;; this heading instead of the previous line.
                     (else (loop (+ i 1) (+ out (max delta (- (org-pos rows i) x))))))))))
    (ctx 'apply (vector (vector from to replacement)) (map-point p) (map-point m))
    "Subtree updated")

  (define (insert-task ctx rows head child?)
    (define row (vector-ref rows head))
    (define at (org-pos rows (org-end rows head)))
    (define eol (if (string=? (row-eol row) "") (org-newline rows) (row-eol row)))
    (define before? (and (> at 0) (not (string=? (ctx 'view 'read (- at 1) at) "\n"))))
    (define prefix
      (string-append (if before? eol "")
                     (make-string (+ (row-level row) (if child? 1 0)) #\*) " TODO "))
    (ctx 'apply (vector (vector at at (string-append prefix (if before? "" eol))))
         (+ at (string-length prefix)) #f)
    "New TODO")

  (define (org-edit-commands require-org)
    (define (command name label keys op)
      (session-command name label keys
        (lambda (ctx)
          (require-org ctx)
          (let*-values (((p m) (ctx 'selection))
                        ((rows) (org-scan (ctx 'view 'visible)))
                        ((i) (org-row-at rows (min p (or m p))))
                        ((parents) (org-parents rows i)))
            (when (null? parents) (error 'org "No Org heading at point"))
            (let ((head (car parents)))
              (when (> (max p (or m p)) (org-pos rows (org-end rows head)))
                (error 'org "Select only one Org subtree"))
              (cond ((string? op) (metadata ctx rows head p m op))
                    ((eq? op 'priority)
                     (apply-metadata ctx p m (priority-edit ctx (vector-ref rows head)) "Priority updated" #t))
                    ((memq op '(property delete-property))
                     (let ((delete? (eq? op 'delete-property)))
                       (apply-metadata ctx p m
                         (org-property-edit ctx rows (org-planning-end rows head) delete?)
                         (if delete? "Property deleted" "Property updated") #f)))
                    ((memq op '(sibling child)) (insert-task ctx rows head (eq? op 'child)))
                    (else (reorder ctx rows head p m op))))))))
    (list
      (command "org-schedule" "Set or clear the schedule." '#("C-c C-s") "SCHEDULED:")
      (command "org-deadline" "Set or clear the deadline." '#("C-c C-d") "DEADLINE:")
      (command "org-set-tags" "Replace the heading's tags." '#("C-c C-q") "tags")
      (command "org-priority" "Set or clear the heading's priority." '#("C-c C-x a") 'priority)
      (command "org-set-property" "Set a local heading property." '#("C-c C-x p") 'property)
      (command "org-delete-property" "Remove a local heading property." '#("C-c C-x P") 'delete-property)
      (command "org-refile" "Move this subtree under another heading here." '#("C-c C-w") 'refile)
      (command "org-move-subtree-up" "Move before the previous sibling." '#("C-c C-x u") 'up)
      (command "org-move-subtree-down" "Move after the next sibling." '#("C-c C-x d") 'down)
      (command "org-promote-subtree" "Promote after the remaining siblings." '#("C-c C-x l") 'promote)
      (command "org-demote-subtree" "Nest under the previous sibling." '#("C-c C-x r") 'demote)
      (command "org-insert-todo-heading" "New sibling TODO after this subtree." '#("C-c C-x n") 'sibling)
      (command "org-insert-subheading" "Append a child TODO." '#("C-c C-x c") 'child)))
)
