;; SPDX-License-Identifier: GPL-3.0-or-later
;; Normalize changed lines to NFC.  Leave CR, LF and CRLF untouched.
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf snapshot))

(define (normalize-line edits line offset text)
  (let ((size (string-length text)))
    (let loop ((start 0) (end 0) (edits edits))
      (cond
        ((= start size) edits)
        ((or (= end size) (memv (string-ref text end) '(#\return #\newline)))
         (let* ((part (substring text start end))
                (nfc (string-normalize-nfc part))
                (next (if (string=? part nfc) edits
                          (cons (vector (+ offset start) (+ offset end) nfc) edits))))
           (if (= end size) next (loop (+ end 1) (+ end 1) next))))
        (else (loop start (+ end 1) edits))))))

(write-edits (reverse (fold-snapshot-lines normalize-line '())))
