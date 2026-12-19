;;; cf-emacs-peer-rpc.el --- Local peer protocol over pipes -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Host-selected sessions for a trusted child.  Requests and responses
;; are UTF-8 JSON arrays terminated by LF.  Only the host opens reviews.

;;; Code:
(require 'cf-emacs-peer)
(require 'button)

(declare-function internal--process-send-frame "process.c" (process frame))

(cl-defstruct (cf-emacs-rpc--channel (:constructor cf-emacs-rpc--channel-create))
  peers multi sealed stderr callback reviewer (sequence 0) chunks (bytes 0) submitted done
  transaction rejected)

(defun cf-emacs-rpc--reply (peer id value)
  (vector id (cf-emacs-peer-revision peer) (cf-emacs-peer-cursor peer)
          (cf-emacs--snapshot-size (cf-emacs-peer-snapshot peer)) value))

(defun cf-emacs-rpc--operation (channel slot request budget)
  "Run a revision-checked REQUEST on SLOT with a read BUDGET in characters."
  (let* ((peer (aref (cf-emacs-rpc--channel-peers channel) slot))
         (rev (cf-emacs-peer-revision peer))
         (value :null))
    (unless (eql rev (aref request 2)) (error "Stale peer revision"))
    (pcase request
      (`[,_ "move" ,_ ,offset] (cf-emacs-peer-move peer rev offset))
      (`[,_ "edit" ,_ ,edits] (cf-emacs-peer-edit peer rev edits))
      (`[,_ "replace-from" ,_ ,source ,lo ,hi ,a ,b]
       ;; Read another slot's original root, never its partially edited
       ;; branch.  This makes simultaneous swaps independent of row order.
       (let ((peers (cf-emacs-rpc--channel-peers channel)))
         (unless (and (cf-emacs-rpc--channel-transaction channel)
                      (natnump source) (< source (length peers)))
           (error "Invalid transaction source"))
         (let* ((input (cf-emacs-peer--base (aref peers source)))
                (fragment (internal--snapshot-slice (cf-emacs--snapshot-storage input) lo hi)))
           (cf-emacs-peer-edit peer rev (vector (vector a b fragment))))))
      (`[,_ "copy-range" ,_ ,source ,start ,end ,at]
       (unless (cf-emacs-rpc--channel-multi channel) (error "Invalid peer operation"))
       (cf-emacs-peer-copy-range peer rev source start end at))
      ((or `[,_ "navigate" ,_ ,offset] `[,_ "navigate" ,_ ,offset ,_])
       (unless (cf-emacs-rpc--channel-multi channel) (error "Invalid peer operation"))
       (let ((start (and (= (length request) 5) (aref request 4))))
         (cf-emacs-peer--navigation peer rev offset start)
         ;; Seal only.  Wait for the final acknowledgement or clean exit.
         (aset (cf-emacs-rpc--channel-sealed channel) slot (cons offset start))))
      (`[,_ "submit" ,_ ,edits]
       (unless (cf-emacs-rpc--channel-multi channel) (error "Invalid peer operation"))
       ;; A validation failure must leave the slot open at its old revision.
       (cf-emacs-peer-edit peer rev edits)
       (aset (cf-emacs-rpc--channel-sealed channel) slot 'submit))
      (`[,_ "submit" ,_] (aset (cf-emacs-rpc--channel-sealed channel) slot 'submit))
      (`[,_ "discard" ,_]
       (unless (cf-emacs-rpc--channel-multi channel) (error "Invalid peer operation"))
       (aset (cf-emacs-rpc--channel-sealed channel) slot 'discard))
      (_
       (let ((op (aref request 1)))
         (unless (and (<= (length request) 5)
                      (or (cf-emacs-rpc--channel-multi channel)
                          (equal op "read")
                          (and (equal op "line") (= (length request) 3))))
           (error "Invalid peer operation"))
         (setq value (cf-emacs-peer--query
                      peer rev (cons op (append (seq-subseq request 3) nil)) budget)))))
    (cf-emacs-rpc--reply peer (aref request 0) value)))

(defun cf-emacs-rpc--batch (channel requests)
  "Route one round of REQUESTS, preserving request order in the reply."
  (let* ((peers (cf-emacs-rpc--channel-peers channel))
         (sealed (cf-emacs-rpc--channel-sealed channel))
         (count (length peers))
         (seen (make-bool-vector count nil))
         (budget 8192))
    (unless (and (vectorp requests) (<= 1 (length requests) count))
      (error "Invalid peer round size"))
    (vconcat
     (mapcar
      (lambda (request)
        (unless (and (vectorp request) (>= (length request) 3))
          (error "Invalid peer request"))
        (let ((slot (aref request 0)))
          (unless (and (natnump slot) (< slot count) (not (aref seen slot)))
            (error "Invalid or duplicate peer slot"))
          (aset seen slot t)
          (let ((peer (aref peers slot)))
            (cond
             ((aref sealed slot) (vector slot :null :null :null ["error" "closed"]))
             ((not (eql (aref request 2) (cf-emacs-peer-revision peer)))
              (cf-emacs-rpc--reply peer slot ["error" "stale"]))
             (t
              (condition-case nil
                  (let* ((reply (cf-emacs-rpc--operation channel slot request budget))
                         (value (aref reply 4)))
                    (cond ((stringp value) (cl-decf budget (length value)))
                          ((and (equal (aref request 1) "line") (= (length value) 3))
                           (cl-decf budget (length (aref value 2)))))
                    (when (eq (aref sealed slot) 'discard) (cf-emacs-peer-close peer))
                    reply)
                (error (cf-emacs-rpc--reply peer slot ["error" "invalid"]))))))))
      requests))))

(defun cf-emacs-rpc--views (channel)
  "Return initial views in host slot order."
  (let ((peers (cf-emacs-rpc--channel-peers channel)))
    (cl-map 'vector (lambda (peer slot) (cf-emacs-rpc--reply peer slot :null))
            peers (number-sequence 0 (1- (length peers))))))

(defun cf-emacs-rpc--request (channel request)
  "Execute one REQUEST on CHANNEL and return a response vector."
  (let* ((peers (cf-emacs-rpc--channel-peers channel))
         (multi (cf-emacs-rpc--channel-multi channel))
         (id (cf-emacs-rpc--channel-sequence channel))
         reply)
    (unless (and (vectorp request) (>= (length request) 3)
                 (eql id (aref request 0)))
      (error "Invalid peer request sequence"))
    (setq reply
          (cond
           ((zerop id)
            (unless (equal request (vector 0 "hello" (if multi 2 1)))
              (error "Unexpected peer protocol version"))
            (if multi
                (vector 0 (cf-emacs-rpc--views channel))
              (cf-emacs-rpc--reply (aref peers 0) 0 :null)))
           (multi
            (unless (and (= (length request) 3) (equal (aref request 1) "batch"))
              (error "Expected peer batch"))
            (vector id (cf-emacs-rpc--batch channel (aref request 2))))
           (t (cf-emacs-rpc--operation channel 0 request 8192))))
    ;; A handler may ignore a failed row and later submit all slots.
    ;; Never commit the successful subset of a failed transaction.
    (when (and (cf-emacs-rpc--channel-transaction channel)
               (seq-some (lambda (row)
                           (let ((value (aref row 4)))
                             (and (vectorp value) (= (length value) 2)
                                  (equal "error" (aref value 0)))))
                         (aref reply 1)))
      (setf (cf-emacs-rpc--channel-rejected channel) t))
    (setf (cf-emacs-rpc--channel-submitted channel)
          (seq-every-p #'identity (cf-emacs-rpc--channel-sealed channel)))
    (cl-incf (cf-emacs-rpc--channel-sequence channel))
    reply))

(defun cf-emacs-rpc--frame (channel chunk)
  "Return a complete request vector, or nil while awaiting more bytes."
  (when (> (cl-incf (cf-emacs-rpc--channel-bytes channel) (length chunk)) 65536)
    (error "Peer frame exceeds 65536 bytes"))
  (push chunk (cf-emacs-rpc--channel-chunks channel))
  (when-let* ((end (string-search "\n" chunk)))
    (unless (= end (1- (length chunk))) (error "Pipelined peer requests"))
    ;; A UTF-8 scalar may span multiple chunks.  Parse only the full frame.
    (let* ((bytes (mapconcat #'identity (nreverse (cf-emacs-rpc--channel-chunks channel)) ""))
           (request (json-parse-string bytes)))
      (unless (vectorp request) (error "Expected a peer request vector"))
      (setf (cf-emacs-rpc--channel-bytes channel) 0
            (cf-emacs-rpc--channel-chunks channel) nil)
      request)))

(defun cf-emacs-rpc--send (process reply)
  (internal--process-send-frame process (concat (json-serialize reply) "\n")))

(defun cf-emacs-rpc--receive (channel process chunk)
  "Accumulate raw bytes until one complete request arrives."
  (when (cf-emacs-rpc--channel-submitted channel)
    (error "Unexpected data after peer submission"))
  (when (and (> (cf-emacs-rpc--channel-sequence channel) 0)
             (not (internal--process-snapshot-sent-p process)))
    (error "Peer sent a request before its reply was delivered"))
  (when-let* ((request (cf-emacs-rpc--frame channel chunk)))
    (cf-emacs-rpc--send process (cf-emacs-rpc--request channel request))))

(defun cf-emacs-rpc--reviews (channel)
  "Freeze each submitted slot independently after successful completion."
  (let ((peers (cf-emacs-rpc--channel-peers channel))
        (review (cf-emacs-rpc--channel-reviewer channel)))
    (if (cf-emacs-rpc--channel-multi channel)
        (cl-map 'vector
                (lambda (peer state)
                  (condition-case err
                      (pcase state
                        ('discard :discarded)
                        ('submit (funcall review peer (cf-emacs-peer-revision peer)))
                        (`(,offset . ,start)
                         (cf-emacs-peer-navigate peer (cf-emacs-peer-revision peer)
                                                 offset start))
                        (_ (error "Unsealed peer slot")))
                    (error err)))
                peers (cf-emacs-rpc--channel-sealed channel))
      (let ((peer (aref peers 0)))
        (funcall review peer (cf-emacs-peer-revision peer))))))

(defun cf-emacs-rpc--show-reviews (results)
  "List RESULTS without selecting a window or applying any edits."
  (let ((summary (generate-new-buffer "*Peer proposals*")))
    (with-current-buffer summary
      (special-mode)
      (let ((inhibit-read-only t))
        (insert "Select a proposal with RET.  Each review applies separately.\n\n")
        (cl-loop for result across results for slot from 0 do
                 (insert (format "Session %d    " slot))
                 (cond
                  ((bufferp result)
                   (insert-text-button
                    (buffer-name result) 'follow-link t 'review result
                    'action (lambda (button)
                              (let ((review (button-get button 'review)))
                                (unless (buffer-live-p review) (user-error "Review closed"))
                                (pop-to-buffer review)))))
                  ((eq result 0) (insert "No changes"))
                  ((eq result :navigated) (insert "Window updated"))
                  ((eq result :discarded) (insert "Discarded"))
                  (t (insert (error-message-string result))))
                 (insert "\n"))
        (goto-char (point-min))
        (set-buffer-modified-p nil)))
    (display-buffer summary '(nil (inhibit-same-window . t)))))

(defun cf-emacs-rpc--finish (channel process &optional failure)
  "Deliver reviews once, discarding all slots on transport failure."
  (unless (cf-emacs-rpc--channel-done channel)
    (setf (cf-emacs-rpc--channel-done channel) t)
    (set-process-sentinel process #'ignore)
    (set-process-filter process #'ignore)
    (let* ((peers (cf-emacs-rpc--channel-peers channel))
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
                          (cf-emacs-rpc--reviews channel))
                      (error err)))
              (when (process-live-p process) (delete-process process))
              (delete-process stderr)
              (mapc #'cf-emacs-peer-close peers))))
      (cond (callback (funcall callback result))
            ((vectorp result) (cf-emacs-rpc--show-reviews result))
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
  (cf-emacs-rpc--start command (vector (current-buffer)) callback nil))

(defun cf-emacs-peer-run-many (command buffers &optional callback resources)
  "Launch trusted local COMMAND with one private branch per entry in BUFFERS.
BUFFERS is a vector of 1 to 16 live buffers.  Repeating a buffer creates
alternative branches.  Interactively compare two branches of this buffer.
The program can read all accessible text in every supplied buffer.
RESOURCES, if given, is a parallel vector of nil or grants from
`cf-emacs-peer-resources'.  The child can read all granted data.
NAVIGATE grants allow one window movement after a clean exit.
CALLBACK receives reviews, zeros, :navigated, :discarded or errors in
buffer order, or a single error on transport failure.  Without CALLBACK
display a summary.  Return the process as in `cf-emacs-peer-run'."
  (interactive (list (split-string-and-unquote (read-string "Trusted v2 peer program: "))
                     (vector (current-buffer) (current-buffer))))
  (cf-emacs-rpc--start command buffers callback t nil resources))

(defun cf-emacs-rpc--open (name buffers callback multi reviewer resources &optional transaction)
  "Open fresh branches for one invocation, releasing partial grants on error."
  (unless (and (vectorp buffers) (<= 1 (length buffers) 16)
               (seq-every-p #'buffer-live-p buffers))
    (user-error "Expected 1 to 16 live buffers"))
  (unless (or (null resources)
              (and multi (vectorp resources) (= (length resources) (length buffers))
                   (seq-every-p (lambda (r) (or (null r) (cf-emacs-peer-resources-p r)))
                                resources)))
    (user-error "Expected one resource entry per peer"))
  (let ((peers (make-vector (length buffers) nil)) windows opened)
    (unwind-protect
        (progn
          (dotimes (slot (length peers))
            (let ((grant (and resources (aref resources slot))))
              (when (and grant (cf-emacs-peer-resources-navigate grant))
                (let ((window (cf-emacs-peer-resources-window grant)))
                  (when (memq window windows) (user-error "Duplicate navigation window"))
                  (push window windows)))
              (aset peers slot
                    (cf-emacs-peer-open
                     (if multi (format "%s #%d" name slot) name) (aref buffers slot)
                     grant))))
          (when transaction
            (cf-emacs--workspace-check
             (mapcar (lambda (peer) (list (cf-emacs-peer--base peer))) peers)))
          (setq opened
                (cf-emacs-rpc--channel-create
                 :peers peers :multi multi :callback callback :transaction transaction
                 :reviewer (or reviewer #'cf-emacs-peer-review)
                 :sealed (make-vector (length buffers) nil))))
      (unless opened
        (mapc (lambda (peer) (when peer (cf-emacs-peer-close peer))) peers)))))

(defun cf-emacs-rpc--start (command buffers callback multi &optional reviewer resources)
  "Run COMMAND for BUFFERS and send final reviews to CALLBACK.
MULTI selects v2.  REVIEWER defaults to `cf-emacs-peer-review' and
takes the same arguments.  Only the host chooses this function."
  (unless (cf-emacs-capability-p 'peer-pipe) (user-error "Peer pipes unavailable"))
  (unless (and (consp command) (proper-list-p command) (seq-every-p #'stringp command)
               (not (string-empty-p (car command))))
    (user-error "Expected a program and optional arguments"))
  (when (or (file-remote-p default-directory) (file-remote-p (car command)))
    (user-error "Choose a local directory and program"))
  (when (and callback (not (functionp callback))) (user-error "Expected a callback"))
  (let* ((channel (cf-emacs-rpc--open (file-name-nondirectory (car command))
                                      buffers callback multi reviewer resources))
         (peers (cf-emacs-rpc--channel-peers channel))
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
        (mapc #'cf-emacs-peer-close peers)))))

(provide 'cf-emacs-peer-rpc)
;;; cf-emacs-peer-rpc.el ends here
