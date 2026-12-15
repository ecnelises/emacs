;;; cf-emacs-recover.el --- Recover detached range drafts -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Reopen the range and optionally its neighbors.  Compare to a common
;; base locally, then review changes against a fresh, undoable draft.

;;; Code:

(require 'cf-emacs-remote)
(require 'cf-emacs-review)

(declare-function internal--region-changes "editfns.c" (source))

(defvar-local cf-emacs-recover--relocate nil)
(defconst cf-emacs-recover--anchor-length 32)

(defun cf-emacs-remote-recover (&optional relocate)
  "Reopen this detached draft's original range in an independent viewer.
With prefix argument RELOCATE, include adjacent pages to locate a
shifted range by its original first and last 32 characters.
After loading, use m to review recovery.  The local draft stays here."
  (interactive "P")
  (unless (cf-emacs-capability-p 'page-recovery)
    (user-error "Page recovery unavailable"))
  (unless (and cf-emacs-remote--origin (not (cf-emacs-remote--attached-p)))
    (user-error "Expected a detached page draft"))
  (let* ((origin cf-emacs-remote--origin)
         (source (current-buffer))
         (page (cf-emacs-remote--origin-page origin))
         (width (cf-emacs-remote--origin-width origin))
         (before (if (and relocate (> page 0)) 1 0))
         (span (+ width before (if relocate 1 0)))
         (_ (when (> span cf-emacs-remote--max-width)
              (user-error "Recovery with adjacent pages exceeds the eight-page limit")))
         (reader (cf-emacs-remote--open-frame
                  (cf-emacs-remote--origin-command origin)
                  (cf-emacs-remote--origin-opening origin)
                  (- page before) span
                  (format "recovery for %s" (buffer-name))
                  (cf-emacs-remote--origin-target origin)
                  (cf-emacs-remote--origin-host origin))))
    (with-current-buffer reader
      (setq cf-emacs-remote--recover-from source
            cf-emacs-recover--relocate relocate))
    (when (called-interactively-p 'any) (pop-to-buffer reader))
    reader))

(defun cf-emacs-recover--changes (text side)
  "Tag the changes from the current base buffer to TEXT with SIDE."
  (let ((ranges (internal--region-changes text)))
    (when (eq ranges t)
      (user-error "Too many differences to recover safely. Compare the drafts manually"))
    (mapcar (lambda (range) (cons side range)) ranges)))

(defun cf-emacs-recover--plan (base local disk &optional local-runs)
  "Return (EDITS . CONFLICTS) relative to DISK for a three-way review.
LOCAL-RUNS can supply known tagged changes from BASE to LOCAL.
Coalesce touching changes, including insertions at the same offset.
Keep edits from DISK unless an explicitly selected conflict replaces them."
  (let ((runs
         (with-temp-buffer
           (insert base)
           (sort (nconc (or local-runs (cf-emacs-recover--changes local 'local))
                        (cf-emacs-recover--changes disk 'disk))
                 (lambda (a b) (< (aref (cdr a) 0) (aref (cdr b) 0))))))
        (local-shift 0) (disk-shift 0) edits conflicts)
    (while runs
      (let* ((start (aref (cdar runs) 0))
             (end start)
             (left (+ start local-shift))
             (right (+ start disk-shift))
             ours theirs)
        ;; Each run reports absolute ends in the base and new text.
        ;; Their difference includes every earlier shift on that side.
        (while (and runs (<= (aref (cdar runs) 0) end))
          (pcase-let ((`(,side . [,_ ,old-end ,_ ,new-end]) (pop runs)))
            (setq end (max end old-end))
            (if (eq side 'local)
                (setq ours t local-shift (- new-end old-end))
              (setq theirs t disk-shift (- new-end old-end)))))
        (when ours
          (let ((replacement (substring local left (+ end local-shift)))
                (stop (+ end disk-shift)))
            (unless (equal replacement (substring disk right stop))
              (push (vector right stop replacement) edits)
              (push (and theirs (substring base start end)) conflicts))))))
    (cons (vconcat (nreverse edits)) (vconcat (nreverse conflicts)))))

(defun cf-emacs-recover--check-range (origin bytes)
  "Reject changes to clipped offsets where the original slice could shift."
  (let* ((start (cf-emacs-remote--origin-start origin))
         (size (cf-emacs-remote--origin-size origin))
         (base (cf-emacs-remote--origin-bytes origin)))
    (unless (and (= start cf-emacs-remote--start)
                 (= cf-emacs-remote--page (cf-emacs-remote--origin-page origin))
                 (= cf-emacs-remote--width (cf-emacs-remote--origin-width origin))
                 (or (and (zerop start) (= (length base) size)
                          (= (length bytes) cf-emacs-remote--size))
                     (and (= size cf-emacs-remote--size)
                          (= (length base) (length bytes)))))
      (user-error "Page boundaries changed. Compare the ranges manually"))))

(defun cf-emacs-recover--unique (anchor text)
  "Return the sole exact offset of ANCHOR in TEXT, counting overlaps."
  (let ((at (string-search anchor text)))
    (unless at (user-error "Original boundary missing from nearby pages"))
    (when (string-search anchor text (1+ at))
      (user-error "Original boundary repeated in nearby pages"))
    at))

(defun cf-emacs-recover--relocated-plan (base local disk)
  "Compare BASE and LOCAL to a uniquely bounded slice of DISK."
  (let ((n cf-emacs-recover--anchor-length))
    (when (< (length base) (* 2 n))
      (user-error "Original range too short for two independent boundaries"))
    (let ((start (cf-emacs-recover--unique (substring base 0 n) disk))
          (last (cf-emacs-recover--unique (substring base (- n)) disk)))
      (when (> (+ start n) last)
        (user-error "Original boundaries overlap or changed order"))
      ;; Diff only the matched text.  The review and subsequent save use
      ;; the entire fresh window, with offsets in characters throughout.
      (let ((plan (cf-emacs-recover--plan base local (substring disk start (+ last n)))))
        (seq-doseq (edit (car plan))
          (cl-incf (aref edit 0) start)
          (cl-incf (aref edit 1) start))
        plan))))

(defun cf-emacs-remote-merge ()
  "Review a detached draft against this freshly loaded file range.
Use SPC to select conflicts and a to apply selected edits to the new
draft.  No edits are sent to the helper.  Return the review or zero."
  (interactive)
  (let ((source cf-emacs-remote--recover-from))
    (unless (and (buffer-live-p source) cf-emacs-remote--process
                 (not cf-emacs-remote--pending) (= cf-emacs-remote--revision 1)
                 (not (buffer-modified-p)))
      (user-error "Expected a loaded recovery range"))
    (let* ((origin (buffer-local-value 'cf-emacs-remote--origin source))
           (bytes (cf-emacs-remote--cached cf-emacs-remote--page cf-emacs-remote--width))
           (local (with-current-buffer source
                    (unless (and origin (not buffer-file-name) enable-multibyte-characters
                                 (not (buffer-narrowed-p))
                                 (<= (buffer-size) cf-emacs-remote--draft-limit))
                      (user-error "Expected an intact detached draft"))
                    (cf-emacs--unicode-text
                     (buffer-substring-no-properties (point-min) (point-max))))))
      (unless cf-emacs-recover--relocate
        (cf-emacs-recover--check-range origin bytes))
      (let* ((base (decode-coding-string (cf-emacs-remote--origin-bytes origin) 'utf-8-unix))
             (plan (if cf-emacs-recover--relocate
                       (cf-emacs-recover--relocated-plan base local cf-emacs-remote--head)
                     (cf-emacs-recover--plan base local cf-emacs-remote--head)))
             (draft (cf-emacs-remote-edit))
             (review
              (with-current-buffer draft
                (unless (and (cf-emacs-remote--attached-p)
                             (cf-emacs-remote--draft-matches
                              (buffer-local-value 'cf-emacs-remote--head cf-emacs-remote--reader)))
                  (user-error "Recovery draft has local changes"))
                (cf-emacs-review-edits (cf-emacs-buffer-snapshot) (car plan) (cdr plan)))))
        (when (called-interactively-p 'any)
          (pop-to-buffer draft)
          (if (bufferp review)
              (pop-to-buffer review)
            (message "No local changes remain to recover")))
        review))))

(provide 'cf-emacs-recover)
;;; cf-emacs-recover.el ends here
