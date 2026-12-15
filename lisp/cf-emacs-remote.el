;;; cf-emacs-remote.el --- Read-only UTF-8 pages over a helper pipe -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Keep one open file per helper.  Local and SSH sessions use identical
;; binary framing.  Never interpolate the file name into a shell command.

;;; Code:

(require 'cf-emacs-refactoring)
(declare-function internal--process-send-frame "process.c" (process frame))

(defconst cf-emacs-remote--block 32768)
(defvar-local cf-emacs-remote--process nil)
(defvar-local cf-emacs-remote--stderr nil)
(defvar-local cf-emacs-remote--page nil)
(defvar-local cf-emacs-remote--size nil)
(defvar-local cf-emacs-remote--start nil)
(defvar-local cf-emacs-remote--pending nil)
(defvar-local cf-emacs-remote--input "")
(defvar-local cf-emacs-remote--failure nil)

(defun cf-emacs-remote--stop ()
  "Release the file session and any stderr pipe."
  (dolist (proc (list cf-emacs-remote--process cf-emacs-remote--stderr))
    (when proc
      (set-process-sentinel proc #'ignore)
      (set-process-filter proc #'ignore)
      (delete-process proc)))
  (setq cf-emacs-remote--process nil cf-emacs-remote--stderr nil
        cf-emacs-remote--pending nil cf-emacs-remote--input ""))

(defun cf-emacs-remote--fail (reason)
  (cf-emacs-remote--stop)
  (setq cf-emacs-remote--failure reason)
  (force-mode-line-update)
  (message "Page reader: %s" reason))

(defun cf-emacs-remote--last ()
  (/ (max 0 (1- cf-emacs-remote--size)) cf-emacs-remote--block))

(defun cf-emacs-remote--header ()
  (concat
   (cond (cf-emacs-remote--failure (format " Stopped: %s" cf-emacs-remote--failure))
         (cf-emacs-remote--pending (format " Loading page %d" cf-emacs-remote--pending))
         (cf-emacs-remote--page
          (format " Page %d/%d   Byte %d of %d"
                  cf-emacs-remote--page (cf-emacs-remote--last)
                  cf-emacs-remote--start cf-emacs-remote--size)))
   "   n/p Next/previous   g Jump   q Close"))

(defvar-keymap cf-emacs-remote-mode-map
  :parent special-mode-map
  "n" #'cf-emacs-remote-next
  "p" #'cf-emacs-remote-previous
  "g" #'cf-emacs-remote-goto
  "q" #'cf-emacs-remote-quit)

(define-derived-mode cf-emacs-remote-mode special-mode "File Page"
  "Read one page at a time.  Page numbers start at zero."
  (buffer-disable-undo)
  (setq-local header-line-format '(:eval (cf-emacs-remote--header)))
  (add-hook 'kill-buffer-hook #'cf-emacs-remote--stop nil t)
  (add-hook 'change-major-mode-hook #'cf-emacs-remote--stop nil t))

(defun cf-emacs-remote-quit ()
  "Close the reader and its local or SSH process."
  (interactive)
  (quit-window t))

(defun cf-emacs-remote-goto (page)
  "Request zero-based PAGE.  Keep the old text until delivery succeeds."
  (interactive "nPage (from 0): ")
  (unless cf-emacs-remote--process (user-error "Reader stopped"))
  (when (buffer-modified-p) (user-error "Page has local edits"))
  (when cf-emacs-remote--pending (user-error "Page request in progress"))
  (unless (and (natnump page) (<= page (cf-emacs-remote--last)))
    (user-error "Page outside file"))
  (internal--process-send-frame cf-emacs-remote--process (format "P %d\n" page))
  (setq cf-emacs-remote--pending page)
  (force-mode-line-update))

(defun cf-emacs-remote-next ()
  "Request the following page."
  (interactive)
  (cf-emacs-remote-goto (1+ (or cf-emacs-remote--page 0))))

(defun cf-emacs-remote-previous ()
  "Request the preceding page."
  (interactive)
  (cf-emacs-remote-goto (1- (or cf-emacs-remote--page 0))))

(defun cf-emacs-remote--publish (page size start payload)
  (when (buffer-modified-p) (error "Page has local edits"))
  (let* ((text (cf-emacs--unicode-text (decode-coding-string payload 'utf-8-unix)))
         (inhibit-read-only t))
    (unless (equal payload (encode-coding-string text 'utf-8-unix))
      (error "Invalid UTF-8 payload"))
    (widen)
    (erase-buffer)
    (insert text)
    (goto-char (point-min))
    (set-buffer-modified-p nil)
    (setq cf-emacs-remote--page page cf-emacs-remote--size size
          cf-emacs-remote--start start cf-emacs-remote--input ""
          cf-emacs-remote--pending nil)
    (force-mode-line-update)))

(defun cf-emacs-remote--receive (chunk)
  "Validate framed bytes before replacing the displayed page."
  (unless cf-emacs-remote--pending (error "Unexpected page data"))
  (when (> (+ (length chunk) (length cf-emacs-remote--input))
           (+ cf-emacs-remote--block 131))
    (error "Oversized page"))
  (let* ((data (setq cf-emacs-remote--input (concat cf-emacs-remote--input chunk)))
         (newline (string-search "\n" data)))
    (when (> (or newline (length data)) 127) (error "Oversized page header"))
    (when newline
      (let ((header (substring data 0 newline))
            (case-fold-search nil))
        (unless (string-match "\\`ER1 [0-9]+ [0-9]+ [0-9]+ [0-9]+\\'" header)
          (error "Invalid page header"))
        (pcase-let* ((`(,page ,size ,start ,bytes)
                      (mapcar #'string-to-number (cdr (split-string header))))
                     (nominal (* page cf-emacs-remote--block))
                     (limit (min size (+ nominal cf-emacs-remote--block)))
                     (received (- (length data) newline 1)))
          (unless (and (= page cf-emacs-remote--pending)
                       (<= size #x7fffffffffffffff)
                       (or (not cf-emacs-remote--size) (= size cf-emacs-remote--size))
                       (or (< nominal size) (= nominal size 0))
                       (<= (- nominal 3) start nominal)
                       (<= (if (= limit size) limit (- limit 3)) (+ start bytes) limit)
                       (or (> bytes 0) (zerop size))
                       (<= received bytes))
            (error "Invalid page range"))
          (when (= received bytes)
            (cf-emacs-remote--publish page size start (substring data (1+ newline)))))))))

(defun cf-emacs-remote--exit (proc)
  (let ((detail (process-get cf-emacs-remote--stderr 'diagnostics)))
    (cf-emacs-remote--fail
     (if (eq (process-status proc) 'signal) "Reader interrupted"
       (pcase (process-exit-status proc)
         (2 "Cannot open file") (3 "Expected a regular file")
         (4 "File changed, reopen to refresh") (5 "Invalid UTF-8 page")
         (6 "File I/O error") (7 "Page outside file")
         (_ (if detail (string-trim detail) "Reader exited unexpectedly")))))))

(defun cf-emacs-remote--open (command path page label)
  "Launch COMMAND and return a new read-only buffer for PATH at PAGE."
  (unless (and (string-prefix-p "/" path) (not (string-search "\0" path))
               (natnump page) (<= page #x7fffffffffffffff))
    (user-error "Expected absolute path and nonnegative page"))
  (let* ((bytes (encode-coding-string (cf-emacs--unicode-text path) 'utf-8-unix))
         (frame (concat (format "ER1 %d\n" (length bytes)) bytes (format "P %d\n" page))))
    (when (> (length bytes) 16384) (user-error "Path exceeds 16384 bytes"))
    (let ((buffer (generate-new-buffer (format "*Pages %s*" label))) ready)
      (unwind-protect
          (with-current-buffer buffer
            (cf-emacs-remote-mode)
            (setq cf-emacs-remote--pending page
                  cf-emacs-remote--stderr
                  (make-pipe-process :name "page-stderr" :buffer nil :coding 'utf-8-unix
                                     :filter #'cf-emacs--diagnostics :sentinel #'ignore
                                     :noquery t)
                  cf-emacs-remote--process
                  (make-process
                   :name "page-reader" :buffer nil :command command
                   :connection-type 'pipe :coding 'no-conversion :noquery t
                   :stderr cf-emacs-remote--stderr
                   :filter (lambda (proc chunk)
                             (when (buffer-live-p buffer)
                               (with-current-buffer buffer
                                 (when (eq proc cf-emacs-remote--process)
                                   (condition-case err
                                       (cf-emacs-remote--receive chunk)
                                     (error (cf-emacs-remote--fail (error-message-string err))))))))
                   :sentinel (lambda (proc _)
                               (when (and (buffer-live-p buffer)
                                          (memq (process-status proc) '(signal exit)))
                                 (with-current-buffer buffer
                                   (when (eq proc cf-emacs-remote--process)
                                     (cf-emacs-remote--exit proc)))))))
            (internal--process-send-frame cf-emacs-remote--process frame)
            (setq ready buffer))
        (unless ready (kill-buffer buffer))))))

(defun cf-emacs-view-large-file (file &optional page)
  "Open a local UTF-8 FILE in a paged viewer starting at zero-based PAGE."
  (interactive "fLocal UTF-8 file: ")
  (unless (cf-emacs-capability-p 'paged-file) (user-error "Page reader unavailable"))
  (when (file-remote-p (expand-file-name file))
    (user-error "Use cf-emacs-remote-view for SSH"))
  (let ((buffer (cf-emacs-remote--open
                 (list (expand-file-name "emacs-remote" exec-directory) "--stdio")
                 (expand-file-name file) (or page 0) (file-name-nondirectory file))))
    (when (called-interactively-p 'interactive) (pop-to-buffer buffer))
    buffer))

(defun cf-emacs-remote-view (host path &optional page)
  "Open absolute UTF-8 PATH on a configured SSH HOST at zero-based PAGE.
Requires an already trusted host key, noninteractive authentication and
emacs-remote on the remote PATH.  Return the new read-only buffer."
  (interactive "sSSH host alias: \nsAbsolute remote path: ")
  (unless (cf-emacs-capability-p 'ssh-page-client) (user-error "SSH client unavailable"))
  (let ((case-fold-search nil))
    (unless (string-match-p "\\`[A-Za-z0-9][A-Za-z0-9_.@-]*\\'" host)
      (user-error "Expected a host alias or user@host")))
  (let ((buffer (cf-emacs-remote--open
                 (list (executable-find "ssh") "-T" "-a" "-x" "-oBatchMode=yes"
                       "-oClearAllForwardings=yes" "-oStrictHostKeyChecking=yes"
                       "--" host "emacs-remote" "--stdio")
                 path (or page 0) (concat host ":" path))))
    (when (called-interactively-p 'interactive) (pop-to-buffer buffer))
    buffer))

(provide 'cf-emacs-remote)
;;; cf-emacs-remote.el ends here
