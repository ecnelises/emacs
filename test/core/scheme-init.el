;;; scheme-init.el --- Verify --scheme-init after command-line startup -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(unless (and (null user-init-file) (null early-init-file)
             (null init-file-user) (null site-run-file)
             (featurep 'cf-emacs-chez-edit)
             global-chez-edit-mode (commandp 'chez-edit-insert-text))
  (error "Scheme profile not active"))
(with-temp-buffer
  (text-mode)
  (buffer-enable-undo)
  (unless (eq (key-binding (kbd "C-c , i")) 'chez-edit-insert-text)
    (error "Missing Scheme profile binding"))
  (chez-edit-insert-text "aλ")
  (chez-edit-duplicate 1)
  (unless (equal (buffer-string) "aλ\naλ") (error "Profile command failed")))
(chez-edit-unload)
(when (or global-chez-edit-mode (fboundp 'chez-edit-insert-text))
  (error "Scheme commands survived unload"))
