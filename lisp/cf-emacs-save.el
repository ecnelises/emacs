;;; cf-emacs-save.el --- Stage local UTF-8 saves -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; The worker writes only a new staging file.  The editor checks that
;; the snapshot and both files still match before replacing the target.

;;; Code:

(require 'cf-emacs-file)

(declare-function internal--process-send-snapshot "process.c" (process text))
(declare-function internal--process-snapshot-sent-p "process.c" (process))
(declare-function internal--commit-staged-file "fileio.c" (staged snapshot sealed expected))

(defvar-local cf-emacs--saving nil "Non-nil during an asynchronous save.")
(put 'cf-emacs--saving 'permanent-local t)

(defun cf-emacs--file-writer ()
  "Return the native staging helper if this editor can use it."
  (let ((writer (expand-file-name "cf-stage-file" exec-directory)))
    (and (fboundp 'internal--commit-staged-file)
         (fboundp 'internal--process-send-snapshot)
         (fboundp 'internal--process-snapshot-sent-p)
         (file-regular-p writer) (file-executable-p writer) writer)))

(defun cf-emacs--save-version (path)
  "Validate the current buffer and return its on-disk version at PATH."
  (unless (and (equal path buffer-file-name) (not (buffer-base-buffer))
               (not buffer-read-only) enable-multibyte-characters
               (buffer-modified-p))
    (user-error "Expected a modified writable file buffer"))
  (when (or (not (memq buffer-file-coding-system '(utf-8-unix undecided-unix)))
            (and save-buffer-coding-system (not (eq save-buffer-coding-system 'utf-8-unix)))
            find-file-literally buffer-file-format
            write-file-functions write-contents-functions
            (symbol-value 'local-write-file-hooks)
            write-region-annotate-functions write-region-post-annotation-function
            (find-file-name-handler path 'write-region))
    (user-error "Use save-buffer for custom writers, formats or coding systems"))
  (let* ((attrs (file-attributes path 'integer))
         (version (cf-emacs--file-version attrs)))
    (unless (and attrs (eq (aref (file-attribute-modes attrs) 0) ?-)
                 (= 1 (file-attribute-link-number attrs))
                 (= (user-uid) (file-attribute-user-id attrs))
                 (file-writable-p path))
      (user-error "Expected an owned, writable regular file without links"))
    (when (stringp (file-locked-p path)) (user-error "File locked by another editor"))
    (unless (and (equal buffer-file-number (file-attribute-file-identifier attrs))
                 (time-equal-p (visited-file-modtime) (file-attribute-modification-time attrs))
                 (verify-visited-file-modtime (current-buffer)))
      (user-error "File changed since visit"))
    (unless (and files--visited-ctime
                 (time-equal-p files--visited-ctime (file-attribute-status-change-time attrs)))
      (user-error "File status changed since visit or save"))
    version))

(defun cf-emacs--prepare-save (path)
  "Run save hooks and copy any required backup without moving PATH."
  (let ((version (cf-emacs--save-version path)))
    (when (and (> (point-max) (point-min))
               (/= (char-before (point-max)) ?\n) require-final-newline)
      (unless (memq require-final-newline '(t visit-save))
        (user-error "Use save-buffer for interactive newline handling"))
      (save-excursion (goto-char (point-max)) (insert "\n")))
    (run-hooks 'before-save-hook)
    (vc-before-save)
    (unless (equal version (cf-emacs--save-version path))
      (error "File changed during save preparation"))
    (let ((backup-by-copying t)) (backup-buffer))
    (concat (mapconcat #'number-to-string version " ") "\n")))

(defun cf-emacs--finish-save (process snapshot path staged sealed expected)
  "Check PROCESS and install STAGED for SNAPSHOT at PATH.
SEALED and EXPECTED identify the completed output and original file."
  (unless (eq (process-status process) 'exit)
    (error "File save cancelled or interrupted"))
  (pcase (process-exit-status process)
    (0 nil)
    (2 (error "File changed or unsafe for replacement"))
    (3 (error "Cannot create staging file"))
    (5 (error "Cannot preserve file metadata"))
    (_ (error "Writing staged file failed")))
  (unless (internal--process-snapshot-sent-p process)
    (error "Incomplete file save"))
  (let ((buffer (cf-emacs--snapshot-buffer snapshot)))
    (unless (buffer-live-p buffer) (error "Save buffer killed"))
    (with-current-buffer buffer
      (save-restriction
        (widen)
        (unless (cf-emacs-snapshot-current-p snapshot)
          (error "Buffer changed during save"))
        (cf-emacs--save-version path)
        (let ((recent (recent-auto-save-p))
              (inhibit-quit t))
          (internal--commit-staged-file staged (cf-emacs--snapshot-storage snapshot)
                                        sealed expected)
          ;; The rename has committed.  Never claim a different version
          ;; as saved if an outside writer immediately changes it again.
          (let* ((attrs (file-attributes path))
                 (version (cf-emacs--file-version attrs)))
            (unless (and version
                         (equal (cl-subseq version 0 5)
                                (cl-subseq (mapcar #'string-to-number
                                                   (split-string sealed)) 0 5)))
              (error "File replaced again after save"))
            (setq files--visited-ctime (file-attribute-status-change-time attrs)
                  buffer-file-number (file-attribute-file-identifier attrs)
                  buffer-file-coding-system 'utf-8-unix))
          (set-buffer-modified-p nil)
          (delete-auto-save-file-if-necessary recent)
          (set-buffer-auto-saved))
        (with-demoted-errors "File saved, post-save error: %S"
          (vc-after-save)
          (run-hooks 'after-save-hook))
        t))))

(defun cf-emacs--clear-save (buffer directory identity)
  "Release BUFFER's pending save and remove only our own DIRECTORY by IDENTITY."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer (setq cf-emacs--saving nil)))
  (when (and identity (equal identity (file-attribute-file-identifier
                                      (file-attributes directory))))
    (with-demoted-errors "Save staging cleanup failed: %S"
      (delete-file (expand-file-name "data" directory))
      (delete-directory directory))))

(defun cf-emacs-save-buffer-async (&optional callback)
  "Save the complete modified buffer to its existing local UTF-8 file.
Return a process.  Cancel with `delete-process'.  CALLBACK receives t
on success or an error object.  Setup errors signal synchronously.
Any intervening text edit aborts the save, leaving the disk file intact."
  (interactive)
  (when cf-emacs--saving (user-error "Save already pending"))
  (unless buffer-file-name (user-error "Visit a local file first"))
  (let ((path (cf-emacs--local-read-path buffer-file-name))
        (writer (or (cf-emacs--file-writer) (user-error "File writer unavailable")))
        (buffer (current-buffer))
        (sealed "") directory identity process started)
    (setq cf-emacs--saving t)
    (unwind-protect
        (save-restriction
          (widen)
          (let* ((expected (save-current-buffer (cf-emacs--prepare-save path)))
                 (snapshot (progn (widen) (cf-emacs-buffer-snapshot)))
                 (default-directory exec-directory))
            (setq directory (make-temp-file (expand-file-name ".cf-save-"
                                                              (file-name-directory path)) t)
                  identity (file-attribute-file-identifier (file-attributes directory)))
            (unless identity (error "Cannot identify staging directory"))
            (setq process
                  (make-process
                   :name "cf-stage-file" :buffer nil :connection-type 'pipe
                   :command (list writer path directory expected)
                   :noquery t :coding '(no-conversion . utf-8-unix)
                   :filter (lambda (_p text)
                             (when (< (length sealed) 192)
                               (setq sealed (concat sealed text))))
                   :sentinel
                   (lambda (p _event)
                     (when (and started (memq (process-status p) '(exit signal)))
                       (set-process-sentinel p #'ignore)
                       (set-process-filter p #'ignore)
                       (let ((result
                              (unwind-protect
                                  (condition-case err
                                      (cf-emacs--finish-save
                                       p snapshot path (expand-file-name "data" directory)
                                       sealed expected)
                                    ((error quit) err))
                                (cf-emacs--clear-save buffer directory identity))))
                         (cond (callback (funcall callback result))
                               ((eq result t) (message "Saved %s" path))
                               (t (message "%s" (error-message-string result)))))))))
            (internal--process-send-snapshot process (cf-emacs--snapshot-storage snapshot))
            (setq started t)
            process))
      (unless started
        (when process (delete-process process))
        (cf-emacs--clear-save buffer directory identity)))))

(provide 'cf-emacs-save)
;;; cf-emacs-save.el ends here
