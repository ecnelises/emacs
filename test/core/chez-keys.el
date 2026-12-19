;;; chez-keys.el --- Isolated interactive keyboard smoke -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
;; Start with -Q --no-splash -l tools/chez/daily.el -l .../chez-keys.el.
;; Cocoa also needs the cocoa_input_probe module.  On a tty type
;; C-c e d, C-c e /, C-c e g 1 RET.  Test exits with status 0 on success.
(require 'cf-emacs-chez-edit)
(declare-function core-cocoa-post-key nil (&optional code command))
(defvar chez-keys-steps
  '((chez-edit-duplicate "abc\nabc" 6)
    (chez-edit-comment "abc\n;; abc" 9)
    (chez-edit-goto-line "abc\n;; abc" 1)))
(defun chez-keys-done (status)
  (message "Chez keyboard status %d, remaining %S, point %d, text %S"
           status chez-keys-steps (point) (buffer-string))
  (kill-emacs status))
(defun chez-keys-check ()
  (when (eq this-command (caar chez-keys-steps))
    (unless (equal (list (buffer-string) (point)) (cdar chez-keys-steps))
      (chez-keys-done 2))
    (pop chez-keys-steps)
    (unless chez-keys-steps (chez-keys-done 0))))
(defun chez-keys-start ()
  (switch-to-buffer (get-buffer-create "*Scheme keyboard test*"))
  (emacs-lisp-mode)
  (setq-local chez-edit-line-prefix ";;")
  (insert "abc")
  (goto-char 2)
  (when (display-graphic-p) (setq ns-command-modifier 'super))
  (add-hook 'post-command-hook #'chez-keys-check nil t)
  (run-at-time 10 nil #'chez-keys-done 1)
  (when (display-graphic-p)
    (let ((time 0.5))
      (dolist (ch '(?d ?/ ?l ?1 ?\r))
        (run-at-time time nil #'core-cocoa-post-key ch (memq ch '(?d ?/ ?l)))
        (setq time (+ time 0.25))))))
(add-hook 'emacs-startup-hook #'chez-keys-start)
