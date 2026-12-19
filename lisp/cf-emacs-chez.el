;;; cf-emacs-chez.el --- Resident Chez editing commands -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; A trusted local script registers named commands once.  Give each call
;; new peer branches and grants.  Only an explicit completion frame can
;; publish reviews.  Never replay a command after a transport failure.

;;; Code:
(require 'cf-emacs-peer-rpc)
(require 'cf-emacs-workspace)

(defvar cf-emacs-chez-timeout 15
  "Seconds allowed for startup and for each resident Chez command.
A timeout stops the worker.  Idle workers have no deadline.")

(cl-defstruct (cf-emacs-chez--worker (:constructor cf-emacs-chez--create))
  stderr commands bindings profile installed channel timer reader (sequence 1))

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

(defun cf-emacs-chez--transaction-result (channel)
  "Resolve all submitted branches at one version boundary."
  (unless (and (not (cf-emacs-rpc--channel-rejected channel))
               (seq-every-p (lambda (state) (eq state 'submit))
                            (cf-emacs-rpc--channel-sealed channel)))
    (error "Chez transaction requires a successful submission from every slot"))
  (let* ((transaction (cf-emacs-rpc--channel-transaction channel))
         (proposals
          (mapcar (lambda (peer)
                    (let ((base (cf-emacs-peer--base peer)))
                      (cons base (cf-emacs-peer--changes base (cf-emacs-peer--head peer)))))
                  (cf-emacs-rpc--channel-peers channel))))
    (pcase (car transaction)
      ('apply (cf-emacs-workspace--commit proposals))
      ;; Return detached edits to the command loop.  Never run editing
      ;; hooks inside a process filter for synchronous commands.
      ('defer (vector proposals (cdr transaction)))
      (_ (cf-emacs-workspace--review proposals (cdr transaction))))))

(defun cf-emacs-chez--read-buffers ()
  "Choose additional buffers in slot order, starting with the current one."
  (let ((chosen (list (current-buffer))) name)
    (while (and (< (length chosen) 16)
                (not (string-empty-p
                      (setq name (read-buffer
                                  (format "Share buffer %d (RET to finish): "
                                          (1+ (length chosen))) nil nil)))))
      (let ((buffer (get-buffer name)))
        (unless buffer (user-error "No such buffer"))
        (when (memq buffer chosen) (user-error "Buffer already selected"))
        (push buffer chosen)))
    (vconcat (nreverse chosen))))

(defun cf-emacs-chez-transaction (process command buffers &optional callback direct)
  "Run COMMAND on BUFFERS as one transaction on resident Chez PROCESS.
BUFFERS is a vector of 1 to 16 live buffers with distinct text stores.
The script may read unsaved accessible text in every slot.  All slots
must submit, even if unchanged.  One rejected operation aborts the group.
CALLBACK receives a review buffer, 0 for no changes, or an error.
With prefix DIRECT, commit immediately and return the number of changed
buffers to CALLBACK.  No files are saved.  Return PROCESS.
Use `cf-emacs-workspace-undo' in any changed buffer for grouped undo."
  (interactive
   (let ((direct current-prefix-arg) (proc (cf-emacs-chez--choose t)))
     (list proc (completing-read (if direct "Apply Chez command: " "Review Chez command: ")
                                 (append (cf-emacs-chez-commands proc) nil) nil t)
           (cf-emacs-chez--read-buffers) nil direct)))
  (unless buffers (user-error "Specify the participating buffers"))
  (cf-emacs-chez--begin process command buffers callback nil nil
                        (cons (if direct 'apply 'review) command)))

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
                             (if (cf-emacs-rpc--channel-transaction channel)
                                 (cf-emacs-chez--transaction-result channel)
                               (cf-emacs-rpc--reviews channel))
                           ((error quit) err))))
        (mapc #'cf-emacs-peer-close (cf-emacs-rpc--channel-peers channel)))
      (let ((callback (cf-emacs-rpc--channel-callback channel)))
        ;; An application callback can immediately issue another command.
        ;; Its errors do not belong to that new command's transport.
        (condition-case err
            (cond (callback (funcall callback result))
                  ((bufferp result) (display-buffer result '(nil (inhibit-same-window . t))))
                  ((eq result 0) (message "No changes"))
                  ((integerp result)
                   (message "Updated %d buffers.  M-x cf-emacs-workspace-undo reverses the group"
                            result))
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
    (pcase-dolist (`(,symbol . ,fn) (cf-emacs-chez--worker-installed worker))
      (when (eq (symbol-function symbol) fn) (fmakunbound symbol)))
    (process-put process 'cf-chez-loaded nil)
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
  (unless (and (or (and (= (length frame) 4) (memq (aref frame 2) '(1 2)))
                   (and (= (length frame) 5) (eql (aref frame 2) 3)))
               (eql (aref frame 0) 0) (equal (aref frame 1) "ready"))
    (error "Unexpected Chez worker handshake"))
  (let ((specs (aref frame 3)) (case-fold-search nil) names bindings)
    (unless (and (vectorp specs) (<= 1 (length specs) 128))
      (error "Invalid Chez command list"))
    (seq-doseq (spec specs)
      (let ((name spec))
        (when (eql (aref frame 2) 3)
          (unless (and (vectorp spec) (= 4 (length spec)))
            (error "Invalid Scheme command declaration"))
          (setq name (aref spec 0)))
        (when (and (eq (aref frame 2) 2) (vectorp spec) (= (length spec) 2)
                   (member (aref spec 1) '("buffer" "buffers")))
          (setq name (aref spec 0))
          (push (cons name (aref spec 1)) bindings))
        (unless (and (stringp name) (<= 1 (length name) 64)
                     (string-match-p "\\`[a-zA-Z0-9_-]+\\'" name)
                     (not (member name names)))
          (error "Invalid or duplicate Chez command"))
        (push name names)))
    (when (eql (aref frame 2) 3)
      (setf (cf-emacs-chez--worker-profile worker) (cons specs (aref frame 4))))
    (setf (cf-emacs-chez--worker-commands worker) (vconcat (nreverse names))
          (cf-emacs-chez--worker-bindings worker) (nreverse bindings))
    (cf-emacs-chez--complete process worker (cf-emacs-chez-commands process))))

(defun cf-emacs-chez--command (process name scope)
  (lambda (&optional review)
    "Run a trusted Scheme editing command.  With a prefix, review first."
    (interactive "P")
    (cf-emacs-chez-transaction
     process name (if (equal scope "buffers") (cf-emacs-chez--read-buffers)
                    (vector (current-buffer)))
     nil (not review))))

(defun cf-emacs-chez--install (process path)
  "Check all names before replacing an idle installation of PATH."
  (let* ((worker (cf-emacs-chez--worker process))
         (prior (seq-find (lambda (p) (equal path (process-get p 'cf-chez-loaded)))
                          (process-list)))
         (old (and prior (cf-emacs-chez--worker prior)))
         installed)
    (when (and old (cf-emacs-chez--worker-channel old))
      (user-error "Previous Chez worker is busy"))
    (pcase-dolist (`(,name . ,scope) (cf-emacs-chez--worker-bindings worker))
      (let ((symbol (intern (concat "chez-" name))))
        (when (and (fboundp symbol)
                   (not (and old (eq (symbol-function symbol)
                                     (alist-get symbol (cf-emacs-chez--worker-installed old))))))
          (user-error "Command already defined: %s" symbol))
        (push (cons symbol (cf-emacs-chez--command process name scope)) installed)))
    (unless installed (user-error "No editor-command declarations in Chez script"))
    (let ((inhibit-quit t))
      (when prior (cf-emacs-chez-stop prior))
      (process-put process 'cf-chez-loaded path)
      (setf (cf-emacs-chez--worker-installed worker) installed)
      (pcase-dolist (`(,symbol . ,fn) installed) (fset symbol fn)))
    (vconcat (mapcar #'car (reverse installed)))))

(defun cf-emacs-chez-load (script &optional callback)
  "Load trusted local SCRIPT and expose its editor commands as chez-NAME.
These commands apply immediately unless invoked with a prefix argument.
Reloading the same file replaces its idle worker after successful startup.
Return the process.  CALLBACK receives it and a vector of installed
command symbols or an error.  Stopping the worker removes its bindings."
  (interactive "fTrusted Chez commands: ")
  (cf-emacs-chez--check-options callback)
  (let ((path (expand-file-name script)))
    (cf-emacs-chez-start
     path
     (lambda (proc reply)
       (let ((result
              (if (not (vectorp reply)) reply
                (condition-case err
                    (cf-emacs-chez--install proc path)
                  ((error quit) (cf-emacs-chez-stop proc) err)))))
         (cond (callback (funcall callback proc result))
               ((vectorp result)
                (message "Loaded %s" (mapconcat #'symbol-name result ", ")))
               (t (message "%s" (error-message-string result)))))))))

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
            ((or `[,_ "done"] `[,_ "done" ,_])
             (let ((tx (cf-emacs-rpc--channel-transaction channel)))
               (if (eq (car-safe tx) 'defer)
                   (progn
                     (unless (and (= 3 (length frame)) (vectorp (aref frame 2)))
                       (error "Missing Scheme command result"))
                     (setcdr tx (aref frame 2)))
                 (unless (= 2 (length frame)) (error "Unexpected command result"))))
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
      (let ((call (vector (cf-emacs-rpc--channel-sequence channel)
                          command (cf-emacs-rpc--views channel)))
            (tx (cf-emacs-rpc--channel-transaction channel)))
        (cf-emacs-rpc--send process (if (eq (car-safe tx) 'defer)
                                        (vconcat call (vector (cdr tx)))
                                      call)))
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

(defun cf-emacs-chez--begin (process command buffers callback resources file &optional transaction)
  (let ((worker (cf-emacs-chez--worker process)))
    (when (cf-emacs-chez--worker-channel worker) (user-error "Chez worker is busy"))
    (unless (and (stringp command)
                 (seq-contains-p (cf-emacs-chez--worker-commands worker) command #'equal))
      (user-error "Unknown Chez command"))
    (cf-emacs-chez--check-options callback)
    (let* ((channel (cf-emacs-rpc--open command (or buffers (vector (current-buffer)))
                                        callback t nil resources transaction))
           (id (cf-emacs-chez--worker-sequence worker)))
      (setf (cf-emacs-rpc--channel-sequence channel) id)
      (process-put (cf-emacs-chez--worker-stderr worker) 'diagnostics nil)
      (cf-emacs-chez--arm process worker channel)
      (if file
          (cf-emacs-chez--read process worker command channel file)
        (cf-emacs-chez--send process command channel))
      process)))

(defun cf-emacs-chez--invoke (process command buffers args)
  "Return [PROPOSALS RESULT] without publishing any edits.
ARGS is an invocation-local vector for a two-argument Scheme handler.
On keyboard quit cancel only this call.  Never retry a mutation."
  (unless (and (vectorp args) (< (string-bytes (json-serialize args)) 60000))
    (user-error "Invalid or oversized Chez arguments"))
  (let (reply pending)
    (unwind-protect
        (progn
          (setq pending
                (cf-emacs-chez--begin process command buffers
                                      (lambda (value) (setq reply value))
                                      nil nil (cons 'defer args)))
          (while (not reply) (accept-process-output process 0.05))
          (if (vectorp reply) reply (signal (car reply) (cdr reply))))
      (when (and pending (not reply) (process-get process 'cf-chez-worker))
        (cf-emacs-chez-stop process)))))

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
