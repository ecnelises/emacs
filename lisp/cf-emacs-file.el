;;; cf-emacs-file.el --- Asynchronous local file insertion -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Read one regular UTF-8 file using the CMake helper.  Only the editor
;; may apply its output, after verifying both the process and the target.

;;; Code:

(require 'cf-emacs-snapshot)

(defun cf-emacs--file-reader ()
  "Return the absolute name of this build's file reader, if available."
  (let ((reader (expand-file-name "cf-read-file" exec-directory)))
    (and (file-regular-p reader) (file-executable-p reader) reader)))

(defun cf-emacs--insert-read-result (process chunks snapshot offset visited)
  "Check PROCESS and insert CHUNKS at OFFSET in SNAPSHOT's VISITED buffer."
  (unless (eq (process-status process) 'exit)
    (error "File read cancelled or interrupted"))
  (pcase (process-exit-status process)
    (0 nil)
    (2 (error "Cannot open local file"))
    (3 (error "Expected a regular file"))
    (4 (error "File changed while reading"))
    (5 (error "File contains invalid UTF-8"))
    (_ (error "File reader failed")))
  (unless (and (cf-emacs-snapshot-current-p snapshot)
               (equal visited (buffer-local-value
                               'buffer-file-name (cf-emacs--snapshot-buffer snapshot))))
    (error "File insertion target changed"))
  ;; The helper prefixes the UTF-8 byte count.  Reject truncated delivery
  ;; even when the helper itself managed to write the entire file.
  (let* ((response (apply #'concat (nreverse chunks)))
         (start (string-match "\\`[0-9]+\n" response))
         (end (and start (match-end 0))))
    (unless (and end (= (string-to-number response) (- (string-bytes response) end)))
      (error "Incomplete file read"))
    (let ((text (substring-no-properties response end))
          (inhibit-read-only nil))
      (cf-emacs-apply-edits snapshot (vector (vector offset offset text)))
      (length text))))

(defun cf-emacs-insert-file-async (file &optional callback)
  "Insert local UTF-8 FILE at the current point when reading finishes.
Keep CR, LF and any leading byte order mark.  Reject non-regular files,
file name handlers, invalid UTF-8 and stale targets.  Moving point alone
does not redirect the insertion.  The target must have undo enabled.
Return a process, cancellable with `delete-process'.  CALLBACK receives
the character count on success or an error object on failure."
  (interactive "FInsert local UTF-8 file asynchronously: ")
  (barf-if-buffer-read-only)
  (when (eq buffer-undo-list t) (user-error "Enable undo first"))
  (let* ((path (expand-file-name file))
         (reader (or (cf-emacs--file-reader) (user-error "File reader unavailable"))))
    (when (or (file-remote-p path) (find-file-name-handler path 'insert-file-contents)
              (string-search "\0" path))
      (user-error "Expected a plain local file name"))
    (let ((snapshot (cf-emacs-buffer-snapshot))
          (offset (- (point) (point-min)))
          (visited buffer-file-name)
          (default-directory exec-directory)
          chunks)
      (make-process
       :name "cf-read-file" :buffer nil :command (list reader path)
       :connection-type 'pipe :coding '(utf-8-unix . utf-8-unix) :noquery t
       :filter (lambda (_process text) (push text chunks))
       :sentinel
       (lambda (process _event)
         (when (memq (process-status process) '(exit signal))
           (set-process-sentinel process #'ignore)
           (set-process-filter process #'ignore)
           (let ((result (condition-case err
                             (cf-emacs--insert-read-result
                              process chunks snapshot offset visited)
                           (error err))))
             (cond (callback (funcall callback result))
                   ((integerp result) (message "Inserted %d characters" result))
                   (t (message "%s" (error-message-string result)))))))))))

(provide 'cf-emacs-file)
;;; cf-emacs-file.el ends here
