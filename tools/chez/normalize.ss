;; SPDX-License-Identifier: GPL-3.0-or-later
;; Normalize changed lines to NFC.  Leave CR, LF and CRLF untouched.
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf snapshot))

(define text (read-snapshot))
(let loop ((start 0) (end 0) (edits '()))
  (cond
    ((or (= end (string-length text))
         (memv (string-ref text end) '(#\return #\newline)))
     (let* ((line (substring text start end))
            (nfc (string-normalize-nfc line))
            (edits (if (string=? line nfc)
                       edits (cons (vector start end nfc) edits))))
       (if (= end (string-length text))
           (write-edits (reverse edits))
           (loop (+ end 1) (+ end 1) edits))))
    (else (loop start (+ end 1) edits))))
