;;; encoding-range-tests.el --- Unicode selection differential test -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cl-lib)
(require 'ert)

(ert-deftest core-encoding-random-ranges ()
  ;; Keep the seed local and independent of the editor's random state.
  (let* ((seed 51271)
         (alphabet [0 13 10 ?a ?é ?中 ?😀 ?𠀀 #x10ffff #x0301 #xfeff])
         (chars (make-vector 40000 0))
         (codecs [utf-8 utf-8-auto utf-8-with-signature-dos utf-8-mac
                  utf-16 utf-16le-dos utf-16le-with-signature-mac
                  utf-16be-with-signature-dos]))
    (cl-labels ((pick (n)
                  (setq seed (logand #x7fffffff (+ (* 1103515245 seed) 12345)))
                  (mod seed n)))
      (dotimes (i (length chars))
        (aset chars i (aref alphabet (pick (length alphabet)))))
      (let ((text (concat chars)))
        (with-temp-buffer
          (dotimes (i 80)
            (insert (substring text (* i 500) (* (1+ i) 500))))
          (internal--buffer-snapshot)
          (dotimes (i 4000)
            ;; Exercise short final spans as well as multi-leaf ranges.
            (let* ((a (pick (1+ (length text))))
                   (limit (min (- (length text) a) (if (< i 2000) 8 22000)))
                   (b (+ a (pick (1+ limit))))
                   (codec (aref codecs (mod i (length codecs))))
                   (expected (encode-coding-string (substring text a b) codec))
                   (actual (encode-coding-region (1+ a) (1+ b) codec t)))
              (unless (and (not (multibyte-string-p actual)) (equal actual expected))
                (ert-fail (list i codec a b)))))
          (should (internal--buffer-view-deferred-p)))))))

;;; encoding-range-tests.el ends here
