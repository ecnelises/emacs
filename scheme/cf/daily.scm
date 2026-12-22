;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf daily)
  (export daily-commands daily-bindings command literal-scanner (rename (comment toggle-line-comment)))
  (import (chezscheme) (cf peer) (cf editor) (cf lines))

  ;; Input: active mark or null, followed by command parameters.
  ;; Output: #(point mark-or-empty-vector count), or #() to leave markers alone.
  (define (finish v p m)
    (editor-request v 'submit)
    (vector p (or m '#()) 0))

  (define (single fn)
    (lambda (views args)
        (unless (= 1 (vector-length views)) (error 'single "expected one buffer"))
        (let ((v (vector-ref views 0)))
          (fn v (peer-cursor v) (vector-ref args 0) args))))

  (define (bounds v p m)
    (if m (values (min p m) (max p m))
        (let-values (((i n a b) (buffer-line-at v p))) (values a b))))

  (define (duplicate v p m args)
    (let-values (((a b) (bounds v p m)))
      (let* ((last? (and (not m) (= b (peer-size v))
                         (or (= a b) (not (equal? "\n" (editor-query v 'read (- b 1) b))))))
             (at (if last? (+ b 1) b))
             (width (- at a))
             (count (vector-ref args 1)))
        (unless (<= 1 count 100) (error 'duplicate "expected 1 to 100 copies"))
        (let loop ((i 0) (next v))
          (if (= i count)
              (finish next (+ p (* width count)) (and m (+ m (* width count))))
              (let ((base (if last? (editor-request next 'edit (vector (vector b b "\n"))) next)))
                (loop (+ i 1) (if (= a b) base (buffer-copy! base 'buffer a b at)))))))))

  (define (goto v p m args)
    (let-values (((a b) (buffer-line-range v (- (vector-ref args 1) 1))))
      (finish v a #f)))

  (define (select-line v p m args)
    (let-values (((i n a b) (buffer-line-at v p))) (finish v b a)))

  ;; Swap original content slices right-to-left. Leave the separator and
  ;; the final terminator at their respective boundaries, including CRLF.
  (define (move-block up?)
    (lambda (v p m args)
      (define (content-end start end terminated?)
        (cond ((not terminated?) end)
              ((and (>= (- end start) 2)
                    (string=? (editor-query v 'read (- end 2) end) "\r\n"))
               (- end 2))
              (else (- end 1))))
      (let*-values (((lo hi) (bounds v p m))
                    ((first n start _) (buffer-line-at v lo))
                    ((last count _ end) (buffer-line-at v (max lo (- hi 1)))))
        (when (if up? (= first 0) (= (+ last 1) n))
          (error 'move-block "at buffer boundary"))
        (let*-values (((x y) (buffer-line-range v (if up? (- first 1) (+ last 1))))
                      ((a mid b) (if up? (values x start end) (values start end y)))
                      ((left) (content-end a mid #t))
                      ((right) (content-end mid b (< (+ last (if up? 1 2)) n)))
                      ((delta) (if up? (- a mid) (+ (- right mid) (- mid left))))
                      ((draft) (buffer-replace-from! v mid right v a left))
                      ((next) (buffer-replace-from! draft a left v mid right)))
          (define (map-pos z)
            (if (and m (= z end) (if up? (< right b) #t))
                (if up? (+ a (- right mid) (- mid left)) b)
                (min b (+ z delta))))
          (finish next (map-pos p) (and m (map-pos m)))))))

  (define (transform fn)
    (lambda (v p m args)
      (let-values (((a b) (bounds v p m)))
        (when (> (- b a) 8192) (error 'transform "select at most 8192 characters"))
        (let* ((s (editor-query v 'read a b)) (new (fn s))
               (end (+ a (string-length new))))
          (editor-request v 'submit (vector (vector a b new)))
          (if m (if (< p m) (vector a end 0) (vector end a 0))
              (vector (+ a (string-length (fn (substring s 0 (- p a))))) '#() 0))))))

  ;; Apply the highest offsets first, preserving original coordinates across
  ;; batches.  Limit both row count and worst-case JSON expansion.
  (define (publish v descending width)
    (let ((limit (min 512 (quotient 60000 (+ 48 (* 6 width))))))
      (when (zero? limit) (error 'publish "replacement too long"))
      (let loop ((v v) (xs descending) (batch '()) (n 0))
        (cond ((null? xs)
               (if (null? batch) (editor-request v 'submit)
                   (editor-request v 'submit (list->vector batch))))
              ((= n limit)
               (loop (editor-request v 'edit (list->vector batch)) xs '() 0))
              (else (loop v (cdr xs) (cons (car xs) batch) (+ n 1)))))))

  ;; Compile the KMP prefix table once per invocation. Each scan keeps
  ;; its own state across bounded reads, including matches across pages.
  (define (literal-scanner pattern . options)
    ;; Simple character folding keeps every reported position in the
    ;; original buffer's scalar coordinate space, including across pages.
    (let* ((fold? (and (pair? options) (car options)))
           (needle (if fold? (list->string (map char-foldcase (string->list pattern))) pattern))
           (len (string-length needle)) (table (make-vector len 0)))
      (define (advance k ch)
        (cond ((char=? ch (string-ref needle k)) (+ k 1))
              ((zero? k) 0)
              (else (advance (vector-ref table (- k 1)) ch))))
      (when (zero? len) (error 'search "empty search"))
      (do ((i 1 (+ i 1))) ((= i len))
        (vector-set! table i (advance (vector-ref table (- i 1)) (string-ref needle i))))
      (lambda (v start stop visit)
        (let ((k 0))
          (let page ((offset start))
            (when (< offset stop)
              (let* ((limit (min stop (+ offset 8192)))
                     (s (cond ((string? v) (if (and (= offset 0) (= limit (string-length v))) v
                                             (substring v offset limit)))
                              ((procedure? v) (v offset limit))
                              (else (editor-query v 'read offset limit)))))
                (do ((i 0 (+ i 1))) ((= i (string-length s)))
                  (let ((ch (string-ref s i)))
                    (set! k (advance k (if fold? (char-foldcase ch) ch))))
                  (when (= k len)
                    (let ((end (+ offset i 1)))
                      (visit (- end len) end)
                      (set! k 0))))
                (page limit))))))))

  (define (find-next v p m args)
    (let* ((needle (vector-ref args 1)) (scan (literal-scanner needle))
           (size (peer-size v)))
      (let-values (((a b)
                    (call/cc
                     (lambda (found)
                       (scan v p size found)
                       ;; Include matches spanning the original cursor.
                       (scan v 0 (min size (+ p (string-length needle) -1)) found)
                       (error 'search "no match")))))
        (finish v b a))))

  (define (replace-all views args)
    (let* ((needle (vector-ref args 1)) (to (vector-ref args 2))
           (scan (literal-scanner needle)) (hits 0)
           (change? (not (string=? needle to))))
      (vector-for-each
       (lambda (v)
         (let ((edits '()))
           (scan v 0 (peer-size v)
                 (lambda (a b)
                   (set! hits (+ hits 1))
                   (when change? (set! edits (cons (vector a b to) edits)))))
           (publish v edits (string-length to))))
       views)
      (vector hits)))

  ;; Toggle a common line prefix at each nonblank line's indentation.
  (define (comment v p m args)
    (let* ((prefix (vector-ref args 1)) (w (string-length prefix))
           (lo (min p (or m p))) (hi (max p (or m p))))
      (define (indent i end)
        (if (= i end) i
            (let* ((stop (min end (+ i 256))) (s (editor-query v 'read i stop)))
              (let loop ((j 0))
                (cond ((= (+ i j) stop) (indent stop end))
                      ((memv (string-ref s j) '(#\space #\tab #\return #\newline))
                       (loop (+ j 1)))
                      (else (+ i j)))))))
      (when (zero? w) (error 'comment "missing line prefix"))
      (let-values (((line n start end) (buffer-line-at v lo)))
        (let loop ((a start) (b end) (rows '()) (remove? #t))
          (let* ((i (indent a b))
                 (marked (and (<= (+ i w) b)
                              (string=? prefix (editor-query v 'read i (+ i w)))))
                 (all (and remove? (or (= i b) marked)))
                 (next (if (= i b) rows (cons (cons i b) rows))))
            (if (< b hi)
                (let-values (((j count c d) (buffer-line-at v b))) (loop c d next all))
                (let ((edits
                       (map (lambda (row)
                              (let* ((x (car row)) (y (+ x w)))
                                (if all
                                    (vector x (if (and (< y (cdr row))
                                                       (string=? " " (editor-query v 'read y (+ y 1))))
                                                  (+ y 1) y) "")
                                    (vector x x (string-append prefix " ")))))
                            next)))
                  (define (adjust pos)
                    (fold-left (lambda (z e)
                                 (let ((a (vector-ref e 0)) (b (vector-ref e 1)))
                                   (if (< z a) z
                                       (+ a (string-length (vector-ref e 2)) (max 0 (- z b))))))
                               pos edits))
                  (publish v edits (+ w 1))
                  (vector (adjust p) (if m (adjust m) '#()) 0))))))))

  (define (command name doc keys args handler)
    (cons (vector name doc keys args) handler))

  (define (daily-bindings prefix)
    (vector (vector (string-append prefix " z") "group-undo")
            (vector (string-append prefix " R") "reload")
            (vector (string-append prefix " h") "help")))

  (define (daily-commands prefix)
    (define (keys suffix . others)
      (list->vector (cons (string-append prefix " " suffix) others)))
    (define (one name doc keys args fn)
      (command name doc keys args (single fn)))
    (list
     (one "duplicate" "Duplicate the selection or line. Prefix chooses 1–100 copies."
          (keys "d" "s-d") '#("count") duplicate)
     (one "goto-line" "Go to a one-based accessible line."
          (keys "g" "s-l") '#(#("number" "Line: ")) goto)
     (one "find-next" "Select the next literal match, wrapping once."
          (keys "s") '#(#("string" "Find: ")) find-next)
     (one "move-up" "Move the current or selected lines up."
          (keys "p") '#() (move-block #t))
     (one "move-down" "Move the current or selected lines down."
          (keys "n") '#() (move-block #f))
     (one "select-line" "Select this logical line including its terminator."
          (keys "l") '#() select-line)
     (one "comment" "Toggle the mode's line comment prefix."
          (keys "/" "s-/") '#("comment") comment)
     (one "upcase" "Uppercase the selection or line."
          (keys "u") '#() (transform string-upcase))
     (one "downcase" "Lowercase the selection or line."
          (keys "c") '#() (transform string-downcase))
     (command "trim" "Trim trailing whitespace throughout the accessible buffer."
              (keys "t") '#() (lambda (views args) (trim-buffers views) '#()))
     (command "replace" "Review literal replacement across buffers. Prefix applies now."
              (keys "r") '#(#("selection" "Replace literal: ") #("string" "With: ") "review")
              replace-all))))
