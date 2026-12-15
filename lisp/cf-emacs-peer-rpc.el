;;; cf-emacs-peer-rpc.el --- Local peer protocol over pipes -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; One host-created session per trusted child.  Requests and responses
;; are UTF-8 JSON arrays terminated by LF.  Only the host opens reviews.

;;; Code:
(require 'cf-emacs-peer)

(declare-function internal--process-send-frame "process.c" (process frame))

(cl-defstruct (cf-emacs-rpc--channel (:constructor cf-emacs-rpc--channel-create))
  peer stderr callback (sequence 0) chunks (bytes 0) submitted done)

(defun cf-emacs-rpc--request (channel request)
  "Execute one REQUEST on CHANNEL and return a response vector."
  (let* ((peer (cf-emacs-rpc--channel-peer channel))
         (id (cf-emacs-rpc--channel-sequence channel))
         (snapshot (cf-emacs-peer-snapshot peer))
         (size (cf-emacs--snapshot-size snapshot))
         (rev (cf-emacs-peer-revision peer))
         (value :null))
    (unless (and (vectorp request) (>= (length request) 3)
                 (eql id (aref request 0)))
      (error "Invalid peer request sequence"))
    (cond
     ((zerop id)
      (unless (equal request [0 "hello" 1]) (error "Expected peer protocol version 1")))
     ((not (eql rev (aref request 2))) (error "Stale peer revision"))
     (t
      (pcase request
        (`[,_ "read" ,_ ,a ,b]
         (unless (and (natnump a) (natnump b) (<= a b size) (<= (- b a) 8192))
           (error "Invalid peer read range"))
         (setq value (cf-emacs-snapshot-text snapshot a b)))
        (`[,_ "line" ,_]
         (let* ((line (cf-emacs-snapshot-line-at snapshot (cf-emacs-peer-cursor peer)))
                (range (cf-emacs-snapshot-line-range snapshot line)))
           (setq value (vector (car range) (cdr range)))))
        (`[,_ "move" ,_ ,offset] (cf-emacs-peer-move peer rev offset))
        (`[,_ "edit" ,_ ,edits] (cf-emacs-peer-edit peer rev edits))
        (`[,_ "submit" ,_] (setf (cf-emacs-rpc--channel-submitted channel) t))
        (_ (error "Invalid peer operation")))))
    (cl-incf (cf-emacs-rpc--channel-sequence channel))
    (vector id (cf-emacs-peer-revision peer) (cf-emacs-peer-cursor peer)
            (cf-emacs--snapshot-size (cf-emacs-peer-snapshot peer)) value)))

(defun cf-emacs-rpc--receive (channel process chunk)
  "Accumulate raw bytes until one complete request arrives."
  (when (cf-emacs-rpc--channel-submitted channel)
    (error "Unexpected data after peer submission"))
  (when (and (> (cf-emacs-rpc--channel-sequence channel) 0)
             (not (internal--process-snapshot-sent-p process)))
    (error "Peer sent a request before its reply was delivered"))
  (when (> (cl-incf (cf-emacs-rpc--channel-bytes channel) (length chunk)) 65536)
    (error "Peer frame exceeds 65536 bytes"))
  (push chunk (cf-emacs-rpc--channel-chunks channel))
  (when-let* ((end (string-search "\n" chunk)))
    (unless (= end (1- (length chunk))) (error "Pipelined peer requests"))
    ;; A UTF-8 scalar may span multiple chunks.  Parse only the full frame.
    (let* ((bytes (mapconcat #'identity (nreverse (cf-emacs-rpc--channel-chunks channel)) ""))
           (request (json-parse-string bytes))
           (reply (cf-emacs-rpc--request channel request)))
      (setf (cf-emacs-rpc--channel-bytes channel) 0
            (cf-emacs-rpc--channel-chunks channel) nil)
      (internal--process-send-frame process (concat (json-serialize reply) "\n")))))

(defun cf-emacs-rpc--finish (channel process &optional failure)
  "Deliver at most one frozen review, discarding a partial or failed session."
  (unless (cf-emacs-rpc--channel-done channel)
    (setf (cf-emacs-rpc--channel-done channel) t)
    (set-process-sentinel process #'ignore)
    (set-process-filter process #'ignore)
    (let* ((peer (cf-emacs-rpc--channel-peer channel))
           (stderr (cf-emacs-rpc--channel-stderr channel))
           (callback (cf-emacs-rpc--channel-callback channel))
           (result
            (unwind-protect
                (or failure
                    (condition-case err
                        (progn
                          (unless (and (eq (process-status process) 'exit)
                                       (zerop (process-exit-status process)))
                            (error "Peer exited (%s) %s" (process-exit-status process)
                                   (string-trim (or (process-get stderr 'diagnostics) ""))))
                          (unless (and (cf-emacs-rpc--channel-submitted channel)
                                       (internal--process-snapshot-sent-p process))
                            (error "Incomplete peer submission"))
                          (cf-emacs-peer-review peer (cf-emacs-peer-revision peer)))
                      (error err)))
              (when (process-live-p process) (delete-process process))
              (delete-process stderr)
              (cf-emacs-peer-close peer))))
      (cond (callback (funcall callback result))
            ((bufferp result)
             (display-buffer result '(nil (inhibit-same-window . t)))
             (message "Peer edits ready in %s" (buffer-name result)))
            ((eq result 0) (message "No peer edits proposed"))
            (t (message "%s" (error-message-string result)))))))

(defun cf-emacs-peer-run (command &optional callback)
  "Run trusted local COMMAND on a private branch of the current buffer.
COMMAND is a list of a program and arguments, executed without a shell.
The child can request any accessible text including unsaved changes.
Return the process.  Use `delete-process' to cancel.  On completion
CALLBACK receives a review buffer, 0 for no edits, or an error object.
With no CALLBACK display the result without selecting the review."
  (interactive (list (split-string-and-unquote (read-string "Trusted peer program: "))))
  (unless (cf-emacs-capability-p 'peer-pipe) (user-error "Peer pipes unavailable"))
  (unless (and (consp command) (proper-list-p command) (seq-every-p #'stringp command)
               (not (string-empty-p (car command))))
    (user-error "Expected a program and optional arguments"))
  (when (or (file-remote-p default-directory) (file-remote-p (car command)))
    (user-error "Choose a local directory and program"))
  (when (and callback (not (functionp callback))) (user-error "Expected a callback"))
  (let* ((peer (cf-emacs-peer-open (file-name-nondirectory (car command))))
         (channel (cf-emacs-rpc--channel-create :peer peer :callback callback))
         stderr started)
    (unwind-protect
        (progn
          (setq stderr (make-pipe-process
                        :name "peer-stderr" :buffer nil :coding 'utf-8-unix :noquery t
                        :filter #'cf-emacs--diagnostics :sentinel #'ignore))
          (setf (cf-emacs-rpc--channel-stderr channel) stderr)
          (setq started
                (make-process
                 :name "editing-peer" :command command :buffer nil :stderr stderr
                 :coding 'no-conversion :connection-type 'pipe :noquery t
                 :filter (lambda (proc chunk)
                           (condition-case err
                               (cf-emacs-rpc--receive channel proc chunk)
                             (error (cf-emacs-rpc--finish channel proc err))))
                 :sentinel (lambda (proc _event)
                             (when (memq (process-status proc) '(exit signal))
                               (cf-emacs-rpc--finish channel proc))))))
      (unless started
        (when stderr (delete-process stderr))
        (cf-emacs-peer-close peer)))))

(provide 'cf-emacs-peer-rpc)
;;; cf-emacs-peer-rpc.el ends here
