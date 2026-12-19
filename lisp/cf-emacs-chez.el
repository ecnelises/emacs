;;; cf-emacs-chez.el --- Resident Chez editing commands -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; A trusted local script registers named commands once.  Give each call
;; new peer branches and grants.  Only an explicit completion frame can
;; publish reviews.  Never replay a command after a transport failure.

;;; Code:
(require 'cf-emacs-peer-rpc)

(defvar cf-emacs-chez-timeout 15
  "Seconds allowed for startup and for each resident Chez command.
A timeout stops the worker.  Idle workers have no deadline.")

(cl-defstruct (cf-emacs-chez--worker (:constructor cf-emacs-chez--create))
  stderr commands channel timer reader (sequence 1))

(defun cf-emacs-chez--worker (process)
  (or (and (processp process) (process-get process 'cf-chez-worker))
      (user-error "Expected a running Chez worker")))

(defun cf-emacs-chez-commands (process)
  "Return a vector of command names advertised by PROCESS, or nil at startup."
  (when-let* ((names (cf-emacs-chez--worker-commands (cf-emacs-chez--worker process))))
    (cl-map 'vector #'copy-sequence names)))

(defun cf-emacs-chez--choose (&optional ready)
  (let ((choices
         (cl-loop for proc in (process-list)
                  for worker = (process-get proc 'cf-chez-worker)
                  when (and worker (process-live-p proc)
                            (or (not ready) (not (cf-emacs-chez--worker-channel worker))))
                  collect (cons (process-name proc) proc))))
    (cond ((null choices) (user-error "No available Chez worker"))
          ((null (cdr choices)) (cdar choices))
          (t (cdr (assoc (completing-read "Chez worker: " choices nil t) choices))))))

(defun cf-emacs-chez--complete (process worker result)
  "Release the current invocation before running arbitrary callback code."
  (let ((channel (cf-emacs-chez--worker-channel worker))
        (reader (cf-emacs-chez--worker-reader worker)))
    (when-let* ((timer (cf-emacs-chez--worker-timer worker)))
      (cancel-timer timer))
    (setf (cf-emacs-chez--worker-timer worker) nil
          (cf-emacs-chez--worker-channel worker) nil
          (cf-emacs-chez--worker-reader worker) nil)
    ;; A reader's sentinel may run synchronously during cancellation.
    (when (and reader (process-live-p reader))
      (cf-emacs-cancel-file-read reader))
    (when channel
      ;; A final acknowledgement ends the deadline.  Opening a review
      ;; can run mode hooks and dispatch timers, including another call.
      (unwind-protect
          (when (eq result :done)
            (setq result (condition-case err
                             (cf-emacs-rpc--reviews channel)
                           ((error quit) err))))
        (mapc #'cf-emacs-peer-close (cf-emacs-rpc--channel-peers channel)))
      (let ((callback (cf-emacs-rpc--channel-callback channel)))
        ;; An application callback can immediately issue another command.
        ;; Its errors do not belong to that new command's transport.
        (condition-case err
            (cond (callback (funcall callback result))
                  ((not (vectorp result)) (message "%s" (error-message-string result)))
                  ((null (cf-emacs-rpc--channel-peers channel))
                   (message "%s ready.  M-x cf-emacs-chez-call for %s"
                            (process-name process) (string-join result ", ")))
                  ((= (length result) 1)
                   (let ((item (aref result 0)))
                     (cond ((bufferp item) (display-buffer item))
                           ((eq item 0) (message "No changes"))
                           ((eq item :navigated) nil)
                           ((eq item :discarded) (message "Discarded"))
                           (t (message "%s" (error-message-string item))))))
                  (t (cf-emacs-rpc--show-reviews result)))
          ((error quit) (message "Chez callback failed: %s" (error-message-string err))))))))

(defun cf-emacs-chez--shutdown (process failure)
  (when-let* ((worker (process-get process 'cf-chez-worker)))
    (process-put process 'cf-chez-worker nil)
    (set-process-filter process #'ignore)
    (set-process-sentinel process #'ignore)
    (when (process-live-p process) (delete-process process))
    (delete-process (cf-emacs-chez--worker-stderr worker))
    (cf-emacs-chez--complete process worker failure)))

(defun cf-emacs-chez-stop (process)
  "Stop PROCESS, cancelling startup or the current command if pending.
Previously opened reviews remain usable."
  (interactive (list (cf-emacs-chez--choose)))
  (cf-emacs-chez--worker process)
  (cf-emacs-chez--shutdown process '(error "Chez worker cancelled")))

(defun cf-emacs-chez--check-options (callback)
  (unless (or (null callback) (functionp callback)) (user-error "Expected a callback"))
  (unless (and (numberp cf-emacs-chez-timeout) (> cf-emacs-chez-timeout 0))
    (user-error "Expected a positive Chez timeout")))

(defun cf-emacs-chez--arm (process worker channel)
  (setf (cf-emacs-chez--worker-channel worker) channel
        (cf-emacs-chez--worker-timer worker)
        (run-at-time cf-emacs-chez-timeout nil
                     (lambda ()
                       (when (eq channel (cf-emacs-chez--worker-channel worker))
                         (cf-emacs-chez--shutdown process '(error "Chez worker timed out")))))))

(defun cf-emacs-chez--ready (process worker frame)
  (unless (and (= (length frame) 4) (eql (aref frame 0) 0)
               (equal (aref frame 1) "ready") (eql (aref frame 2) 1))
    (error "Unexpected Chez worker handshake"))
  (let ((names (aref frame 3)) (case-fold-search nil))
    (unless (and (vectorp names) (<= 1 (length names) 128)
                 (seq-every-p (lambda (name)
                                (and (stringp name) (<= (length name) 64)
                                     (string-match-p "\\`[a-zA-Z0-9_-]+\\'" name)))
                              names)
                 (= (length names) (length (delete-dups (append names nil)))))
      (error "Invalid Chez command list"))
    (setf (cf-emacs-chez--worker-commands worker) names)
    (cf-emacs-chez--complete process worker (cf-emacs-chez-commands process))))

(defun cf-emacs-chez--receive (process chunk)
  (let* ((worker (cf-emacs-chez--worker process))
         (channel (or (cf-emacs-chez--worker-channel worker)
                      (error "Unexpected output from idle Chez worker")))
         (ready (cf-emacs-chez--worker-commands worker)))
    (when (cf-emacs-chez--worker-reader worker)
      (error "Unexpected Chez output before file delivery"))
    (when (and ready (not (internal--process-snapshot-sent-p process)))
      (error "Chez worker did not wait for the previous reply"))
    (when-let* ((frame (cf-emacs-rpc--frame channel chunk)))
      (if (not ready)
          (cf-emacs-chez--ready process worker frame)
        (let ((id (cf-emacs-rpc--channel-sequence channel)))
          (unless (eql (aref frame 0) id) (error "Unexpected Chez command sequence"))
          (pcase frame
            (`[,_ "batch" ,_]
             (when (cf-emacs-rpc--channel-submitted channel)
               (error "Batch after final submission"))
             (cf-emacs-rpc--send process (cf-emacs-rpc--request channel frame)))
            (`[,_ "done"]
             (unless (cf-emacs-rpc--channel-submitted channel)
               (error "Incomplete Chez submission"))
             (setf (cf-emacs-chez--worker-sequence worker) (1+ id))
             (cf-emacs-chez--complete process worker :done))
            (`[,_ "error" ,(and (pred stringp) reason)]
             (setf (cf-emacs-chez--worker-sequence worker) (1+ id))
             (cf-emacs-chez--complete process worker (list 'error reason)))
            (_ (error "Unexpected Chez response"))))))))

(defun cf-emacs-chez--filter (process chunk)
  (condition-case err
      (cf-emacs-chez--receive process chunk)
    ((error quit) (cf-emacs-chez--shutdown process err))))

(defun cf-emacs-chez--sentinel (process _event)
  (when (memq (process-status process) '(exit signal))
    (when-let* ((worker (process-get process 'cf-chez-worker)))
      (let ((text (process-get (cf-emacs-chez--worker-stderr worker) 'diagnostics)))
        (cf-emacs-chez--shutdown
         process (list 'error (format "Chez worker exited (%s) %s"
                                      (process-exit-status process)
                                      (string-trim (or text "")))))))))

(defun cf-emacs-chez-start (script &optional callback)
  "Start trusted local SCRIPT once and return its Chez process.
SCRIPT uses `peer-serve' from (cf peer).  CALLBACK receives the process
and either a vector of command names or a startup error.  No buffer
is shared until `cf-emacs-chez-call'.  The process can retain data
between calls.  Use `cf-emacs-chez-stop' to end the session."
  (interactive "fTrusted Chez worker script: ")
  (cf-emacs-chez--check-options callback)
  (let* ((path (expand-file-name script))
         (default-directory (file-name-directory path))
         process stderr)
    (when (file-remote-p path) (user-error "Select a local script"))
    (when (and cf-emacs-chez-program (file-remote-p cf-emacs-chez-program))
      (user-error "Select a local Chez executable"))
    (unless (cf-emacs-capability-p 'chez-worker) (user-error "Chez workers unavailable"))
    (unwind-protect
        (progn
          (setq stderr (make-pipe-process
                        :name "chez-worker-stderr" :buffer nil :coding 'utf-8-unix
                        :noquery t :filter #'cf-emacs--diagnostics :sentinel #'ignore)
                process (make-process
                         :name (concat "chez-" (file-name-nondirectory path))
                         :command (list (cf-emacs--chez) "--script" path)
                         :buffer nil :stderr stderr :coding 'no-conversion
                         :connection-type 'pipe :noquery t
                         :filter #'cf-emacs-chez--filter :sentinel #'cf-emacs-chez--sentinel))
          (let ((worker (cf-emacs-chez--create :stderr stderr)))
            (process-put process 'cf-chez-worker worker)
            (cf-emacs-chez--arm
             process worker (cf-emacs-rpc--channel-create
                             :callback (and callback (lambda (result)
                                                       (funcall callback process result))))))
          process)
      (unless process (when stderr (delete-process stderr))))))

(defun cf-emacs-chez--send (process command channel)
  (condition-case err
      (cf-emacs-rpc--send process (vector (cf-emacs-rpc--channel-sequence channel)
                                          command (cf-emacs-rpc--views channel)))
    ((error quit) (cf-emacs-chez--shutdown process err))))

(defun cf-emacs-chez--read (process worker command channel file)
  "Hold the original branch while reading FILE, before sending any views."
  (let ((peer (aref (cf-emacs-rpc--channel-peers channel) 0)))
    (condition-case err
        (setf (cf-emacs-chez--worker-reader worker)
              (cf-emacs-file-snapshot-async
               file
               (lambda (result)
                 (when (eq channel (cf-emacs-chez--worker-channel worker))
                   (setf (cf-emacs-chez--worker-reader worker) nil)
                   (cond
                    ((not (cf-emacs--snapshot-p result))
                     (cf-emacs-chez--complete process worker result))
                    ((not (cf-emacs-snapshot-current-p (cf-emacs-peer--base peer)))
                     (cf-emacs-chez--complete process worker '(error "Stale buffer snapshot")))
                    (t
                     (setf (cf-emacs-peer--file peer) result)
                     (cf-emacs-chez--send process command channel)))))))
      ((error quit) (cf-emacs-chez--complete process worker err)))))

(defun cf-emacs-chez--begin (process command buffers callback resources file)
  (let ((worker (cf-emacs-chez--worker process)))
    (when (cf-emacs-chez--worker-channel worker) (user-error "Chez worker is busy"))
    (unless (and (stringp command)
                 (seq-contains-p (cf-emacs-chez--worker-commands worker) command #'equal))
      (user-error "Unknown Chez command"))
    (cf-emacs-chez--check-options callback)
    (let* ((channel (cf-emacs-rpc--open command (or buffers (vector (current-buffer)))
                                        callback t nil resources))
           (id (cf-emacs-chez--worker-sequence worker)))
      (setf (cf-emacs-rpc--channel-sequence channel) id)
      (process-put (cf-emacs-chez--worker-stderr worker) 'diagnostics nil)
      (cf-emacs-chez--arm process worker channel)
      (if file
          (cf-emacs-chez--read process worker command channel file)
        (cf-emacs-chez--send process command channel))
      process)))

(defun cf-emacs-chez-call-with-resource (process command input &optional callback)
  "Run COMMAND on PROCESS with the current buffer and one extra INPUT.
A local file name grants an asynchronously decoded snapshot.  A process
object grants its status and the entire accessible output buffer.
The worker may retain this data.  Point and source text are captured
before reading a file.  Return PROCESS as in `cf-emacs-chez-call'."
  (interactive
   (let* ((proc (cf-emacs-chez--choose t))
          (name (completing-read "Chez command: " (append (cf-emacs-chez-commands proc) nil)
                                 nil t))
          (kind (completing-read "Share with Chez: " '("file" "process") nil t)))
     (list proc name
           (if (equal kind "file")
               (read-file-name "Share local file contents: " nil nil t)
             (read-process-name "Share entire accessible output of process")))))
  (cond
   ((processp input)
    (cf-emacs-chez-call process command nil callback
                        (vector (cf-emacs-peer-resources :process input))))
   ((stringp input)
    (cf-emacs-chez--begin process command nil callback nil input))
   (t (user-error "Expected a local file name or process"))))

(defun cf-emacs-chez-call (process command &optional buffers callback resources)
  "Run COMMAND on an idle Chez PROCESS.  Return PROCESS.
BUFFERS defaults to a vector containing the current buffer.  Unsaved
accessible text can be read by the worker.  CALLBACK and RESOURCES are
as in `cf-emacs-peer-run-many'.  Reviews require explicit acceptance.
Each invocation has new snapshots and grants.  Interactively, a prefix
argument permits navigation in the selected window for this call only.
To cancel the active command, use `cf-emacs-chez-stop'."
  (interactive
   (let* ((navigate current-prefix-arg)
          (proc (cf-emacs-chez--choose t))
          (name (completing-read (if navigate "Chez command (allow navigation): "
                                   "Chez command: ")
                                 (append (cf-emacs-chez-commands proc) nil) nil t)))
     (list proc name nil nil
           (when navigate
             (vector (cf-emacs-peer-resources :window (selected-window) :navigate t))))))
  (cf-emacs-chez--begin process command buffers callback resources nil))

(provide 'cf-emacs-chez)
;;; cf-emacs-chez.el ends here
