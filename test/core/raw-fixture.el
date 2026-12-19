;;; raw-fixture.el --- Exercise the raw layout explicitly -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(defun core-test-use-raw-text ()
  "Leave a fresh multibyte buffer without a current Unicode root.
Use the explicit fixture because deleting a raw insertion restores
the previous Unicode root."
  (unless (and enable-multibyte-characters (zerop (buffer-size)))
    (error "Expected an empty multibyte buffer"))
  (internal--materialize-buffer-view t)
  (when (internal--snapshot-restrict (internal--snapshot-root))
    (error "Expected raw layout without a current root")))

(defun core-test-use-raw-binary ()
  "Prepare the unindexed binary writer in an empty buffer."
  (set-buffer-multibyte nil)
  (internal--materialize-buffer-view t))

(provide 'core-raw-fixture)
