;;; cf-emacs-review.el --- Review versioned text edits -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Review frozen edits without changing the source buffer or its undo list.
;; Every range refers to the same accessible snapshot.

;;; Code:

(require 'cf-emacs-snapshot)
(require 'cf-emacs-check)
(require 'diff-mode)

(declare-function internal--snapshot-length "editfns.c" (storage))
(declare-function internal--snapshot-load "editfns.c" (fragment))

(defvar-local cf-emacs-review--inspection-only nil)
(defvar-local cf-emacs-review--snapshot nil)
(defvar-local cf-emacs-review--edits nil)
(defvar-local cf-emacs-review--selected nil)
(defconst cf-emacs-review--page-size 100)
(defvar-local cf-emacs-review--page-start 0)
(defvar-local cf-emacs-review--positions nil)
(defvar-local cf-emacs-review--conflicts nil)
(defvar-local cf-emacs-review--tick nil)
(defvar-local cf-emacs-review--process nil)
(defvar-local cf-emacs-review--command nil)
(defvar-local cf-emacs-review--result nil)

(defvar-keymap cf-emacs-review-mode-map
  :parent special-mode-map
  "n" #'cf-emacs-review-next
  "p" #'cf-emacs-review-previous
  "]" #'cf-emacs-review-next-page
  "[" #'cf-emacs-review-previous-page
  "j" #'cf-emacs-review-jump
  "C" #'cf-emacs-review-next-conflict
  "SPC" #'cf-emacs-review-toggle
  "c" #'cf-emacs-review-check
  "k" #'cf-emacs-review-cancel-check
  "l" #'cf-emacs-review-check-output
  "d" #'cf-emacs-review-detail
  "v" #'cf-emacs-review-preview
  "a" #'cf-emacs-review-apply
  "q" #'kill-current-buffer)

(define-derived-mode cf-emacs-review-mode special-mode "Edit Review"
  "Inspect snapshot edits.  Use SPC to toggle and q to discard.
Use [ and ] to change pages and j to jump to an edit by number.
Use d to inspect one edit in full, including any conflict text.
The a command applies all checked edits across all pages."
  (setq-local bidi-paragraph-direction 'left-to-right)
  (add-hook 'kill-buffer-hook #'cf-emacs-review--invalidate nil t)
  (add-hook 'change-major-mode-hook #'cf-emacs-review--invalidate nil t)
  (setq-local header-line-format
              '((:eval (format " [%s] " (cf-emacs-review-check-status)))
                (:eval (cf-emacs-review--page-label))
                "n/p Move  SPC Toggle  d Detail  v View  c Check  k Stop  l Log  q Quit")))

(defun cf-emacs-review--page-label ()
  "Show the visible range and the scope of the global selection."
  (let ((count (length cf-emacs-review--edits)))
    (concat
     (if (> count cf-emacs-review--page-size)
         (format "%d-%d/%d  a Apply %d across all pages  [/] Page  j Jump  "
                 (1+ cf-emacs-review--page-start)
                 (+ cf-emacs-review--page-start (length cf-emacs-review--positions))
                 count (bool-vector-count-population cf-emacs-review--selected))
       "a Apply  ")
     (when cf-emacs-review--conflicts "C Conflict  "))))

(defun cf-emacs-review--index ()
  (unless (and cf-emacs-review--snapshot
               (eq cf-emacs-review--tick (buffer-chars-modified-tick)))
    (user-error "Review changed, request a new proposal"))
  (or (get-text-property (point) 'cf-review-index)
      (get-text-property (max (point-min) (1- (point))) 'cf-review-index)
      (user-error "No edit here")))

(defun cf-emacs-review--position (index)
  (aref cf-emacs-review--positions (- index cf-emacs-review--page-start)))

(defun cf-emacs-review--goto (target)
  "Move to zero-based TARGET, rendering its page if necessary."
  (unless (and (natnump target) (< target (length cf-emacs-review--edits)))
    (user-error "No such edit"))
  (let ((start (- target (% target cf-emacs-review--page-size))))
    (unless (= start cf-emacs-review--page-start)
      (cf-emacs-review--render start)))
  (goto-char (cf-emacs-review--position target)))

(defun cf-emacs-review--move (delta)
  (cf-emacs-review--goto (+ (cf-emacs-review--index) delta)))

(defun cf-emacs-review-jump (number)
  "Go to edit NUMBER, counting from one across all pages."
  (interactive (list (read-number "Edit number: " (1+ (cf-emacs-review--index)))))
  (cf-emacs-review--index)
  (cf-emacs-review--goto (1- number)))

(defun cf-emacs-review-next-conflict ()
  "Go to the next conflict on any page, wrapping at the end."
  (interactive)
  (let* ((index (cf-emacs-review--index))
         (conflicts cf-emacs-review--conflicts)
         (next (and conflicts
                    (or (cl-position-if #'identity conflicts :start (1+ index))
                        (cl-position-if #'identity conflicts :end (1+ index))))))
    (unless next (user-error "No conflicts"))
    (cf-emacs-review--goto next)))

(defun cf-emacs-review-next-page ()
  "Go to the first edit on the next page."
  (interactive)
  (cf-emacs-review--index)
  (cf-emacs-review--goto (+ cf-emacs-review--page-start cf-emacs-review--page-size)))

(defun cf-emacs-review-previous-page ()
  "Go to the first edit on the previous page."
  (interactive)
  (cf-emacs-review--index)
  (cf-emacs-review--goto (- cf-emacs-review--page-start cf-emacs-review--page-size)))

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
  (when cf-emacs-review--inspection-only (user-error "Review the whole rename together"))
  (let* ((index (cf-emacs-review--index))
         (include (not (aref cf-emacs-review--selected index)))
         (inhibit-read-only t))
    (save-excursion
      (goto-char (cf-emacs-review--position index))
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

(defun cf-emacs-review--length (text)
  "Count characters in a replacement string or frozen fragment."
  (if (stringp text) (length text) (internal--snapshot-length text)))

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
                (cl-incf offset (+ (- a b) (cf-emacs-review--length text))))))
          (with-current-buffer preview
            (buffer-disable-undo)
            (internal--snapshot-load (cf-emacs--snapshot-storage candidate))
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
  "Apply checked edits across all pages as one undo step and close on success.
With prefix CHECKED, require a passing check for this selection."
  (interactive "P")
  (when cf-emacs-review--inspection-only (user-error "Apply from the rename summary"))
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

(defconst cf-emacs-review--edge 128
  "Characters retained at each end of a long field in the overview.")

(defun cf-emacs-review--field (source a b prefix suffix full)
  "Quote SOURCE from A to B with context, sampling the ends unless FULL.
SOURCE can be a string or a snapshot.  Keep omission notices outside
the quotes so they cannot be mistaken for literal replacement text."
  (let ((edge cf-emacs-review--edge))
    (if (or full (<= (- b a) (* 2 edge)))
        ;; Strings are complete replacement or conflict fields.
        (cf-emacs-review--quote
         (concat prefix (if (stringp source) source (cf-emacs-snapshot-text source a b))
                 suffix))
      (let ((head (if (stringp source) (substring-no-properties source a (+ a edge))
                    (cf-emacs-snapshot-text source a (+ a edge))))
            (tail (if (stringp source) (substring-no-properties source (- b edge) b)
                    (cf-emacs-snapshot-text source (- b edge) b))))
        (format "%s … [%d chars omitted, d for full text] … %s"
                (cf-emacs-review--quote (concat prefix head))
                (- b a (* 2 edge))
                (cf-emacs-review--quote (concat tail suffix)))))))

(defun cf-emacs-review--insert (snapshot index edit conflict selected &optional full)
  (pcase-let* ((`[,a ,b ,text] edit)
               (size (cf-emacs-review--length text))
               (replacement (if (stringp text) text
                              (cf-emacs--snapshot-create :size size :storage text)))
               (start (point))
               (line (cf-emacs-snapshot-line-at snapshot a))
               (bounds (cf-emacs-snapshot-line-range snapshot line))
               (left (max (car bounds) (- a 24)))
               (right (max b (min (cdr bounds) (+ b 24)))))
    (insert (format "[%s] Line %d  [%d, %d)\n"
                    (if selected "x" " ")
                    (1+ line) a b))
    (when conflict
      (insert (propertize
               (concat "Conflict   Original text  "
                       (cf-emacs-review--field conflict 0 (length conflict) nil nil full)
                       "\n")
               'face 'warning)))
    (let ((prefix (cf-emacs-snapshot-text snapshot left a))
          (suffix (cf-emacs-snapshot-text snapshot b right)))
      (insert (propertize
               (concat "- " (cf-emacs-review--field snapshot a b prefix suffix full) "\n")
               'face 'diff-removed)
              (propertize
               (concat "+ " (cf-emacs-review--field replacement 0 size prefix suffix full)
                       "\n")
               'face 'diff-added)))
    (put-text-property start (point) 'cf-review-index index)))

(defun cf-emacs-review-detail ()
  "Show the complete quoted rows for this edit.  Use q to return."
  (interactive)
  (let* ((index (cf-emacs-review--index))
         (snapshot cf-emacs-review--snapshot)
         (edit (aref cf-emacs-review--edits index))
         (conflict (and cf-emacs-review--conflicts (aref cf-emacs-review--conflicts index)))
         (selected (aref cf-emacs-review--selected index))
         (detail (generate-new-buffer (format "*Edit %d %s*" (1+ index) (buffer-name))))
         ready)
    (unwind-protect
        (progn
          (with-current-buffer detail
            (buffer-disable-undo)
            (cf-emacs-review--insert snapshot index edit conflict selected t)
            (goto-char (point-min))
            (set-buffer-modified-p nil)
            (cf-emacs-preview-mode)
            (setq-local bidi-paragraph-direction 'left-to-right
                        header-line-format " Full edit at time of opening    q Return to review"))
          (pop-to-buffer-same-window detail)
          (setq ready detail))
      (unless ready (kill-buffer detail)))))

(defun cf-emacs-review--render (start)
  "Render one page beginning at START without changing selection or checks."
  (let ((inhibit-read-only t)
        (end (min (length cf-emacs-review--edits) (+ start cf-emacs-review--page-size))))
    (erase-buffer)
    (setq cf-emacs-review--page-start start
          cf-emacs-review--positions (make-vector (- end start) 0))
    (cl-loop for i from start below end
             do (aset cf-emacs-review--positions (- i start) (point))
                (cf-emacs-review--insert cf-emacs-review--snapshot i
                                         (aref cf-emacs-review--edits i)
                                         (and cf-emacs-review--conflicts
                                              (aref cf-emacs-review--conflicts i))
                                         (aref cf-emacs-review--selected i)))
    (goto-char (point-min))
    (set-buffer-modified-p nil)
    (setq cf-emacs-review--tick (buffer-chars-modified-tick))
    (force-mode-line-update)))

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
                  cf-emacs-review--selected (make-bool-vector (length cf-emacs-review--edits) t))
            ;; Hidden conflicts must be unchecked before the first preview
            ;; or commit.  Freeze their labels for later page visits.
            (when (and conflicts (seq-some #'identity conflicts))
              (setq cf-emacs-review--conflicts (make-vector (length conflicts) nil))
              (cl-loop for text across conflicts for i from 0 when text do
                       (aset cf-emacs-review--conflicts i (substring-no-properties text))
                       (aset cf-emacs-review--selected i nil)))
            (cf-emacs-review--render 0)
            (setq ready review))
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
