;;; daily.el --- Enable Scheme editing from this checkout -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(let* ((dir (file-name-directory load-file-name))
       ;; Older fork bundles may omit service-lisp.  Scope the fallback
       ;; to this load, keeping the user's normal load path untouched.
       (load-prefer-newer t)
       (load-path (if (locate-library "cf-emacs-chez-edit") load-path
                    (cons (expand-file-name "../../lisp" dir) load-path))))
  (require 'cf-emacs-chez-edit)
  (setq chez-edit-script (expand-file-name "daily.ss" dir))
  (let ((local (expand-file-name "../../out/local/chezscheme/10.4.1/bin/chez" dir)))
    (when (and (null cf-emacs-chez-program) (file-executable-p local))
      (setq cf-emacs-chez-program local)))
  (chez-edit-reload)
  (global-chez-edit-mode 1))
