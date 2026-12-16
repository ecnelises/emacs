;;; gap-fixture.el --- Exercise the raw layout explicitly -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(defun core-test-use-gap ()
  "Leave a fresh multibyte buffer without a current Unicode root.
A raw byte forces the writable layout.  Removing it restores the empty
text but the published version remains stale until the next capture."
  (unless (and enable-multibyte-characters (zerop (buffer-size)))
    (error "Expected an empty multibyte buffer"))
  (insert (byte-to-string 255))
  (delete-char -1)
  (when (internal--snapshot-restrict (internal--snapshot-root))
    (error "Expected raw layout without a current root")))

(provide 'core-gap-fixture)
