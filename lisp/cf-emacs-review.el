;;; cf-emacs-review.el --- Review versioned text edits -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Review frozen edits without changing the source buffer or its undo list.
;; Every range refers to the same accessible snapshot.

;;; Code:

(require 'cf-emacs-snapshot)
(require 'cf-emacs-check)
(require 'diff-mode)

(declare-function internal--snapshot-load "editfns.c" (fragment))

(defvar-local cf-emacs-review--snapshot nil)
(defvar-local cf-emacs-review--edits nil)
(defvar-local cf-emacs-review--selected nil)
(defvar-local cf-emacs-review--positions nil)
(defvar-local cf-emacs-review--tick nil)
(defvar-local cf-emacs-review--process nil)
(defvar-local cf-emacs-review--command nil)
(defvar-local cf-emacs-review--result nil)

(defvar-keymap cf-emacs-review-mode-map
  :parent special-mode-map
  "n" #'cf-emacs-review-next
  "p" #'cf-emacs-review-previous
  "SPC" #'cf-emacs-review-toggle
  "c" #'cf-emacs-review-check
  "k" #'cf-emacs-review-cancel-check
  "l" #'cf-emacs-review-check-output
  "v" #'cf-emacs-review-preview
  "a" #'cf-emacs-review-apply
  "q" #'kill-current-buffer)

(define-derived-mode cf-emacs-review-mode special-mode "Edit Review"
  "Inspect snapshot edits.  Use SPC to toggle, a to apply and q to discard."
  (setq-local bidi-paragraph-direction 'left-to-right)
  (add-hook 'kill-buffer-hook #'cf-emacs-review--invalidate nil t)
  (add-hook 'change-major-mode-hook #'cf-emacs-review--invalidate nil t)
  (setq-local header-line-format
              '((:eval (format " [%s] " (cf-emacs-review-check-status)))
                "n/p Move  SPC Toggle  v View  c Check  k Stop  l Log  a Apply  q Quit")))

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
    (cf-emacs-review--invalidate)
    (aset cf-emacs-review--selected index include)
    (setq cf-emacs-review--tick (buffer-chars-modified-tick))
    (set-buffer-modified-p nil)))

(defun cf-emacs-review--batch ()
  "Collect included edits in descending order for either preview or commit."
  (cf-emacs-review--index)
  (let (batch)
    (cl-loop for edit across cf-emacs-review--edits
             for selected across cf-emacs-review--selected
             when selected do (push edit batch))
    batch))

(defun cf-emacs-review-snapshot ()
  "Return a detached snapshot with exactly the currently checked edits.
This remains available for inspection even when the proposal is stale."
  (cf-emacs--branch-batch cf-emacs-review--snapshot (cf-emacs-review--batch)))

(defvar-keymap cf-emacs-preview-mode-map
  :parent special-mode-map
  "q" #'cf-emacs-review-close-preview)

(define-derived-mode cf-emacs-preview-mode special-mode "Edit Preview"
  "Read a frozen selection from a proposal."
  (setq-local header-line-format " Frozen preview    q Return to review"))

(defun cf-emacs-review-preview ()
  "Show the full candidate at the current edit in a read-only buffer.
Each preview freezes the current selection.  Use q to return to review."
  (interactive)
  (let* ((index (cf-emacs-review--index))
         (offset (aref (aref cf-emacs-review--edits index) 0))
         (candidate (cf-emacs-review-snapshot))
         (name (format "*Preview %s*" (buffer-name)))
         (preview (generate-new-buffer name))
         ready)
    (unwind-protect
        (progn
          ;; Earlier checked edits shift the current edit in the candidate.
          (dotimes (i index)
            (when (aref cf-emacs-review--selected i)
              (pcase-let ((`[,a ,b ,text] (aref cf-emacs-review--edits i)))
                (cl-incf offset (+ (- a b) (length text))))))
          (with-current-buffer preview
            (buffer-disable-undo)
            (puthash preview
                     (internal--snapshot-load (cf-emacs--snapshot-storage candidate))
                     cf-emacs--snapshot-cache)
            (set-buffer-modified-p nil)
            (goto-char (1+ offset))
            (cf-emacs-preview-mode))
          (pop-to-buffer-same-window preview)
          (setq ready preview))
      (unless ready (kill-buffer preview)))))

(defun cf-emacs-review-close-preview ()
  "Close the frozen candidate."
  (interactive)
  (quit-window t))

(defun cf-emacs-review--invalidate ()
  "Forget the last result and retire any pending check before cancellation."
  (let ((process cf-emacs-review--process))
    (setq cf-emacs-review--process nil
          cf-emacs-review--result nil)
    (when (and process (process-live-p process)) (delete-process process))
    (force-mode-line-update)))

(defun cf-emacs-review-cancel-check ()
  "Stop checking the current proposal."
  (interactive)
  (unless cf-emacs-review--process (user-error "No check running"))
  (cf-emacs-review--invalidate)
  (message "Check cancelled"))

(defun cf-emacs-review-check-status ()
  "Return the status of the current proposal and its latest check."
  (cond
   ((not (and cf-emacs-review--snapshot
              (eq cf-emacs-review--tick (buffer-chars-modified-tick))
              (cf-emacs-snapshot-current-p cf-emacs-review--snapshot))) 'stale)
   (cf-emacs-review--process 'running)
   (t (or (plist-get cf-emacs-review--result :status) 'unchecked))))

(defun cf-emacs-review-check (command)
  "Run trusted local COMMAND on the selected candidate, without applying it.
COMMAND is a list of strings.  Interactively, double-quote arguments
containing spaces.  No shell expansion is performed.  The tool receives
all accessible text including unsaved changes.  See `cf-emacs-snapshot-check'."
  (interactive
   (list (split-string-and-unquote
          (read-string "Trusted stdin checker: "
                       (and cf-emacs-review--command
                            (combine-and-quote-strings cf-emacs-review--command))))))
  (when (eq (cf-emacs-review-check-status) 'stale)
    (user-error "Stale proposal"))
  (let ((review (current-buffer))
        (candidate (cf-emacs-review-snapshot)))
    (cf-emacs-review--invalidate)
    (setq cf-emacs-review--command (mapcar #'substring-no-properties command)
          cf-emacs-review--process
          (cf-emacs-snapshot-check
           candidate cf-emacs-review--command
           (lambda (process result)
             (when (buffer-live-p review)
               (with-current-buffer review
                 (when (eq process cf-emacs-review--process)
                   (setq cf-emacs-review--process nil
                         cf-emacs-review--result result)
                   (force-mode-line-update)
                   (message "%s: %s (l for output)" (buffer-name)
                            (cf-emacs-review-check-status))))))))
    (force-mode-line-update)
    cf-emacs-review--process))

(defun cf-emacs-review-check-output ()
  "Display the last check's bounded diagnostic output."
  (interactive)
  (unless cf-emacs-review--result (user-error "No completed check"))
  (let ((command (combine-and-quote-strings cf-emacs-review--command))
        (result cf-emacs-review--result)
        (status (cf-emacs-review-check-status)))
    (with-help-window "*Snapshot Check*"
      (princ (format "%s\n%s (%d)\n\n" command status (plist-get result :exit)))
      (princ (plist-get result :output))
      (when (plist-get result :truncated) (princ "\n[Output truncated]\n")))))

(defun cf-emacs-review-apply (&optional checked)
  "Apply included edits as one undo step and close this review on success.
With prefix CHECKED, require a passing check for this selection."
  (interactive "P")
  (when (and checked (not (eq (cf-emacs-review-check-status) 'passed)))
    (user-error "Current proposal has no passing check"))
  (let ((review (current-buffer))
        (inhibit-read-only nil)
        (batch (cf-emacs-review--batch)))
    (unless batch (user-error "No edits selected"))
    (cf-emacs--apply-batch cf-emacs-review--snapshot batch)
    (kill-buffer review)
    (message "Applied %d edits" (length batch))
    (length batch)))

(defun cf-emacs-review--quote (text)
  "Escape line breaks and controls in TEXT while retaining Unicode."
  (decode-coding-string (json-serialize text) 'utf-8-unix))

(defun cf-emacs-review--insert (snapshot index edit conflict)
  (pcase-let* ((`[,a ,b ,text] edit)
               (start (point))
               (line (cf-emacs-snapshot-line-at snapshot a))
               (bounds (cf-emacs-snapshot-line-range snapshot line))
               (left (max (car bounds) (- a 24)))
               (right (max b (min (cdr bounds) (+ b 24)))))
    (aset cf-emacs-review--positions index start)
    (insert (format "[%s] Line %d  [%d, %d)\n" (if conflict " " "x") (1+ line) a b))
    (when conflict
      (aset cf-emacs-review--selected index nil)
      (insert (propertize (format "Conflict   Original text  %s\n" (cf-emacs-review--quote conflict))
                          'face 'warning)))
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

(defun cf-emacs-review--open (snapshot batch &optional origin conflicts)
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
            (setq default-directory
                  (buffer-local-value 'default-directory (cf-emacs--snapshot-buffer snapshot)))
            (when origin
              (setq-local header-line-format
                          (list header-line-format "  " (propertize origin 'face 'shadow))))
            (setq cf-emacs-review--snapshot snapshot
                  cf-emacs-review--edits (vconcat (nreverse batch))
                  cf-emacs-review--positions (make-vector (length cf-emacs-review--edits) 0)
                  cf-emacs-review--selected (make-bool-vector (length cf-emacs-review--edits) t))
            (let ((inhibit-read-only t))
              (cl-loop for edit across cf-emacs-review--edits for i from 0
                       do (cf-emacs-review--insert snapshot i edit
                                                   (and conflicts (aref conflicts i)))))
            (goto-char (point-min))
            (set-buffer-modified-p nil)
            (setq cf-emacs-review--tick (buffer-chars-modified-tick)
                  ready review))
        (unless ready (kill-buffer review))))))

(defun cf-emacs-review-edits (snapshot edits &optional conflicts)
  "Return a review buffer for EDITS on SNAPSHOT, or 0 for no edits.
Use the same input format as `cf-emacs-apply-edits'.  Optional CONFLICTS
is a parallel vector of nil or original text for initially unchecked edits.
Display the returned buffer with `pop-to-buffer' to select and commit edits."
  (when (and conflicts
             (not (and (vectorp conflicts) (= (length conflicts) (length edits))
                       (seq-every-p (lambda (v) (or (null v) (stringp v))) conflicts))))
    (error "Expected one conflict annotation per edit"))
  (cf-emacs-review--open
   snapshot (internal--snapshot-prepare-edits edits (cf-emacs--snapshot-size snapshot))
   nil conflicts))

(provide 'cf-emacs-review)
;;; cf-emacs-review.el ends here
