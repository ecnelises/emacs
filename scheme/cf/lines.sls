;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf lines)
  (export trim-lines trim-buffers duplicate-lines rotate-lines page-forward page-backward)
  (import (chezscheme) (cf peer) (cf editor) (cf whitespace))

  (define (checked view)
    (when (peer-error view)
      (error 'lines "peer operation failed" (peer-slot view) (peer-error view)))
    view)

  ;; Scan backwards in bounded reads. A long line need only send its
  ;; suffix, even if the trailing whitespace itself spans several pages.
  (define (proposal view)
    (let* ((bounds (peer-value (checked view)))
           (start (vector-ref bounds 0))
           (end (vector-ref bounds 1)))
      (define (submit a b)
        (if (= a b) (vector view 'submit)
            (vector view 'submit (vector (vector a b "")))))
      (let page ((limit end) (stop end))
        (if (= limit start)
            (submit start stop)
            (let* ((from (max start (- limit 8192)))
                   (answer (peer-round (vector view 'read from limit)))
                   (text (peer-value (checked (vector-ref answer 0)))))
              (let scan ((i (- limit 1)) (stop stop))
                (if (< i from)
                    (page from stop)
                    (let ((c (string-ref text (- i from))))
                      (cond
                        ((and (= i (- end 1)) (char=? c #\newline))
                         (scan (- i 1) i))
                        ((and (= i (- stop 1)) (char=? c #\return))
                         (scan (- i 1) i))
                        ((memv c '(#\space #\tab)) (scan (- i 1) stop))
                        (else (submit (+ i 1) stop)))))))))))

  (define (trim-lines views)
    (let ((lines (apply peer-round
                        (map (lambda (view) (vector view 'line))
                             (vector->list views)))))
      (vector-for-each checked (apply peer-round (map proposal (vector->list lines))))))

  ;; Collect only the ranges.  Send bounded batches from right to left,
  ;; keeping all remaining offsets valid across branch revisions.
  (define (trim-buffers views)
    (define (trim view)
      (define (chunks step seed) (buffer-fold-chunks view step seed))
      (define (collect ranges line a b) (cons (vector a b "") ranges))
      (let loop ((view view) (rest (fold-trailing-ranges chunks collect '())))
        (let batch ((rest rest) (edits '()) (n 0))
          (cond
            ((null? rest)
             (if (null? edits)
                 (editor-request view 'submit)
                 (editor-request view 'submit (list->vector edits))))
            ((= n 512)
             (loop (editor-request view 'edit (list->vector edits)) rest))
            (else (batch (cdr rest) (cons (car rest) edits) (+ n 1)))))))
    (vector-for-each trim views))

  ;; Copy even a very long line inside the editor.  A following logical
  ;; line means the range already includes LF, including a possible CRLF.
  (define (duplicate-lines views)
    (define (duplicate view)
      (let-values (((line count start end) (buffer-line-at view (peer-cursor view))))
        (let* ((last? (= (+ line 1) count))
               (next (if last?
                         (editor-request view 'edit (vector (vector end end "\n")))
                         view))
               (at (if last? (+ end 1) end)))
          (editor-request (if (= start end) next
                              (buffer-copy! next 'buffer start end at))
                          'submit))))
    (vector-for-each duplicate views))

  ;; Freeze all line ranges before touching any branch.  Read at most
  ;; the two final characters to leave each destination's LF or CRLF.
  (define (line-content view)
    (let-values (((line count a b) (buffer-line-at view (peer-cursor view))))
      (let ((end (cond
                   ((= count (+ line 1)) b)
                   ((and (>= (- b a) 2)
                         (string=? (editor-query view 'read (- b 2) b) "\r\n"))
                    (- b 2))
                   (else (- b 1)))))
        (cons a end))))

  (define (rotate-lines views)
    (let ((count (vector-length views)))
      (when (< count 2) (error 'rotate-lines "select at least two buffers"))
      (let ((ranges (vector-map line-content views)))
        (do ((i 0 (+ i 1))) ((= i count))
          (let* ((j (modulo (- i 1) count))
                 (src (vector-ref ranges j))
                 (dst (vector-ref ranges i))
                 (next (buffer-replace-from!
                        (vector-ref views i) (car dst) (cdr dst)
                        (vector-ref views j) (car src) (cdr src))))
            (editor-request next 'submit))))))

  ;; Page in logical lines, retaining two lines of overlap.  The captured
  ;; window point can differ from the source buffer's virtual cursor.
  (define (page view direction)
    (unless (member "navigate" (vector->list (editor-query view 'services)))
      (error 'page "navigation needs a window grant (C-u M-x cf-emacs-chez-call)"))
    (let* ((window (editor-query view 'window))
           (height (max 1 (vector-ref window 3)))
           (delta (* direction (max 1 (- height 2)))))
      (let*-values (((line count a b) (buffer-line-at view (vector-ref window 1)))
                    ((top n c d) (buffer-line-at view (vector-ref window 0)))
                    ((target) (max 0 (min (- count 1) (+ line delta))))
                    ((row) (max 0 (min (- height 1) (- line top))))
                    ((origin) (max 0 (min (- count height) (- target row))))
                    ((point end) (buffer-line-range view target))
                    ((start limit) (buffer-line-range view origin)))
        (window-navigate! view point start))))

  (define (page-forward views)
    (vector-for-each (lambda (view) (page view 1)) views))

  (define (page-backward views)
    (vector-for-each (lambda (view) (page view -1)) views)))
