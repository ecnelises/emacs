;;; load.el --- Load the checkout's trusted Scheme commands -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Load explicitly from this checkout with -l or M-x load-file.
(require 'cf-emacs-refactoring)
(let* ((dir (file-name-directory load-file-name))
       (local (expand-file-name "../../out/local/chezscheme/10.4.1/bin/chez" dir)))
  (when (and (null cf-emacs-chez-program) (file-executable-p local))
    (setq cf-emacs-chez-program local))
  (cf-emacs-chez-load (expand-file-name "editor.ss" dir)))
