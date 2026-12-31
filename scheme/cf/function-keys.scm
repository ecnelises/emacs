;; SPDX-License-Identifier: GPL-3.0-or-later
;; Share the xterm function-key vocabulary between terminal input and
;; embedded PTYs. Keep the accepted names finite, including modifiers.
(library (cf function-keys)
  (export terminal-function-key function-key-bytes)
  (import (chezscheme))

  (define decoded (make-hashtable string-hash string=?))
  (define encoded (make-eq-hashtable))
  (define modifiers '#("" "S-" "M-" "M-S-" "C-" "C-S-" "C-M-" "C-M-S-"))
  (define numbers '#("11" "12" "13" "14" "15" "17" "18" "19" "20" "21" "23" "24"))
  (define (terminal-function-key s) (hashtable-ref decoded s #f))
  (define (function-key-bytes key)
    (let ((s (hashtable-ref encoded key #f))) (and s (string->utf8 s))))

  (do ((m 0 (+ m 1))) ((= m 8))
    ;; In char mode, round-trip the modified cursor keys decoded by
    ;; (cf tty) through the nested PTY, including the Shift aliases.
    (when (positive? m)
      (for-each
        (lambda (name final)
          (let ((key (string->symbol (string-append (vector-ref modifiers m) (symbol->string name))))
                (seq (format "\x1b;[1;~a~a" (+ m 1) final)))
            (hashtable-set! encoded key seq)
            (when (and (= m 1) (memq name '(up down right left)))
              (hashtable-set! encoded (string->symbol (format "shift-~a" name)) seq))))
        '(up down right left home end) '(A B C D H F)))
    (do ((i 0 (+ i 1))) ((= i 12))
      (let* ((key (string->symbol (format "~aF~a" (vector-ref modifiers m) (+ i 1))))
             (modifier (if (zero? m) "" (format ";~a" (+ m 1))))
             (tilde (string-append (vector-ref numbers i) modifier "~"))
             (pf (and (< i 4) (string-append (if (zero? m) "" "1") modifier
                                            (string (string-ref "PQRS" i))))))
        ;; Some hosts send numeric CSI for all twelve keys, others use
        ;; SS3 for F1 through F4 and CSI when a modifier is held.
        (hashtable-set! decoded tilde key)
        (when pf (hashtable-set! decoded pf key))
        (hashtable-set! encoded key
          (string-append (if (and pf (zero? m)) "\x1b;O" "\x1b;[") (or pf tilde)))))))
