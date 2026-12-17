;;; codec-fixture.el --- Non-ASCII-shortcut test codec -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ccl)
(unless (coding-system-p 'core-snapshot-ccl)
  (define-ccl-program core-snapshot-copy-ccl
    '(1 ((loop (read r0) (write r0) (repeat)))))
  (define-coding-system 'core-snapshot-ccl "Byte copy without ASCII shortcut."
    :mnemonic ?X :coding-type 'ccl :eol-type 'unix
    :ascii-compatible-p nil :default-char 0 :charset-list '(unicode)
    :ccl-decoder 'core-snapshot-copy-ccl :ccl-encoder 'core-snapshot-copy-ccl))

(provide 'core-codec-fixture)
;;; codec-fixture.el ends here
