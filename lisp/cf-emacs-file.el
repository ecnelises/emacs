;;; cf-emacs-file.el --- Asynchronous local file insertion -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Read one regular UTF-8 file using the CMake helper.  Only the editor
;; may apply its output, after verifying both the process and the target.

;;; Code:

(require 'cf-emacs-snapshot)

(declare-function internal--snapshot-fragment "editfns.c" (text))

(cl-defstruct (cf-emacs--read (:constructor cf-emacs--make-read))
  (header "") expected (bytes 0) (characters 0)
  (pending 0) chunks fragments failure)

(defun cf-emacs--freeze-read (state)
  "Move pending strings from STATE into immutable rope storage."
  (when (cf-emacs--read-chunks state)
    (push (internal--snapshot-fragment
           (apply #'concat (nreverse (cf-emacs--read-chunks state))))
          (cf-emacs--read-fragments state))
    (setf (cf-emacs--read-chunks state) nil
          (cf-emacs--read-pending state) 0)))

(defun cf-emacs--receive-read (state text)
  "Parse the byte count and stage complete Unicode chunks from TEXT."
  (unless (cf-emacs--read-expected state)
    (let* ((end (string-search "\n" text))
           (digits (concat (cf-emacs--read-header state) (substring text 0 end))))
      (unless (and (<= (length digits) 20)
                   (string-match-p "\\`[0-9]*\\'" digits))
        (error "Invalid file length"))
      (if end
          (progn
            (when (zerop (length digits)) (error "Missing file length"))
            (setf (cf-emacs--read-expected state) (string-to-number digits))
            (setq text (substring text (1+ end))))
        (setf (cf-emacs--read-header state) digits)
        (setq text ""))))
  (unless (zerop (length text))
    (cl-incf (cf-emacs--read-bytes state) (string-bytes text))
    (when (> (cf-emacs--read-bytes state) (cf-emacs--read-expected state))
      (error "Excess file data"))
    (cl-incf (cf-emacs--read-characters state) (length text))
    (push text (cf-emacs--read-chunks state))
    (cl-incf (cf-emacs--read-pending state) (string-bytes text))
    (when (>= (cf-emacs--read-pending state) (* 2 1024 1024))
      (cf-emacs--freeze-read state))))

(defun cf-emacs--file-reader ()
  "Return the absolute name of this build's file reader, if available."
  (let ((reader (expand-file-name "cf-read-file" exec-directory)))
    (and (fboundp 'internal--snapshot-fragment)
         (file-regular-p reader) (file-executable-p reader) reader)))

(defun cf-emacs--insert-read-result (process state snapshot offset visited)
  "Check PROCESS and insert STATE's text at OFFSET in SNAPSHOT's VISITED buffer."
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
  (when-let* ((failure (cf-emacs--read-failure state)))
    (signal (car failure) (cdr failure)))
  (unless (equal (cf-emacs--read-expected state) (cf-emacs--read-bytes state))
    (error "Incomplete file read"))
  (cf-emacs--freeze-read state)
  (let* ((parts (cf-emacs--read-fragments state))
         (fragment (if (and parts (null (cdr parts))) (car parts)
                     (internal--snapshot-fragment (vconcat (nreverse parts)))))
         (inhibit-read-only nil))
    (cf-emacs--apply-batch snapshot (list (vector offset offset fragment)))
    (cf-emacs--read-characters state)))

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
          (state (cf-emacs--make-read)))
      (make-process
       :name "cf-read-file" :buffer nil :command (list reader path)
       :connection-type 'pipe :coding '(utf-8-unix . utf-8-unix) :noquery t
       :filter (lambda (_process text)
                 (unless (cf-emacs--read-failure state)
                   (condition-case err
                       (cf-emacs--receive-read state text)
                     (error (setf (cf-emacs--read-failure state) err)))))
       :sentinel
       (lambda (process _event)
         (when (memq (process-status process) '(exit signal))
           (set-process-sentinel process #'ignore)
           (set-process-filter process #'ignore)
           (let ((result (condition-case err
                             (cf-emacs--insert-read-result
                              process state snapshot offset visited)
                           (error err))))
             (cond (callback (funcall callback result))
                   ((integerp result) (message "Inserted %d characters" result))
                   (t (message "%s" (error-message-string result)))))))))))

(provide 'cf-emacs-file)
;;; cf-emacs-file.el ends here
