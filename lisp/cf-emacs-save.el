;;; cf-emacs-save.el --- Stage local Unicode saves -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; The worker stages new text and any backup in private directories.
;; The editor checks their versions and publishes the backup first.

;;; Code:

(require 'cf-emacs-file)

(declare-function internal--process-send-current-snapshot "process.c" (process storage))
(declare-function internal--process-snapshot-sent-p "process.c" (process))
(declare-function internal--commit-staged-file "fileio.c" (staged snapshot sealed expected &optional backup coding))

(declare-function internal--file-tick-clean-p "fileio.c" (watch))

(defun cf-emacs--tick-clean-p (watch)
  (or (null watch) (internal--file-tick-clean-p watch)))

(defvar-local cf-emacs--saving nil "Non-nil during an asynchronous save.")
(put 'cf-emacs--saving 'permanent-local t)

(defun cf-emacs--file-writer ()
  "Return the native staging helper if this editor can use it."
  (let ((writer (expand-file-name "cf-stage-file" exec-directory)))
    (and (fboundp 'internal--commit-staged-file)
         (fboundp 'internal--process-send-current-snapshot)
         (fboundp 'internal--process-snapshot-sent-p)
         (file-regular-p writer) (file-executable-p writer) writer)))

(defun cf-emacs--save-coding ()
  "Return the staging flags for the buffer's Unicode output coding."
  (let ((coding (pcase buffer-file-coding-system
                  ('undecided-unix 'utf-8-unix)
                  ('undecided-dos 'utf-8-dos)
                  ('undecided-mac 'utf-8-mac)
                  (_ buffer-file-coding-system))))
    (and coding (or (null save-buffer-coding-system)
                    (eq save-buffer-coding-system coding))
         (seq-position cf-emacs--file-codings coding))))

(defun cf-emacs--save-version (path)
  "Validate the current buffer and return its on-disk version at PATH."
  (unless (and (equal path buffer-file-name) (not (buffer-base-buffer))
               (not buffer-read-only) enable-multibyte-characters
               (buffer-modified-p))
    (user-error "Expected a modified writable file buffer"))
  (when (or (not (cf-emacs--save-coding))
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
    (unless (and files--visited-ctime (cf-emacs--tick-clean-p files--visited-tick)
                 (time-equal-p files--visited-ctime (file-attribute-status-change-time attrs)))
      (user-error "File status changed since visit or save"))
    version))

(cl-defstruct (cf-emacs--backup (:constructor cf-emacs--make-backup))
  path previous guard prune)

(defun cf-emacs--version-header (version)
  "Serialize VERSION exactly as the native workers do."
  (concat (mapconcat #'number-to-string version " ") "\n"))

(defun cf-emacs--backup-plan (path)
  "Capture the backup destination and approved retention policy for PATH."
  (when (and make-backup-files (not backup-inhibited) (not buffer-backed-up))
    (when-let* ((info (find-backup-file-name (file-chase-links path)))
                (target (expand-file-name (car info))))
      (when (or (file-remote-p target) (find-file-name-handler target 'rename-file)
                (file-equal-p target path))
        (user-error "Use save-buffer for this backup destination"))
      (let ((attrs (file-attributes target 'integer))
            (old (files--backup-prune-list path (cdr info)))
            prune)
        (when (and attrs
                   (not (and (eq (aref (file-attribute-modes attrs) 0) ?-)
                             (= 1 (file-attribute-link-number attrs))
                             (= (user-uid) (file-attribute-user-id attrs)))))
          (user-error "Unsafe backup destination"))
        ;; Keep a replacement made during the save, even if its name
        ;; was previously approved for deletion.
        (dolist (file old)
          (let ((prior (file-attributes file 'integer)))
            (when (and prior (eq (aref (file-attribute-modes prior) 0) ?-)
                       (= (user-uid) (file-attribute-user-id prior))
                       (not (file-equal-p file path))
                       (not (equal file target)))
              (push (list file (cf-emacs--file-version prior)
                          (files--tick-watch file (file-attribute-status-change-time prior)))
                    prune))))
        (cf-emacs--make-backup
         :path target :prune prune
         :guard (and attrs (files--tick-watch target (file-attribute-status-change-time attrs)))
         :previous (and attrs (cf-emacs--version-header
                               (cf-emacs--file-version attrs))))))))

(defun cf-emacs--prepare-save (path)
  "Run save hooks and capture the version of PATH to be replaced."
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
    (cf-emacs--version-header version)))

(defun cf-emacs--finish-save (process snapshot path stages sealed expected backup coding)
  "Check PROCESS and install STAGES for SNAPSHOT at PATH using CODING.
SEALED and EXPECTED identify the completed output and original file.
If BACKUP was planned, publish it before installing the new text."
  (unless (eq (process-status process) 'exit)
    (error "File save cancelled or interrupted"))
  (pcase (process-exit-status process)
    (0 nil)
    (2 (error "File changed or unsafe for replacement"))
    (3 (error "Cannot create staging file"))
    (5 (error "Cannot preserve file metadata"))
    (6 (let ((buffer (cf-emacs--snapshot-buffer snapshot)))
         (unless (buffer-live-p buffer) (error "Save buffer killed"))
         (unless (= (cf-emacs--snapshot-tick snapshot)
                    (buffer-chars-modified-tick buffer))
           (error "Buffer changed during save"))
         (error "Incomplete file save")))
    (_ (error "Writing staged file failed")))
  (unless (internal--process-snapshot-sent-p process)
    (error "Incomplete file save"))
  (let* ((buffer (cf-emacs--snapshot-buffer snapshot))
         (split (string-search "\n" sealed))
         (backup-header (and split (substring sealed (1+ split)))))
    (unless (and split (if backup (length> backup-header 0)
                         (zerop (length backup-header))))
      (error "Incomplete staging response"))
    (setq sealed (substring sealed 0 (1+ split)))
    (unless (buffer-live-p buffer) (error "Save buffer killed"))
    (with-current-buffer buffer
      (save-restriction
        (widen)
        (unless (cf-emacs-snapshot-current-p snapshot)
          (error "Buffer changed during save"))
        (cf-emacs--save-version path)
        (unless (eq coding (cf-emacs--save-coding))
          (error "File coding changed during save"))
        (let ((recent (recent-auto-save-p))
              (inhibit-quit t))
          (when (and backup (not (cf-emacs--tick-clean-p (cf-emacs--backup-guard backup))))
            (error "Backup changed during save"))
          (internal--commit-staged-file
           (expand-file-name "data" (caar stages))
           (cf-emacs--snapshot-storage snapshot) sealed expected
           (when backup
             (vector (expand-file-name "data" (caadr stages))
                     (cf-emacs--backup-path backup) backup-header
                     (cf-emacs--backup-previous backup)))
           coding)
          ;; The rename has committed.  Never claim a different version
          ;; as saved if an outside writer immediately changes it again.
          (let* ((attrs (file-attributes path))
                 (version (cf-emacs--file-version attrs)))
            (unless (and version
                         (equal (cl-subseq version 0 5)
                                (cl-subseq (mapcar #'string-to-number
                                                   (split-string sealed)) 0 5)))
              (error "File replaced again after save"))
            (files--record-visited-version path (file-attribute-status-change-time attrs))
            (setq buffer-file-number (file-attribute-file-identifier attrs)
                  buffer-file-coding-system (aref cf-emacs--file-codings coding)))
          (when backup (setq buffer-backed-up t))
          (set-buffer-modified-p nil)
          (delete-auto-save-file-if-necessary recent)
          (set-buffer-auto-saved))
        (when backup
          (dolist (entry (cf-emacs--backup-prune backup))
            (with-demoted-errors "File saved, backup cleanup failed: %S"
              (when (and (cf-emacs--tick-clean-p (nth 2 entry))
                         (equal (cadr entry) (cf-emacs--file-version (file-attributes (car entry)))))
                (delete-file (car entry))))))
        (with-demoted-errors "File saved, post-save error: %S"
          (vc-after-save)
          (run-hooks 'after-save-hook))
        t))))

(defun cf-emacs--save-stage (target)
  "Create a private directory beside TARGET and return its name and identity."
  (let* ((dir (make-temp-file (expand-file-name ".cf-save-" (file-name-directory target)) t))
         (id (file-attribute-file-identifier (file-attributes dir))))
    (unless id (error "Cannot identify staging directory"))
    (cons dir id)))

(defun cf-emacs--clear-save (buffer stages)
  "Release BUFFER's pending save and remove only our own STAGES."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer (setq cf-emacs--saving nil)))
  (pcase-dolist (`(,directory . ,identity) stages)
    (with-demoted-errors "Save staging cleanup failed: %S"
      (when (equal identity (file-attribute-file-identifier (file-attributes directory)))
        (delete-file (expand-file-name "data" directory))
        (delete-directory directory)))))

(defun cf-emacs-cancel-file-save ()
  "Cancel the pending asynchronous save of this buffer or its base.
Leave preparation edits in place and notify the save callback."
  (interactive)
  (let* ((source (or (buffer-base-buffer) (current-buffer)))
         (process (buffer-local-value 'cf-emacs--saving source)))
    (unless (and (processp process) (eq (process-get process 'cf-save-source) source)
                 (process-live-p process))
      (user-error "No pending save for this buffer"))
    (process-put process 'cf-save-cancelled t)
    (delete-process process)))

(defun cf-emacs-save-buffer-async (&optional callback)
  "Save the complete modified buffer to its existing local Unicode file.
Encode line endings and a signature according to `buffer-file-coding-system'.
Return a process.  Cancel with `cf-emacs-cancel-file-save'.  CALLBACK receives t
on success or an error object.  Setup errors signal synchronously.
Any intervening text edit aborts the save, leaving the disk file intact."
  (interactive)
  (when cf-emacs--saving (user-error "Save already pending"))
  (unless buffer-file-name (user-error "Visit a local file first"))
  (let ((path (cf-emacs--local-read-path buffer-file-name))
        (writer (or (cf-emacs--file-writer) (user-error "File writer unavailable")))
        (buffer (current-buffer))
        (sealed "") stages process started)
    (setq cf-emacs--saving t)
    (unwind-protect
        (save-restriction
          (widen)
          (let* ((expected (save-current-buffer (cf-emacs--prepare-save path)))
                 (backup (cf-emacs--backup-plan path))
                 (coding (or (cf-emacs--save-coding) (user-error "Unsupported file coding")))
                 (snapshot (progn (widen) (cf-emacs-buffer-snapshot)))
                 (bytes (1- (position-bytes (point-max))))
                 (default-directory exec-directory))
            (setq stages (list (cf-emacs--save-stage path)))
            (when backup
              (let ((stage (cf-emacs--save-stage (cf-emacs--backup-path backup))))
                (setq stages (list (car stages) stage))))
            (setq process
                  (make-process
                   :name "cf-stage-file" :buffer nil :connection-type 'pipe
                   :command (append (list writer path (caar stages) expected)
                                    (and backup (list (caadr stages)))
                                    (list (format "--bytes=%d" bytes))
                                    (unless (zerop coding) (list (format "--coding=%d" coding))))
                   :noquery t :coding '(no-conversion . utf-8-unix)
                   :filter (lambda (_p text)
                             (when (< (length sealed) 384)
                               (setq sealed (concat sealed text))))
                   :sentinel
                   (lambda (p _event)
                     (when (and started (memq (process-status p) '(exit signal)))
                       (setq started nil)
                       (process-put p 'cf-save-source nil)
                       (set-process-sentinel p #'ignore)
                       (set-process-filter p #'ignore)
                       (let ((result
                              (unwind-protect
                                  (condition-case err
                                      (if (process-get p 'cf-save-cancelled)
                                          '(error "File save cancelled")
                                        (cf-emacs--finish-save
                                         p snapshot path stages sealed expected backup coding))
                                    ((error quit) err))
                                (cf-emacs--clear-save buffer stages))))
                         (cond (callback (funcall callback result))
                               ((eq result t) (message "Saved %s" path))
                               (t (message "%s" (error-message-string result)))))))))
            (internal--process-send-current-snapshot
             process (cf-emacs--snapshot-storage snapshot))
            (process-put process 'cf-save-source buffer)
            (setq cf-emacs--saving process started t)
            process))
      (unless started
        (when process (delete-process process))
        (cf-emacs--clear-save buffer stages)))))

(provide 'cf-emacs-save)
;;; cf-emacs-save.el ends here
