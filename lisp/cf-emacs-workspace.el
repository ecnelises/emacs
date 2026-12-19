;;; cf-emacs-workspace.el --- Reviewed buffer transactions -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; A transaction is a list of (source-snapshot . descending-batch).
;; Freeze edits before displaying a summary.  Only the summary can
;; commit.  Each changed document holds the same inverse transaction.

;;; Code:
(require 'cf-emacs-review)

(declare-function internal--snapshot-match-block "editfns.c" (storage block before after))
(defvar-local cf-emacs-workspace--history nil)
(defvar-local cf-emacs-workspace--kind nil)
(defvar-local cf-emacs-workspace--guard nil)
(defvar cf-emacs-workspace--pending nil
  "Groups held until an overlapping transaction succeeds or rolls back.")
(defvar-local cf-emacs-workspace--proposals nil)
(defvar-local cf-emacs-workspace--tick nil)

(defun cf-emacs-workspace--forget (record)
  (pcase-dolist (`(,snapshot . ,_) record)
    (let ((buffer (cf-emacs--snapshot-buffer snapshot)))
      (when (and (buffer-live-p buffer)
                 (eq record (buffer-local-value 'cf-emacs-workspace--history buffer)))
        (with-current-buffer buffer
          (setq cf-emacs-workspace--history nil
                cf-emacs-workspace--kind nil
                cf-emacs-workspace--guard nil)
          (remove-hook 'after-change-functions #'cf-emacs-workspace--changed t)
          (remove-hook 'kill-buffer-hook #'cf-emacs-workspace--invalidate t)
          (remove-hook 'change-major-mode-hook #'cf-emacs-workspace--invalidate t))))))

(defun cf-emacs-workspace--invalidate ()
  (cf-emacs-workspace--forget cf-emacs-workspace--history))

(defun cf-emacs-workspace--changed (&rest _)
  ;; Fontification alone leaves the character tick unchanged.
  (let ((record cf-emacs-workspace--history))
    (when (and record (not (memq record cf-emacs-workspace--pending))
               (not (seq-some
                     (lambda (pair)
                       (let ((s (car pair)))
                         (and (eq (cf-emacs--snapshot-buffer s) (current-buffer))
                              (= (cf-emacs--snapshot-tick s) (buffer-chars-modified-tick)))))
                     record)))
      (cf-emacs-workspace--forget record))))

(defun cf-emacs-workspace--execute (proposals)
  "Hold existing inverses during PROPOSALS so failed edits can be retried."
  (let (records done)
    (dolist (entry proposals)
      (when-let* ((buffer (cf-emacs--snapshot-buffer (car entry)))
                  (record (buffer-local-value 'cf-emacs-workspace--history buffer)))
        (cl-pushnew record records :test #'eq)))
    ;; Never revalidate a group that was already stale before this attempt.
    (setq records
          (seq-filter
           (lambda (record)
             (and (seq-every-p (lambda (entry) (cf-emacs-snapshot-current-p (car entry)))
                               record)
                  (let ((guard (buffer-local-value
                                'cf-emacs-workspace--guard
                                (cf-emacs--snapshot-buffer (caar record)))))
                    (or (not guard) (ignore-errors (funcall guard) t)))))
           records))
    (let ((cf-emacs-workspace--pending (append records cf-emacs-workspace--pending)))
      (unwind-protect
          (prog1 (cf-emacs--apply-workspace proposals)
            (setq done t))
        (unless done
          (let ((inhibit-quit t))
            (dolist (record records)
              (unless (ignore-errors (cf-emacs-workspace--rolled-back record))
                (cf-emacs-workspace--forget record)))))))))

(defun cf-emacs-workspace--commit (proposals &optional kind guard)
  "Apply PROPOSALS and install one shared inverse of KIND.
Run GUARD with no argument to validate document identities before undo.
After a verified rollback call it with t to refresh document versions."
  (cf-emacs--workspace-check proposals)
  (let ((inverse (cl-loop for (snapshot . batch) in proposals
                          when batch collect (cf-emacs--inverse-batch snapshot batch))))
    (if (null inverse) 0
      (let* ((versions (cf-emacs-workspace--execute proposals))
             (record (cl-mapcar #'cons versions inverse))
             (inhibit-quit t))
        (dolist (s versions)
          (with-current-buffer (cf-emacs--snapshot-buffer s)
            (cf-emacs-workspace--invalidate)
            (setq cf-emacs-workspace--history record
                  cf-emacs-workspace--kind kind
                  cf-emacs-workspace--guard guard)
            (add-hook 'after-change-functions #'cf-emacs-workspace--changed nil t)
            (add-hook 'kill-buffer-hook #'cf-emacs-workspace--invalidate nil t)
            (add-hook 'change-major-mode-hook #'cf-emacs-workspace--invalidate nil t)))
        (length record)))))

(defun cf-emacs-workspace--rolled-back (record)
  "Refresh ticks after a failed transaction only if every original text survived."
  (let (versions)
    (when (cl-every
           (lambda (pair)
             (let* ((old (car pair)) (buffer (cf-emacs--snapshot-buffer old))
                    (size (cf-emacs--snapshot-size old)))
               (and (buffer-live-p buffer)
                    (eq record (buffer-local-value 'cf-emacs-workspace--history buffer))
                    (let ((new (cf-emacs-buffer-snapshot buffer)))
                      (push new versions)
                      (and (= (cf-emacs--snapshot-begin old) (cf-emacs--snapshot-begin new))
                           (= size (cf-emacs--snapshot-size new))
                           (= size (aref (internal--snapshot-match-block
                                          (cf-emacs--snapshot-storage old)
                                          (cf-emacs--snapshot-storage new) 0 0) 0)))))))
           record)
      (with-current-buffer (cf-emacs--snapshot-buffer (caar record))
        (when cf-emacs-workspace--guard (funcall cf-emacs-workspace--guard t)))
      (cl-mapc #'setcar record (nreverse versions))
      t)))

(defun cf-emacs-workspace-undo ()
  "Reverse the last grouped text transaction from any changed buffer.
All changed buffers must still match the committed versions.  Keep
ordinary buffer undo histories and leave files on disk untouched."
  (interactive)
  (let ((record (or cf-emacs-workspace--history (user-error "No workspace edit to undo"))))
    (dolist (pair record)
      (let ((buffer (cf-emacs--snapshot-buffer (car pair))))
        (unless (and (buffer-live-p buffer)
                     (eq record (buffer-local-value 'cf-emacs-workspace--history buffer)))
          (cf-emacs-workspace--forget record)
          (user-error "Workspace history changed"))))
    (cf-emacs--workspace-check record)
    (when cf-emacs-workspace--guard (funcall cf-emacs-workspace--guard))
    (cf-emacs-workspace--execute record)
    (cf-emacs-workspace--forget record)
    (message "Reversed edits in %d buffers" (length record))
    (length record)))

(defvar-keymap cf-emacs-workspace-mode-map
  :parent special-mode-map
  "RET" #'cf-emacs-workspace-inspect
  "a" #'cf-emacs-workspace-apply
  "q" #'kill-current-buffer)

(define-derived-mode cf-emacs-workspace-mode special-mode "Transaction"
  "Review all changed buffers as one transaction."
  (setq-local header-line-format " RET Inspect    a Apply all    q Discard"
              bidi-paragraph-direction 'left-to-right))

(defun cf-emacs-workspace--summary ()
  (unless (and cf-emacs-workspace--proposals
               (eq cf-emacs-workspace--tick (buffer-chars-modified-tick)))
    (user-error "Transaction summary changed"))
  cf-emacs-workspace--proposals)

(defun cf-emacs-workspace-inspect ()
  "Inspect the current buffer's proposed edits without applying any."
  (interactive)
  (let* ((entries (cf-emacs-workspace--summary))
         (index (get-text-property (point) 'cf-workspace-index))
         (pair (and index (nth index entries))))
    (unless (cdr pair) (user-error "Choose a changed buffer"))
    (let ((detail (cf-emacs-review--open (car pair) (copy-sequence (cdr pair)))))
      (with-current-buffer detail
        (setq cf-emacs-review--inspection-only t
              header-line-format " Transaction    n/p Move    d Detail    v Preview    q Return"))
      (pop-to-buffer-same-window detail))))

(defun cf-emacs-workspace-apply ()
  "Apply every reviewed edit together without saving any files."
  (interactive)
  (let ((count (cf-emacs-workspace--commit (cf-emacs-workspace--summary))))
    (kill-buffer (current-buffer))
    (message "Updated %d buffers.  M-x cf-emacs-workspace-undo reverses the group" count)
    count))

(defun cf-emacs-workspace--review (proposals name)
  "Open a single review of private PROPOSALS, or return 0 for no changes."
  (cf-emacs--workspace-check proposals)
  (if (not (seq-some #'cdr proposals)) 0
    (let ((summary (generate-new-buffer "*Transaction review*")) ready)
      (unwind-protect
          (with-current-buffer summary
            (cf-emacs-workspace-mode)
            (let ((inhibit-read-only t))
              (insert (format "%s    %d buffers    No files will be saved.\n\n"
                              (cf-emacs-review--quote name) (length proposals)))
              (cl-loop for (snapshot . batch) in proposals for index from 0 do
                       (insert (propertize
                                (format "%9s    %s\n"
                                        (if batch (length batch) "unchanged")
                                        (cf-emacs-review--quote
                                         (buffer-name (cf-emacs--snapshot-buffer snapshot))))
                                'cf-workspace-index index))))
            (goto-char (point-min))
            (forward-line 2)
            (set-buffer-modified-p nil)
            (setq cf-emacs-workspace--proposals proposals
                  cf-emacs-workspace--tick (buffer-chars-modified-tick)
                  ready summary))
        (unless ready (kill-buffer summary))))))

(defun cf-emacs-workspace-edit (entries &optional direct)
  "Freeze ENTRIES and return one transaction review, or 0 for no changes.
Each entry is a (SNAPSHOT . EDITS) pair.  EDITS follows `cf-emacs-apply-edits'.
Empty edit vectors are version dependencies.  With DIRECT non-nil apply
immediately and return the number of changed buffers."
  (let ((proposals
         (mapcar (pcase-lambda (`(,snapshot . ,edits))
                   (cons snapshot (internal--snapshot-prepare-edits
                                   edits (cf-emacs--snapshot-size snapshot))))
                 entries)))
    (if direct (cf-emacs-workspace--commit proposals)
      (cf-emacs-workspace--review proposals "Workspace edits"))))

(provide 'cf-emacs-workspace)
;;; cf-emacs-workspace.el ends here
