;; SPDX-License-Identifier: GPL-3.0-or-later
;; Keep terminal rendering and Org table padding on the same Unicode
;; width rules. Resolve the native functions only when text is measured.
(library (cf cells)
  (export cell columns column-limit cjk?)
  (import (chezscheme))

  ;; In prose these characters also admit breaks without a space.
  (define (cjk? c)
    (let ((k (char->integer c)))
      (or (<= #x2e80 k #x9fff) (<= #xac00 k #xd7af) (<= #xff01 k #xff60)
          (<= #x20000 k #x323af))))

  (define cluster (delay (foreign-procedure "cf_tty_cluster" (u8* unsigned) unsigned)))
  (define width (delay (foreign-procedure "cf_tty_width" (unsigned) int)))
  (define emoji-buffer (make-bytevector 40))
  (define (emoji-length s i)
    (let* ((n (min 10 (- (string-length s) i))) (c (char->integer (string-ref s i))))
      (if (or (< n 2) (not (or (<= #x1f000 c #x1faff) (<= #x2000 c #x32ff)
                                (memv c '(169 174)) (eqv? (string-ref s (+ i 1)) #\xfe0f))))
          0
          (begin
            (do ((j 0 (+ j 1))) ((= j n))
              (bytevector-u32-native-set! emoji-buffer (* 4 j) (char->integer (string-ref s (+ i j)))))
            ((force cluster) emoji-buffer n)))))

  (define (cell s i x)
    (let* ((c (string-ref s i)) (code (char->integer c)) (n (emoji-length s i)))
      (cond ((= code 9) (let ((w (- 8 (modulo x 8)))) (values w (make-string w #\space) (+ i 1))))
            ((or (< code 32) (<= 127 code 159)) (values 1 "·" (+ i 1)))
            (else
             (let loop ((j (+ i (max 1 n))))
               (if (and (< j (string-length s)) (memq (char-general-category (string-ref s j)) '(Mn Me)))
                   (loop (+ 1 j))
                   (values (if (> n 1) 2 ((force width) code)) (substring s i j) j)))))))

  ;; Stop before the first cluster which would extend past COL.
  (define (column-limit s start end col)
    (let loop ((i start) (x 0))
      (if (>= i end) end
          (let-values (((w glyph j) (cell s i x)))
            (if (> (+ x w) col) i (loop j (+ x w)))))))

  (define (columns s)
    (let loop ((i 0) (x 0))
      (if (= i (string-length s)) x
          (let-values (((w glyph j) (cell s i x))) (loop j (+ x w))))))
)
