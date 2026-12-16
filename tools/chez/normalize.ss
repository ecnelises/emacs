;; SPDX-License-Identifier: GPL-3.0-or-later
;; Normalize changed lines to NFC.  Leave CR, LF and CRLF untouched.
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf snapshot))

(define (normalize-line emit line offset text)
  (let ((size (string-length text)))
    (let loop ((start 0) (end 0))
      (cond
        ((= start size) emit)
        ((or (= end size) (memv (string-ref text end) '(#\return #\newline)))
         (let* ((part (substring text start end))
                (nfc (string-normalize-nfc part)))
           (unless (string=? part nfc)
             (emit (+ offset start) (+ offset end) nfc))
           (if (= end size) emit (loop (+ end 1) (+ end 1)))))
        (else (loop start (+ end 1)))))))

(call-with-edit-writer (lambda (emit) (fold-snapshot-lines normalize-line emit)))
