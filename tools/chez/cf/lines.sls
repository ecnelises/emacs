;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf lines)
  (export trim-lines duplicate-lines page-forward page-backward)
  (import (chezscheme) (cf peer) (cf editor))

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
