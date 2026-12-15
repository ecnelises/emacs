;;; cf-emacs-page-peer.el --- Review peer changes on live page drafts -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'cf-emacs-recover)
(require 'cf-emacs-peer-rpc)

(defun cf-emacs-page-peer--check (draft)
  "Require a complete attached DRAFT at launch and at submission."
  (unless (buffer-live-p draft) (user-error "Page draft closed"))
  (with-current-buffer draft
    (unless (and (derived-mode-p 'cf-emacs-remote-draft-mode)
                 (cf-emacs-remote--attached-p) (not buffer-file-name)
                 enable-multibyte-characters (not (buffer-narrowed-p))
                 (<= (buffer-size) cf-emacs-remote--draft-limit))
      (user-error "Expected a complete attached page draft"))))

(defun cf-emacs-page-peer--runs (batch)
  "Convert descending peer BATCH into base and branch intervals.
Use the rope's provenance so repeated text retains the peer's offsets."
  (when (> (length batch) 512) (user-error "Too many peer edits to merge"))
  (let ((shift 0) runs)
    (pcase-dolist (`[,start ,end ,text] (reverse batch))
      (let* ((from (+ start shift)) (to (+ from (length text))))
        (push (cons 'local (vector start end from to)) runs)
        (setq shift (- to end))))
    runs))

(defun cf-emacs-page-peer--review (peer revision)
  "Review PEER at REVISION against the draft as it stands on submission."
  (let* ((base (cf-emacs-peer--base peer))
         (draft (cf-emacs--snapshot-buffer base))
         (state (cf-emacs-peer--expect peer revision))
         (branch (cf-emacs-peer--state-snapshot state)))
    (cf-emacs-page-peer--check draft)
    (when (> (cf-emacs--snapshot-size branch) cf-emacs-remote--draft-limit)
      (user-error "Peer proposal exceeds the page character limit"))
    (if (cf-emacs-snapshot-current-p base)
        (cf-emacs-peer-review peer revision)
      (let ((batch (cf-emacs-peer--changes base state)))
        (if (null batch) 0
          (let* ((current (cf-emacs-buffer-snapshot draft))
                 (plan (cf-emacs-recover--plan
                        (cf-emacs-snapshot-text base)
                        (cf-emacs-snapshot-text branch)
                        (cf-emacs-snapshot-text current)
                        (cf-emacs-page-peer--runs batch))))
            (cf-emacs-review--open
             current (nreverse (append (car plan) nil))
             (format "%s r%d merged" (cf-emacs-peer--name peer) revision)
             (cdr plan))))))))

(defun cf-emacs-remote-peer (command &optional drafts callback)
  "Run trusted local COMMAND on a private branch of this page draft.
COMMAND is an argument list as in `cf-emacs-peer-run'.  The program
may read the whole draft, including unsaved changes.  A prefix argument
compares two alternatives on this draft.  In Lisp, supply a vector
DRAFTS for protocol v2 and CALLBACK as in `cf-emacs-peer-run-many'.
Return the child process.  Concurrent typing is included in the review
base.  Conflicting changes start unchecked.  No sync or save is sent."
  (interactive
   (list (split-string-and-unquote
          (read-string (if current-prefix-arg "Trusted local v2 peer: "
                         "Trusted local peer: ")))
         (and current-prefix-arg (vector (current-buffer) (current-buffer)))))
  (unless (cf-emacs-capability-p 'page-peer) (user-error "Page peers unavailable"))
  (let ((buffers (or drafts (vector (current-buffer)))))
    (unless (and (vectorp buffers) (<= 1 (length buffers) 16))
      (user-error "Expected 1 to 16 page drafts"))
    (mapc #'cf-emacs-page-peer--check buffers)
    (cf-emacs-rpc--start command buffers callback (and drafts t)
                         #'cf-emacs-page-peer--review)))

(provide 'cf-emacs-page-peer)
;;; cf-emacs-page-peer.el ends here
