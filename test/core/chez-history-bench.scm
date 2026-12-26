;; SPDX-License-Identifier: GPL-3.0-or-later
;; Run from the checkout root with chez --script test/core/chez-history-bench.scm.
;; Isolate the journal from rope allocation, hooks and rendering.
(import (chezscheme))
(library-extensions (cons '(".scm" . ".fasl") (library-extensions)))
(library-directories (cons "scheme" (library-directories)))
(import (cf edit-history))

(define h (make-history (lambda (draft) (void))))
(define (push i) (history-record! h i (list (history-entry i i #f))))
(do ((i 0 (+ i 1))) ((= i 512)) (push i))

(display "100000 neighbor lookups across 512 buffers\n")
(collect)
(time (do ((i 0 (+ i 1))) ((= i 100000))
        (let ((slot (modulo i 512)))
          (unless (= slot (history-neighbor h #t slot)) (error 'bench "wrong neighbor")))))
(display "20000 records at the workspace limit\n")
(time (do ((i 0 (+ i 1))) ((= i 20000)) (push (modulo i 512))))
(display "20000 records in one buffer with unrelated history\n")
(time (do ((i 0 (+ i 1))) ((= i 20000)) (push 0)))
(history-cleanup! h)
