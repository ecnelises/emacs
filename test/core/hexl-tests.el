;;; hexl-tests.el --- Check the host utility from Elisp -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'hexl)

(ert-deftest core-hexl-binary-round-trip ()
  (let ((bytes (apply #'unibyte-string (number-sequence 0 255))))
    (dolist (hexl-bits '(8 16 32 64))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (setq buffer-file-coding-system 'no-conversion)
        (insert bytes)
        (goto-char (point-min))
        (hexlify-buffer)
        (goto-char (point-min))
        (should (looking-at "00000000: 00"))
        (dehexlify-buffer)
        (should (equal bytes (buffer-string)))))))
