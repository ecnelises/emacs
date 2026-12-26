;; SPDX-License-Identifier: GPL-3.0-or-later
;; The picker and Occur match the same full label, including any buffer
;; and line number. Only rendering is allowed to shorten the label.
(library (cf line-candidates)
  (export for-each-line-candidate)
  (import (chezscheme) (only (cf source) find-string))

  (define (for-each-line-candidate ctx slots multi? visit)
    (define count 0)
    (define size 0)
    (for-each
      (lambda (i)
        (let* ((name (if multi? (string-append (ctx 'buffer-name i) ":") ""))
               (n (ctx 'visible-size i)))
          (set! size (+ size n))
          (when (> size 4194304) (error 'consult "Over 4M characters. Narrow or search one buffer"))
          (let ((s (ctx 'visible i)))
            (let loop ((from 0) (number 1))
              (when (< from n)
                (let* ((end (or (find-string s "\n" from) n))
                       (to (if (and (> end from) (char=? (string-ref s (- end 1)) #\return))
                               (- end 1) end)))
                  (when (> to from)
                    (set! count (+ 1 count))
                    (when (> count 100000) (error 'consult "Over 100000 lines. Narrow first"))
                    (let ((body (substring s from to)))
                      (visit i number from to body (format "~a~a  ~a" name number body))))
                  (loop (+ end 1) (+ number 1))))))))
      slots)))
