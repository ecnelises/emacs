;;; cf-emacs-check.el --- Check immutable text with a local tool -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Send a snapshot over a nonblocking pipe.  The caller owns the
;; freshness policy, so detached roots can be checked independently.

;;; Code:
(require 'cf-emacs-snapshot)
(require 'seq)

(declare-function internal--process-send-snapshot "process.c" (process storage))
(declare-function internal--process-snapshot-sent-p "process.c" (process))

(defun cf-emacs-snapshot-check (snapshot command callback)
  "Run trusted local COMMAND on the UTF-8 bytes of SNAPSHOT and return a process.
COMMAND is a list of program and argument strings, executed directly
in the local `default-directory'.  The tool must read stdin to EOF.
CALLBACK receives the process and a plist with :status (passed, failed,
signal or incomplete), :exit (exit code or signal number), :output (up
to 8192 characters of combined stdout and stderr) and :truncated.
Use `delete-process' to stop the check.  No files are staged."
  (unless (and (fboundp 'internal--process-send-snapshot)
               (fboundp 'internal--process-snapshot-sent-p))
    (user-error "Asynchronous snapshot input unavailable"))
  (unless (and (consp command) (proper-list-p command)
               (seq-every-p #'stringp command) (not (string-empty-p (car command))))
    (user-error "Expected a program and optional arguments"))
  (when (or (file-remote-p default-directory) (file-remote-p (car command)))
    (user-error "Choose a local directory and program"))
  (unless (functionp callback) (user-error "Expected a completion function"))
  (let ((remaining 8192) chunks truncated proc started)
    (unwind-protect
        (progn
          (setq proc
                (make-process
                 :name "snapshot-check" :command command :connection-type 'pipe
                 :buffer nil :coding 'utf-8-unix :noquery t
                 :filter
                 (lambda (_process data)
                   (when (> (length data) remaining) (setq truncated t))
                   (when (> remaining 0)
                     (let ((n (min remaining (length data))))
                       (push (substring-no-properties data 0 n) chunks)
                       (cl-decf remaining n))))
                 :sentinel
                 (lambda (process _event)
                   (when (and started (memq (process-status process) '(exit signal)))
                     (set-process-sentinel process #'ignore)
                     (let* ((exit (process-exit-status process))
                            (status (cond
                                     ((eq (process-status process) 'signal) 'signal)
                                     ((not (zerop exit)) 'failed)
                                     ((not (internal--process-snapshot-sent-p process))
                                      'incomplete)
                                     (t 'passed))))
                       (funcall callback process
                                (list :status status :exit exit
                                      :output (mapconcat #'identity (nreverse chunks) "")
                                      :truncated truncated)))))))
          (internal--process-send-snapshot proc (cf-emacs--snapshot-storage snapshot))
          (setq started t)
          proc)
      (when (and proc (not started))
        (set-process-sentinel proc #'ignore)
        (delete-process proc)))))

(provide 'cf-emacs-check)
;;; cf-emacs-check.el ends here
