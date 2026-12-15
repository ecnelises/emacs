;;; cf-emacs-review.el --- Review versioned text edits -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Review frozen edits without changing the source buffer or its undo list.
;; Every range refers to the same accessible snapshot.

;;; Code:

(require 'cf-emacs-snapshot)
(require 'diff-mode)

(defvar-local cf-emacs-review--snapshot nil)
(defvar-local cf-emacs-review--edits nil)
(defvar-local cf-emacs-review--selected nil)
(defvar-local cf-emacs-review--positions nil)
(defvar-local cf-emacs-review--tick nil)

(defvar-keymap cf-emacs-review-mode-map
  :parent special-mode-map
  "n" #'cf-emacs-review-next
  "p" #'cf-emacs-review-previous
  "SPC" #'cf-emacs-review-toggle
  "a" #'cf-emacs-review-apply
  "q" #'kill-current-buffer)

(define-derived-mode cf-emacs-review-mode special-mode "Edit Review"
  "Inspect snapshot edits.  Use SPC to toggle, a to apply and q to discard."
  (setq-local bidi-paragraph-direction 'left-to-right)
  (setq-local header-line-format
              " n/p Move    SPC Include/exclude    a Apply selected    q Discard"))

(defun cf-emacs-review--index ()
  (unless (and cf-emacs-review--snapshot
               (eq cf-emacs-review--tick (buffer-chars-modified-tick)))
    (user-error "Review changed, request a new proposal"))
  (or (get-text-property (point) 'cf-review-index)
      (get-text-property (max (point-min) (1- (point))) 'cf-review-index)
      (user-error "No edit here")))

(defun cf-emacs-review--move (delta)
  (let* ((index (cf-emacs-review--index))
         (target (+ index delta)))
    (unless (<= 0 target (1- (length cf-emacs-review--edits)))
      (user-error "No further edits"))
    (goto-char (aref cf-emacs-review--positions target))))

(defun cf-emacs-review-next ()
  "Go to the next proposed edit."
  (interactive)
  (cf-emacs-review--move 1))

(defun cf-emacs-review-previous ()
  "Go to the previous proposed edit."
  (interactive)
  (cf-emacs-review--move -1))

(defun cf-emacs-review-toggle ()
  "Toggle the current edit without changing its source."
  (interactive)
  (let* ((index (cf-emacs-review--index))
         (include (not (aref cf-emacs-review--selected index)))
         (inhibit-read-only t))
    (save-excursion
      (goto-char (aref cf-emacs-review--positions index))
      (forward-char)
      (delete-char 1)
      (insert (propertize (if include "x" " ") 'cf-review-index index)))
    (aset cf-emacs-review--selected index include)
    (setq cf-emacs-review--tick (buffer-chars-modified-tick))
    (set-buffer-modified-p nil)))

(defun cf-emacs-review-apply ()
  "Apply included edits in one undo step and close this review on success."
  (interactive)
  (cf-emacs-review--index)
  (let ((review (current-buffer))
        (inhibit-read-only nil)
        batch)
    ;; Push in display order to restore the descending commit order.
    (cl-loop for edit across cf-emacs-review--edits
             for selected across cf-emacs-review--selected
             when selected do (push edit batch))
    (unless batch (user-error "No edits selected"))
    (cf-emacs--apply-batch cf-emacs-review--snapshot batch)
    (kill-buffer review)
    (message "Applied %d edits" (length batch))
    (length batch)))

(defun cf-emacs-review--quote (text)
  "Escape line breaks and controls in TEXT while retaining Unicode."
  (decode-coding-string (json-serialize text) 'utf-8-unix))

(defun cf-emacs-review--insert (snapshot index edit)
  (pcase-let* ((`[,a ,b ,text] edit)
               (start (point))
               (line (cf-emacs-snapshot-line-at snapshot a))
               (bounds (cf-emacs-snapshot-line-range snapshot line))
               (left (max (car bounds) (- a 24)))
               (right (max b (min (cdr bounds) (+ b 24)))))
    (aset cf-emacs-review--positions index start)
    (insert (format "[x] Line %d  [%d, %d)\n" (1+ line) a b))
    (let ((prefix (cf-emacs-snapshot-text snapshot left a))
          (suffix (cf-emacs-snapshot-text snapshot b right)))
      (let ((old (cf-emacs-snapshot-text snapshot a b)))
        (insert (propertize (concat "- " (cf-emacs-review--quote
                                          (concat prefix old suffix)) "\n")
                            'face 'diff-removed)
                (propertize (concat "+ " (cf-emacs-review--quote
                                          (concat prefix text suffix)) "\n")
                            'face 'diff-added))))
    (put-text-property start (point) 'cf-review-index index)))

(defun cf-emacs-review--open (snapshot batch &optional origin)
  "Create a private review for a validated descending BATCH, or return 0."
  (unless (cf-emacs-snapshot-current-p snapshot)
    (error "Stale buffer snapshot"))
  (if (null batch) 0
    (let* ((name (buffer-name (cf-emacs--snapshot-buffer snapshot)))
           (review (generate-new-buffer
                    (if origin
                        (format "*Review %s in %s*" (file-name-nondirectory origin) name)
                      (format "*Review %s*" name))))
           ready)
      (unwind-protect
          (with-current-buffer review
            (cf-emacs-review-mode)
            (when origin
              (setq-local header-line-format
                          (list header-line-format "  " (propertize origin 'face 'shadow))))
            (setq cf-emacs-review--snapshot snapshot
                  cf-emacs-review--edits (vconcat (nreverse batch))
                  cf-emacs-review--positions (make-vector (length cf-emacs-review--edits) 0)
                  cf-emacs-review--selected (make-bool-vector (length cf-emacs-review--edits) t))
            (let ((inhibit-read-only t))
              (cl-loop for edit across cf-emacs-review--edits for i from 0
                       do (cf-emacs-review--insert snapshot i edit)))
            (goto-char (point-min))
            (set-buffer-modified-p nil)
            (setq cf-emacs-review--tick (buffer-chars-modified-tick)
                  ready review))
        (unless ready (kill-buffer review))))))

(defun cf-emacs-review-edits (snapshot edits)
  "Return a review buffer for EDITS on SNAPSHOT, or 0 for no edits.
Use the same input format as `cf-emacs-apply-edits'.  Display the
returned buffer with `pop-to-buffer' to select and commit edits."
  (cf-emacs-review--open
   snapshot (internal--snapshot-prepare-edits edits (cf-emacs--snapshot-size snapshot))))

(provide 'cf-emacs-review)
;;; cf-emacs-review.el ends here
