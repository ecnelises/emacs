;;; cf-emacs-eglot.el --- Review Eglot formatting on a snapshot -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Only explicit formatting requests enter review.  Never accept a response
;; against a different document, server or text revision.

;;; Code:

(require 'eglot)
(require 'cf-emacs-review)

(defun cf-emacs-eglot--offset (snapshot encoding position)
  "Map POSITION in ENCODING against the still-current SNAPSHOT."
  (let ((line (plist-get position :line))
        (column (plist-get position :character)))
    (or (and (natnump line) (natnump column)
             (pcase encoding
               ('utf-16 (cf-emacs-snapshot-utf16-at snapshot line column))
               ((or 'utf-8 'utf-32)
                (pcase-let* ((`(,start . ,end) (cf-emacs-snapshot-line-range snapshot line))
                             (limit (if (< (1+ line) (cf-emacs-snapshot-line-count snapshot))
                                        (1- end) end)))
                  (if (eq encoding 'utf-32)
                      (and (<= column (- limit start)) (+ start column))
                    ;; The source is widened and has passed the Unicode and
                    ;; version checks.  Its internal bytes are exactly UTF-8.
                    (let ((byte (+ (position-bytes (1+ start)) column)))
                      (when (<= byte (position-bytes (1+ limit)))
                        (let ((pos (byte-to-position byte)))
                          (and pos (= byte (position-bytes pos)) (1- pos))))))))))
        (error "Invalid %s edit position %S" encoding position))))

(defun cf-emacs-eglot--batch (snapshot encoding edits)
  "Convert Eglot EDITS to a validated descending batch for SNAPSHOT."
  (unless (and (eq (current-buffer) (cf-emacs--snapshot-buffer snapshot))
               (not (buffer-narrowed-p)) (cf-emacs-snapshot-current-p snapshot))
    (user-error "Discarded stale edit response"))
  (unless (or (null edits) (vectorp edits))
    (error "Expected a text edit array"))
  (let ((changes
         (mapcar (lambda (edit)
                   (let ((range (plist-get edit :range)))
                     (vector (cf-emacs-eglot--offset snapshot encoding (plist-get range :start))
                             (cf-emacs-eglot--offset snapshot encoding (plist-get range :end))
                             (plist-get edit :newText))))
                 edits)))
    ;; Servers can send disjoint edits out of order.  Stable sorting
    ;; preserves the order of multiple insertions at the same boundary.
    (internal--snapshot-prepare-edits
     (vconcat (sort changes (lambda (a b) (< (aref a 0) (aref b 0)))))
     (cf-emacs--snapshot-size snapshot))))

(defun cf-emacs-eglot--review (snapshot encoding edits)
  "Validate formatting EDITS and create a review for SNAPSHOT."
  (cf-emacs-review--open snapshot (cf-emacs-eglot--batch snapshot encoding edits)))

(defun cf-emacs-eglot--encoding ()
  (pcase eglot-current-linepos-function
    ('eglot-utf-16-linepos 'utf-16)
    ('eglot-utf-8-linepos 'utf-8)
    ('eglot-utf-32-linepos 'utf-32)
    (_ (user-error "Unsupported Eglot position encoding"))))

(defun eglot-format-review (&optional beg end)
  "Request asynchronous formatting for review without changing the source.
Use the active region or the entire document.  From Lisp pass BEG and
END for range formatting.  Use SPC to select edits and a to apply."
  (interactive (and (region-active-p) (list (region-beginning) (region-end))))
  (when (buffer-narrowed-p) (user-error "Widen before requesting formatting"))
  (eglot-server-capable-or-lose (if (and beg end) :documentRangeFormattingProvider
                                  :documentFormattingProvider))
  (when (save-match-data
          (save-excursion
            (goto-char (point-min))
            (search-forward "\r" nil t)))
    (user-error "Decode CR line endings before requesting formatting"))
  (let* ((range (and beg end (eglot-region-range beg end)))
         (method (if range :textDocument/rangeFormatting :textDocument/formatting))
         (server (eglot--current-server-or-lose))
         (source (current-buffer))
         (encoding (cf-emacs-eglot--encoding))
         (snapshot (cf-emacs-buffer-snapshot))
         (version eglot--docver)
         (document (eglot--TextDocumentIdentifier)))
    (eglot--signal-textDocument/didChange)
    (unless (and (cf-emacs-snapshot-current-p snapshot) (= version eglot--docver)
                 (>= version 0) (eq server (eglot-current-server)))
      (user-error "Document changed during synchronization"))
    (jsonrpc-async-request
     server method
     (append (list :textDocument document :options (eglot--format-options))
             (when range (list :range range)))
     :success-fn
     (lambda (edits)
       (when (buffer-live-p source)
         (with-current-buffer source
           (condition-case err
               (progn
                 (unless (and (= version eglot--docver) (eq server (eglot-current-server))
                              (equal document (eglot--TextDocumentIdentifier)))
                   (user-error "Discarded formatting for an outdated document"))
                 (let ((review (cf-emacs-eglot--review snapshot encoding edits)))
                   (if (bufferp review)
                       (display-buffer review '(nil (inhibit-same-window . t)))
                     (message "No formatting changes"))))
             (error (message "Format review: %s" (error-message-string err)))))))
     :error-fn (lambda (err) (message "Format review: %s" (plist-get err :message)))
     :timeout-fn (lambda () (message "Format review timed out")))))

(provide 'cf-emacs-eglot)
;;; cf-emacs-eglot.el ends here
