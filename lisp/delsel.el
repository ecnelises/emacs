;;; delsel.el --- delete selection if you insert  -*- lexical-binding:t -*-

;; Copyright (C) 1992, 1997-1998, 2001-2026 Free Software Foundation,
;; Inc.

;; Author: Matthieu Devin <devin@lucid.com>
;; Maintainer: emacs-devel@gnu.org
;; Created: 14 Jul 92
;; Keywords: convenience emulations

;; This file is part of GNU Emacs.

;; GNU Emacs is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; GNU Emacs is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with GNU Emacs.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; This file makes the active region be pending delete, meaning that
;; text inserted while the region is active will replace the region contents.
;; This is a popular behavior of personal computers text editors.

;; Interface:

;; Commands which will delete the selection need a 'delete-selection
;; property on their symbols; commands which insert text but don't
;; have this property won't delete the selection.  It can be one of
;; the values:
;;  `yank'
;;      For commands which do a yank; ensures the region about to be
;;      deleted isn't immediately yanked back, which would make the
;;      command a no-op.
;;  `supersede'
;;      Delete the active region and ignore the current command,
;;      i.e. the command will just delete the region.  This is for
;;      commands that normally delete small amounts of text, like
;;      a single character -- they will instead delete the whole
;;      active region.
;;  `kill'
;;      `kill-region' is used on the selection, rather than
;;      `delete-region'.  (Text selected with the mouse will typically
;;      be yankable anyhow.)
;;  t
;;      The normal case: delete the active region prior to executing
;;      the command which will insert replacement text.
;;  FUNCTION
;;      For commands which need to dynamically determine this behavior.
;;      FUNCTION should take no argument and return one of the above
;;      values, or nil.  In the latter case, FUNCTION should itself
;;      do with the active region whatever is appropriate."

;;; Code:

(eval-when-compile
  (require 'cl-lib))

(defcustom delete-selection-save-to-register nil
  "If non-nil, deleted region text is stored in this register.
Value must be the register (key) to use."
  :type '(choice
          (const :tag "None" nil)
          (character :tag "Register (Key)"))
  :group 'editing-basics)

(defface delete-selection-replacement
  '((t :inherit highlight))
  "Show the active region replacement text in this face.
The highlighted text is the text that will be inserted by
the `delete-selection-repeat-replace-region' command."
  :group 'editing-basics)

(defcustom delete-selection-temporary-region nil
  "Whether to delete only temporary regions.
When non-nil, typed text replaces only the regions set by
mouse-dragging, shift-selection, and \"\\[universal-argument] \\[exchange-point-and-mark]\" when
`transient-mark-mode' is turned off.  If the value is the symbol
`selection', then replace only the regions set by mouse-dragging
and shift-selection."
  :version "29.1"
  :group 'editing-basics
  :type '(choice (const :tag "Replace all regions" nil)
                 (const :tag "Replace region from mouse, shift-selection, and \"C-u C-x C-x\"" t)
                 (const :tag "Replace region from mouse and shift-selection" selection)))

;;;###autoload
(define-minor-mode delete-selection-mode
  "Toggle Delete Selection mode.

When Delete Selection mode is enabled, typed text replaces the selection
if the selection is active.  Otherwise, typed text is just inserted at
point regardless of any selection.

Set the `delete-selection' property on commands that replace a region.
See `delete-selection--execute' for the supported values."
  :global t :group 'editing-basics)

;;;###autoload
(define-minor-mode delete-selection-local-mode
  "Toggle `delete-selection-mode' only in this buffer.

For compatibility with features and packages that are aware of
`delete-selection-mode', this local mode sets the variable
`delete-selection-mode' in the current buffer as needed."
  :global nil :group 'editing-basics
  :variable (buffer-local-value 'delete-selection-mode (current-buffer))
  (when (eq delete-selection-mode (default-value 'delete-selection-mode))
    (kill-local-variable 'delete-selection-mode)))

(defvar delete-selection--replacement-text nil
  "Can be a string or an overlay.")

;;;###autoload
(defun delete-active-region (&optional killp)
  "Delete the active region.
If KILLP is non-nil, or if called interactively with a prefix argument,
the active region is killed instead of deleted."
  (interactive "P")
  (cond
   (killp
    ;; Don't allow `kill-region' to change the value of `this-command'.
    (let (this-command)
      (kill-region (point) (mark) t)))
   (delete-selection-save-to-register
    (set-register delete-selection-save-to-register
                  (funcall region-extract-function t))
    (if (overlayp delete-selection--replacement-text)
        (move-overlay delete-selection--replacement-text
                      (point) (point) (current-buffer))
      (setq delete-selection--replacement-text
            (make-overlay (point) (point) nil nil t))
      (overlay-put delete-selection--replacement-text 'face
                   'delete-selection-replacement))
      ;; Make sure the overlay doesn't linger indefinitely.
      (overlay-put delete-selection--replacement-text
                   'cursor-sensor-functions
                   (list #'delete-selection--replacement-cursor))
      (unless (bound-and-true-p cursor-sensor-mode) (cursor-sensor-mode 1)))
   (t
    (funcall region-extract-function 'delete-only))))

(defun delete-selection--replacement-cursor (_window _oldpos dir)
  (when (and (overlayp delete-selection--replacement-text)
             (eq dir 'left))
    ;; The replacement is considered done: Delete the overlay and store
    ;; its contents.
    ;; FIXME: Maybe we should briefly flash the highlighting?
    (delete-selection--replacement-text)))

(defun delete-selection--replacement-text ()
  ;; If this is the first use after overwriting regions,
  ;; find the replacement text by looking at the overlay.
  (when (overlayp delete-selection--replacement-text)
    (if (null (overlay-buffer delete-selection--replacement-text))
        (setq delete-selection--replacement-text nil)
      (with-current-buffer (overlay-buffer delete-selection--replacement-text)
        (let ((s (overlay-start delete-selection--replacement-text))
              (e (overlay-end delete-selection--replacement-text)))
          (delete-overlay delete-selection--replacement-text)
          (if (= s e)
              (setq delete-selection--replacement-text nil)
            (setq delete-selection--replacement-text
                  (filter-buffer-substring s e))
            (set-text-properties
             0 (length delete-selection--replacement-text)
             nil delete-selection--replacement-text))))))
  (cl-assert (or (null delete-selection--replacement-text)
                 (stringp delete-selection--replacement-text)))
  delete-selection--replacement-text)

(defun delete-selection-repeat-replace-region (arg)
  "Repeat replacing text of highlighted region with typed text.
Search for the next stretch of text identical to the region last replaced
by typing text over it and replaces it with the same stretch of text.
With ARG (interactively, prefix numeric argument), repeat that many times.
Just `\\[universal-argument]' means repeat until the end of the buffer's accessible portion.
This function requires the last replacement to be available in a register,
so it does not work when `delete-selection-save-to-register' is nil."
  (interactive "P")
  (unless delete-selection-save-to-register
    (user-error "Can't work without delete-selection-save-to-register"))
  (let ((old-text (get-register delete-selection-save-to-register))
        (count (if (consp arg) (point-max)
                 (prefix-numeric-value current-prefix-arg))))
    (if (not (and old-text (> (length old-text) 0)))
        (message "No known previous replacement")
      (let ((string (delete-selection--replacement-text)))
        (if string
            (while (and (> count 0)
                        string
                        (search-forward old-text nil t))
              (replace-match string nil t)
              (setq count (1- count)))
          (message "Cannot locate replacement text"))))))

(declare-function internal--region-equal-string-p "editfns.c" (start end string))

(defun delete-selection--execute (cmd record-flag keys)
  "Run CMD with RECORD-FLAG and KEYS as a selection replacement.
The `delete-selection' property may be t for ordinary replacement,
`yank' to skip a matching mouse selection on the kill ring, `kill'
to save the selection, or `supersede' to delete without running CMD.
A function may return one of these values or nil to keep the region."
  (let ((type (get cmd 'delete-selection)))
    (when (and delete-selection-temporary-region
               (not (and (consp transient-mark-mode)
                         (eq (car transient-mark-mode) 'only)))
               (or (eq delete-selection-temporary-region 'selection)
                   (not (eq transient-mark-mode 'lambda))))
      (setq type nil))
    (when (and (not (memq type '(yank supersede kill))) (functionp type))
      (setq type (funcall type)))
    (if (or (null type) (= (point) (mark))
            (and (eq cmd 'self-insert-command)
                 (zerop (prefix-numeric-value current-prefix-arg))))
        (call-interactively cmd record-flag keys)
      (let ((target (current-buffer))
            (origin (point))
            (anchor (mark))
            (start (and (eq type 'yank) (copy-marker (region-beginning))))
            (active mark-active)
            ;; Do not remove an undo boundary underneath the change group.
            (amalgamating-undo-limit 0)
            done)
        (unwind-protect
            (prog1
                (atomic-change-group
                  (when (and (eq type 'yank) (stringp (car kill-ring))
                             (mouse-region-match)
                             (internal--region-equal-string-p
                              origin anchor (car kill-ring)))
                    (current-kill 1))
                  (delete-active-region (eq type 'kill))
                  (unless (eq target (current-buffer))
                    (error "Selection deletion changed buffers"))
                  (cond
                   ((eq type 'supersede) (setq this-command 'ignore) nil)
                   ((and overwrite-mode (eq cmd 'self-insert-command))
                    (let ((overwrite-mode nil))
                      (call-interactively cmd record-flag keys)))
                   (t
                    ;; Rectangular deletion can leave point on the last row.
                    (when start (goto-char start))
                    (call-interactively cmd record-flag keys))))
              (setq done t))
          (when start (set-marker start nil))
          (when (and (not done) (buffer-live-p target))
            (with-current-buffer target
              (goto-char origin)
              (set-marker (mark-marker) anchor)
              (setq mark-active active deactivate-mark nil))))))))

(defun delete-selection-uses-region-p ()
  "Return t when `delete-selection-mode' may delete the region.

The `self-insert-command' could be the current command or may be
called by the current command.  A nil result preserves the selection.

This function is intended for use as the value of the
`delete-selection' property of a command, and shouldn't be used
for anything else.  In particular, `self-insert-command' has this
function as its `delete-selection' property, so that \"electric\"
self-insert commands that act on the region could adapt themselves
to `delete-selection-mode'."
  (not (run-hook-with-args-until-success
        'self-insert-uses-region-functions)))

(put 'self-insert-command 'delete-selection 'delete-selection-uses-region-p)

(put 'insert-char 'delete-selection t)
(put 'quoted-insert 'delete-selection t)

(put 'yank 'delete-selection 'yank)
(put 'yank-pop 'delete-selection 'yank)
(put 'yank-from-kill-ring 'delete-selection 'yank)
(put 'clipboard-yank 'delete-selection 'yank)
(put 'insert-register 'delete-selection t)
;; delete-backward-char and delete-forward-char already delete the selection by
;; default, but not delete-char.
(put 'delete-char 'delete-selection 'supersede)

(put 'reindent-then-newline-and-indent 'delete-selection t)
(put 'newline-and-indent 'delete-selection t)
(put 'newline 'delete-selection t)
(put 'electric-newline-and-maybe-indent 'delete-selection t)
(put 'open-line 'delete-selection t)

;; This is very useful for canceling a selection in the minibuffer without
;; aborting the minibuffer.
(defun minibuffer-keyboard-quit ()
  "Abort recursive edit.
In Delete Selection mode, if the mark is active, just deactivate it;
then it takes a second \\[keyboard-quit] to abort the minibuffer."
  (interactive)
  (if (and delete-selection-mode (region-active-p))
      (setq deactivate-mark t)
    (abort-minibuffers)))

(define-key minibuffer-local-map "\C-g" 'minibuffer-keyboard-quit)

(defun delsel-unload-function ()
  "Unload the Delete Selection library."
  (define-key minibuffer-local-map "\C-g" 'abort-recursive-edit)
  (dolist (sym '(self-insert-command insert-char quoted-insert yank
                 clipboard-yank insert-register newline-and-indent
                 reindent-then-newline-and-indent newline open-line))
    (put sym 'delete-selection nil))
  ;; continue standard unloading
  nil)

(provide 'delsel)

;;; delsel.el ends here
