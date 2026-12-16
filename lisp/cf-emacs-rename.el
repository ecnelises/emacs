;;; cf-emacs-rename.el --- Review a workspace rename -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Resolve server URIs only against documents already synchronized when
;; the request was made.  No server-supplied path is opened or saved.

;;; Code:

(require 'cf-emacs-eglot)

(cl-defstruct cf-emacs-rename--doc buffer uri file version tick)
(defvar-local cf-emacs-rename--server nil)
(defvar-local cf-emacs-rename--origin nil)
(defvar-local cf-emacs-rename--proposals nil)
(defvar-local cf-emacs-rename--tick nil)
(defvar-local cf-emacs-rename--undo-tick nil)
(defvar-local cf-emacs-rename--undo nil
  "Shared (SERVER . ENTRIES) for the last reviewed rename in this buffer.
Each entry holds the post-rename document identity and inverse edits.")

(defun cf-emacs-rename--capture ()
  (make-cf-emacs-rename--doc
   :buffer (current-buffer) :uri (plist-get (eglot--TextDocumentIdentifier) :uri)
   :file buffer-file-name :version eglot--docver :tick (buffer-chars-modified-tick)))

(defun cf-emacs-rename--check (server doc)
  (unless (and doc (buffer-live-p (cf-emacs-rename--doc-buffer doc))
               (with-current-buffer (cf-emacs-rename--doc-buffer doc)
                 (and (eq server (eglot-current-server))
                      (>= eglot--docver 0)
                      (not (buffer-narrowed-p))
                      (equal doc (cf-emacs-rename--capture)))))
    (user-error "Rename target changed, closed or narrowed")))

(defun cf-emacs-rename--changes (reply)
  "Return (URI VERSION EDITS) triples for a text-only workspace REPLY."
  (when (or (plist-get reply :changeAnnotations)
            (and (plist-get reply :changes) (plist-get reply :documentChanges)))
    (error "Unsupported annotated or ambiguous workspace edit"))
  (if-let* ((documents (plist-get reply :documentChanges)))
      (mapcar (lambda (entry)
                (when (plist-member entry :kind)
                  (error "File operations cannot be reviewed as text edits"))
                (let ((id (plist-get entry :textDocument)))
                  (list (plist-get id :uri) (plist-get id :version)
                        (plist-get entry :edits))))
              documents)
    (cl-loop for (key edits) on (plist-get reply :changes) by #'cddr
             collect (list (if (keywordp key) (substring (symbol-name key) 1) key)
                           nil edits))))

(defun cf-emacs-rename--prepare (server documents reply)
  "Resolve all edits or reject the entire REPLY before displaying any."
  (let (seen proposals)
    (pcase-dolist (`(,uri ,version ,edits) (cf-emacs-rename--changes reply))
      (let ((doc (gethash uri documents)))
        (unless doc (user-error "Open this document in Eglot and retry: %s" uri))
        (cf-emacs-rename--check server doc)
        (when (memq doc seen) (error "Duplicate rename target"))
        (push doc seen)
        (when (and version (not (equal version (cf-emacs-rename--doc-version doc))))
          (user-error "Outdated rename target: %s" uri))
        (unless (and (vectorp edits)
                     (not (seq-some (lambda (e) (plist-member e :annotationId)) edits)))
          (error "Expected unannotated text edits"))
        (with-current-buffer (cf-emacs-rename--doc-buffer doc)
          (when (save-match-data
                  (save-excursion (goto-char (point-min)) (search-forward "\r" nil t)))
            (user-error "Decode CR line endings before renaming"))
          (let* ((s (cf-emacs-buffer-snapshot))
                 (batch (cf-emacs-eglot--batch s (cf-emacs-eglot--encoding) edits)))
            (when batch (push (list doc s batch) proposals))))))
    (nreverse proposals)))

(defvar-keymap cf-emacs-rename-mode-map
  :parent special-mode-map
  "RET" #'cf-emacs-rename-inspect
  "a" #'cf-emacs-rename-apply
  "q" #'kill-current-buffer)

(define-derived-mode cf-emacs-rename-mode special-mode "Rename"
  "Inspect documents with RET, apply the entire rename with a, or discard with q."
  (setq-local header-line-format " RET Inspect    a Apply all documents    q Discard"
              bidi-paragraph-direction 'left-to-right))

(defun cf-emacs-rename--open (server proposals name &optional origin)
  (if (null proposals)
      (message "No rename edits")
    (let ((review (generate-new-buffer "*Rename review*")))
      (with-current-buffer review
        (cf-emacs-rename-mode)
        (setq cf-emacs-rename--server server
              cf-emacs-rename--proposals proposals
              cf-emacs-rename--origin origin)
        (let ((inhibit-read-only t))
          (insert (format "Rename to %s in %d documents.  No files will be saved.\n\n"
                          (cf-emacs-review--quote name) (length proposals)))
          (cl-loop for proposal in proposals for index from 0 do
            (insert (propertize
                     (format "%6d  %s\n" (length (nth 2 proposal))
                             (cf-emacs-review--quote (cf-emacs-rename--doc-file (car proposal))))
                     'cf-rename-index index))))
        (goto-char (point-min))
        (forward-line 2)
        (set-buffer-modified-p nil)
        (setq cf-emacs-rename--tick (buffer-chars-modified-tick)))
      review)))

(defun cf-emacs-rename-inspect ()
  "Open the current document's read-only edit list."
  (interactive)
  (pcase-let* ((index (or (get-text-property (point) 'cf-rename-index)
                          (user-error "Choose a document")))
               (`(,_ ,snapshot ,batch) (nth index cf-emacs-rename--proposals))
               (detail (cf-emacs-review--open snapshot (copy-sequence batch))))
    (with-current-buffer detail
      (setq cf-emacs-review--inspection-only t
            header-line-format " Rename    n/p Move    d Detail    v Preview    q Return"))
    (pop-to-buffer-same-window detail)))

(defun cf-emacs-rename--commit (server proposals)
  "Commit PROPOSALS and resynchronize SERVER after any rollback."
  (let ((inhibit-read-only nil) done)
    ;; Fail ordinary preflight checks before touching Eglot state so the
    ;; same transaction can be retried after removing a read-only flag.
    (pcase-dolist (`(,doc ,_ ,_) proposals)
      (cf-emacs-rename--check server doc)
      (with-current-buffer (cf-emacs-rename--doc-buffer doc)
        (barf-if-buffer-read-only)
        (when (eq buffer-undo-list t) (user-error "Undo disabled"))))
    (unwind-protect
        (progn
          (cf-emacs--apply-workspace
           (mapcar (pcase-lambda (`(,_ ,snapshot ,batch)) (cons snapshot batch)) proposals))
          (setq done t))
      ;; Rollback suppresses modification hooks.  Force full sync before
      ;; the next request instead of sending partial incremental changes.
      (unless done
        (pcase-dolist (`(,doc ,_ ,_) proposals)
          (when (buffer-live-p (cf-emacs-rename--doc-buffer doc))
            (with-current-buffer (cf-emacs-rename--doc-buffer doc)
              (when (eq server (eglot-current-server))
                (cl-incf eglot--docver)
                (setq eglot--recent-changes :emacs-messup)))))))))

(defun cf-emacs-rename--inverse (proposal)
  "Return the document and descending edits that reverse PROPOSAL.
Read original text before any change hooks run.  Ascending traversal
accounts for shifts and preserves ordering for adjacent deletions."
  (pcase-let ((`(,doc ,snapshot ,batch) proposal)
              (shift 0) (inverse nil))
    (pcase-dolist (`[,a ,b ,text] (reverse batch))
      (let ((start (+ a shift)))
        (push (vector start (+ start (length text))
                      (cf-emacs-snapshot-text snapshot a b))
              inverse)
        (cl-incf shift (+ (- a b) (length text)))))
    (cons (copy-cf-emacs-rename--doc doc) inverse)))

(defun cf-emacs-rename--invalidate (&rest _)
  "Drop the shared inverse on text changes, closure or a change of server."
  (cf-emacs-rename--forget cf-emacs-rename--undo))

(defun cf-emacs-rename--text-changed (&rest _)
  "Ignore fontification that does not change the character tick."
  (unless (eq cf-emacs-rename--undo-tick (buffer-chars-modified-tick))
    (cf-emacs-rename--invalidate)))

(defun cf-emacs-rename--forget (record)
  "Release RECORD in all participants, preserving newer renames."
  (dolist (entry (cdr record))
    (let ((buffer (cf-emacs-rename--doc-buffer (car entry))))
      (when (and (buffer-live-p buffer)
                 (eq record (buffer-local-value 'cf-emacs-rename--undo buffer)))
        (with-current-buffer buffer
          (setq cf-emacs-rename--undo nil cf-emacs-rename--undo-tick nil)
          (remove-hook 'after-change-functions #'cf-emacs-rename--text-changed t)
          (remove-hook 'kill-buffer-hook #'cf-emacs-rename--invalidate t)
          (remove-hook 'eglot-managed-mode-hook #'cf-emacs-rename--invalidate t))))))

(defun cf-emacs-rename-apply ()
  "Apply all documents together, without writing files."
  (interactive)
  (unless (eq cf-emacs-rename--tick (buffer-chars-modified-tick))
    (user-error "Rename summary changed"))
  (let* ((server cf-emacs-rename--server)
         (proposals cf-emacs-rename--proposals)
         (record (cons server (mapcar #'cf-emacs-rename--inverse proposals))))
    (when cf-emacs-rename--origin (cf-emacs-rename--check server cf-emacs-rename--origin))
    (cf-emacs-rename--commit server proposals)
    (dolist (entry (cdr record))
      (let ((doc (car entry)))
        (with-current-buffer (cf-emacs-rename--doc-buffer doc)
          (cf-emacs-rename--forget cf-emacs-rename--undo)
          (setf (cf-emacs-rename--doc-version doc) eglot--docver
                (cf-emacs-rename--doc-tick doc) (buffer-chars-modified-tick))
          (setq cf-emacs-rename--undo record
                cf-emacs-rename--undo-tick (buffer-chars-modified-tick))
          (add-hook 'after-change-functions #'cf-emacs-rename--text-changed nil t)
          (add-hook 'kill-buffer-hook #'cf-emacs-rename--invalidate nil t)
          (add-hook 'eglot-managed-mode-hook #'cf-emacs-rename--invalidate nil t))))
    (kill-buffer (current-buffer))
    (message "Renamed in %d buffers.  M-x eglot-rename-undo reverses the group."
             (length proposals))))

(defun eglot-rename-undo ()
  "Reverse the last reviewed rename from any participating buffer.
All targets must still match their post-rename versions.  Apply inverse
text edits as one group, without saving or rewinding ordinary undo lists."
  (interactive)
  (let* ((record (or cf-emacs-rename--undo (user-error "No reviewed rename to undo")))
         (server (car record))
         proposals)
    (pcase-dolist (`(,doc . ,batch) (cdr record))
      (cf-emacs-rename--check server doc)
      (with-current-buffer (cf-emacs-rename--doc-buffer doc)
        (unless (eq record cf-emacs-rename--undo)
          (user-error "Rename history changed"))
        (push (list doc (cf-emacs-buffer-snapshot) batch) proposals)))
    (cf-emacs-rename--commit server (nreverse proposals))
    (cf-emacs-rename--forget record)
    (message "Reversed rename in %d buffers" (length (cdr record)))))

(defun eglot-rename-review (newname)
  "Request a review of renaming the symbol at point to NEWNAME.
All affected files must already be open and managed by the same server."
  (interactive (eglot--rename-interactive))
  (eglot-server-capable-or-lose :renameProvider)
  (let* ((server (eglot--current-server-or-lose))
         (origin (cf-emacs-rename--capture))
         (documents (make-hash-table :test #'equal))
         (params (append (eglot--TextDocumentPositionParams) (list :newName newname))))
    (dolist (buffer (eglot--managed-buffers server))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (when (and buffer-file-name (>= eglot--docver 0) (eq server (eglot-current-server)))
            (eglot--signal-textDocument/didChange)
            (let* ((doc (cf-emacs-rename--capture)) (uri (cf-emacs-rename--doc-uri doc)))
              (when (gethash uri documents) (error "Ambiguous document: %s" uri))
              (puthash uri doc documents))))))
    (cf-emacs-rename--check server origin)
    (jsonrpc-async-request
     server :textDocument/rename params
     :success-fn
     (lambda (reply)
       (condition-case err
           (progn
             (cf-emacs-rename--check server origin)
             (let* ((proposals (cf-emacs-rename--prepare server documents reply))
                    (review (cf-emacs-rename--open server proposals newname origin)))
               (when (bufferp review)
                 (display-buffer review '(nil (inhibit-same-window . t))))))
         (error (message "Rename review: %s" (error-message-string err)))))
     :error-fn (lambda (err) (message "Rename review: %s" (plist-get err :message)))
     :timeout-fn (lambda () (message "Rename review timed out")))))

(provide 'cf-emacs-rename)
;;; cf-emacs-rename.el ends here
