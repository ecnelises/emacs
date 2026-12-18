;;; cf-emacs-file.el --- Asynchronous local file reads -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Read one regular Unicode file using the CMake helper.  Only the editor
;; may apply its output, after verifying both the process and the target.

;;; Code:

(require 'cf-emacs-snapshot)

(declare-function internal--snapshot-fragment "editfns.c" (text))
(declare-function internal--snapshot-utf8-chunks "editfns.c" (chunks limit))

(declare-function internal--process-match-next-output "process.c"
                  (process storage before remaining))
(declare-function internal--snapshot-match-block "editfns.c" (storage block before after))
(declare-function internal--snapshot-slice "editfns.c" (storage start end))
(declare-function internal--snapshot-load "editfns.c" (fragment))

(defconst cf-emacs--file-codings
  [utf-8-unix utf-8-dos utf-8-mac nil
   utf-8-with-signature-unix utf-8-with-signature-dos utf-8-with-signature-mac nil
   utf-16le-unix utf-16le-dos utf-16le-mac nil
   utf-16le-with-signature-unix utf-16le-with-signature-dos utf-16le-with-signature-mac nil
   utf-16be-unix utf-16be-dos utf-16be-mac nil
   utf-16be-with-signature-unix utf-16be-with-signature-dos utf-16be-with-signature-mac]
  "Unicode modes indexed by the flags in core/file-version.h.")

(cl-defstruct (cf-emacs--read (:constructor cf-emacs--make-read))
  (header "") visit coding version expected (bytes 0) (characters 0)
  (pending 0) (deliveries 0) chunks fragments failure base (prefix 0) (suffix 0))

(defconst cf-emacs--read-block (* 1024 1024)
  "Maximum UTF-8 bytes per immutable file fragment.")

(defconst cf-emacs--read-max-deliveries 1024
  "Maximum number of pipe strings retained before indexing a fragment.")

(defun cf-emacs--remember-run (state start count origin)
  "Keep COUNT matched characters at START from ORIGIN in STATE."
  (let ((last (car (cf-emacs--read-fragments state))))
    (if (and last (integerp (aref last 2)) (= start (aref last 1))
             (= origin (+ (aref last 2) (- start (aref last 0)))))
        (aset last 1 (+ start count))
      (push (vector start (+ start count) origin) (cf-emacs--read-fragments state)))))

(defun cf-emacs--match-read (state storage count before after)
  "Compare COUNT characters of STORAGE in STATE, with BEFORE and AFTER bytes."
  (pcase-let* ((base (cf-emacs--read-base state))
               (start (cf-emacs--read-characters state))
               (`[,left ,right ,origin]
                (internal--snapshot-match-block base storage before after)))
    (when (= start (cf-emacs--read-prefix state))
      (cl-incf (cf-emacs--read-prefix state) left))
    (setf (cf-emacs--read-suffix state)
          (if (= right count) (+ count (cf-emacs--read-suffix state)) right))
    ;; A later mismatch can make a matching block part of the edit.
    ;; Remember its original coordinates instead of holding a second copy.
    (unless (= (+ start count) (cf-emacs--read-prefix state))
      (if (= right count)
          (cf-emacs--remember-run state start count origin)
        (push (vector start (+ start count) storage) (cf-emacs--read-fragments state))))))

(defun cf-emacs--replacement-read (state old-size)
  "Return a single edit for STATE against OLD-SIZE characters, or nil."
  (let* ((size (cf-emacs--read-characters state))
         (start (cf-emacs--read-prefix state))
         (suffix (min (cf-emacs--read-suffix state) (- (min old-size size) start)))
         (end (- size suffix))
         (old-end (- old-size suffix))
         parts)
    (unless (= start end old-end)
      (pcase-dolist (`[,first ,last ,part] (cf-emacs--read-fragments state))
        (when (and (< first end) (> last start))
          (let ((lo (- (max first start) first))
                (hi (- (min last end) first)))
            (push (cond ((integerp part)
                         (internal--snapshot-slice (cf-emacs--read-base state)
                                                   (+ part lo) (+ part hi)))
                        ((and (zerop lo) (= hi (- last first))) part)
                        (t (internal--snapshot-slice part lo hi)))
                  parts))))
      (list (vector start old-end
                    (if (and parts (null (cdr parts))) (car parts)
                      (internal--snapshot-fragment (vconcat parts))))))))

(defun cf-emacs--freeze-read (state &optional more)
  "Freeze pending UTF-8 bytes in STATE, retaining a tail if MORE will arrive."
  (let ((chunks (nreverse (cf-emacs--read-chunks state)))
        (pending (cf-emacs--read-pending state)))
    ;; Bound the descriptor array even for one-byte pipe reads.  Leave
    ;; one byte for lookahead when flushing a short, unfinished block.
    (while (or (> pending (if more cf-emacs--read-block 0))
               (>= (cf-emacs--read-deliveries state) cf-emacs--read-max-deliveries))
      (pcase-let ((`[,bytes ,count ,storage]
                   (internal--snapshot-utf8-chunks
                    (vconcat chunks)
                    (if more (min (1- pending) cf-emacs--read-block)
                      cf-emacs--read-block))))
        (if (cf-emacs--read-base state)
            (let ((before (- (cf-emacs--read-bytes state) pending)))
              (cf-emacs--match-read state storage count before
                                    (- (cf-emacs--read-expected state) before bytes)))
          (push storage (cf-emacs--read-fragments state)))
        (cl-incf (cf-emacs--read-characters state) count)
        (cl-decf pending bytes)
        ;; Retain whole deliveries where possible.  Only a cut inside a
        ;; delivery needs a new string for the unconsumed tail.
        (while (and chunks (>= bytes (length (car chunks))))
          (cl-decf bytes (length (pop chunks))))
        (when (> bytes 0)
          (setcar chunks (substring (car chunks) bytes)))
        (setf (cf-emacs--read-deliveries state) (length chunks))))
    (setf (cf-emacs--read-chunks state) (nreverse chunks)
          (cf-emacs--read-pending state) pending)))

(defun cf-emacs--receive-match (state match)
  "Consume a verified scalar-aligned MATCH from the private process filter."
  ;; The match starts on a complete scalar.  Pending earlier bytes must
  ;; therefore end on a complete scalar too, or this stream is invalid.
  (when (> (cf-emacs--read-pending state) 0)
    (cf-emacs--freeze-read state))
  (pcase-let* ((`[,bytes ,count ,origin ,prefix ,suffix] match)
               (before (cf-emacs--read-bytes state))
               (after (- (cf-emacs--read-expected state) before bytes))
               (start (cf-emacs--read-characters state))
               (in-prefix (= start (cf-emacs--read-prefix state))))
    (when (< after 0) (error "Excess file data"))
    (cond
     ((and in-prefix prefix)
      ;; An overlapping suffix is clipped to the end of the prefix.
      (cl-incf (cf-emacs--read-prefix state) count))
     ((and (not in-prefix) suffix)
      (cl-incf (cf-emacs--read-suffix state) count)
      (cf-emacs--remember-run state start count origin))
     (t
      ;; At the transition we also need a partial match on the other
      ;; side.  Slice shared leaves and use the ordinary block comparison.
      (cf-emacs--match-read
       state (internal--snapshot-slice (cf-emacs--read-base state)
                                       origin (+ origin count))
       count before after)))
    (cl-incf (cf-emacs--read-characters state) count)
    (cl-incf (cf-emacs--read-bytes state) bytes)))

(defun cf-emacs--receive-read (state text)
  "Parse the file header and stage raw UTF-8 bytes from TEXT."
  (unless (cf-emacs--read-expected state)
    (let* ((end (string-search "\n" text))
           (header (concat (cf-emacs--read-header state) (substring text 0 end))))
      (unless (and (< (length header) 224)
                   (string-match-p "\\`[-0-9 ]*\\'" header)
                   (not (string-match-p "[0-9]\\{21\\}" header)))
        (error "Invalid file header"))
      (if end
          (let ((fields (split-string header " ")))
            (unless (and (= (length fields) (if (cf-emacs--read-visit state) 9 7))
                         (seq-every-p (lambda (field)
                                        (string-match-p "\\`-?[0-9]+\\'" field))
                                      fields))
              (error "Invalid file version"))
            (let* ((values (mapcar #'string-to-number fields))
                   (flags (or (nth 7 values) 0))
                   (size (or (nth 8 values) (car values))))
              (unless (and (<= 0 flags) (< flags (length cf-emacs--file-codings))
                           (aref cf-emacs--file-codings flags)
                           (if (< flags 8)
                               (<= 0 size (car values))
                             ;; Up to three UTF-8 bytes per UTF-16 code unit.
                             (and (/= 0 (logand flags 4))
                                  (>= (car values) 2) (zerop (% (car values) 2))
                                  (<= 0 size (* 3 (1- (/ (car values) 2)))))))
                (error "Invalid file coding or size"))
              (setf (cf-emacs--read-version state) (seq-take values 7)
                    (cf-emacs--read-expected state) size
                    (cf-emacs--read-coding state) (aref cf-emacs--file-codings flags)))
            (setq text (substring text (1+ end))))
        (setf (cf-emacs--read-header state) header)
        (setq text ""))))
  (unless (zerop (length text))
    (cl-incf (cf-emacs--read-bytes state) (string-bytes text))
    (when (> (cf-emacs--read-bytes state) (cf-emacs--read-expected state))
      (error "Excess file data"))
    (push text (cf-emacs--read-chunks state))
    (cl-incf (cf-emacs--read-deliveries state))
    (cl-incf (cf-emacs--read-pending state) (string-bytes text))
    (let ((more (< (cf-emacs--read-bytes state) (cf-emacs--read-expected state))))
      (when (or (not more) (> (cf-emacs--read-pending state) cf-emacs--read-block)
                (>= (cf-emacs--read-deliveries state) cf-emacs--read-max-deliveries))
        (cf-emacs--freeze-read state more)))))

(defun cf-emacs--file-reader ()
  "Return the absolute name of this build's file reader, if available."
  (let ((reader (expand-file-name "cf-read-file" exec-directory)))
    (and (fboundp 'internal--snapshot-utf8-chunks)
         (fboundp 'internal--snapshot-fragment)
         (file-regular-p reader) (file-executable-p reader) reader)))

(defun cf-emacs--read-result (process state)
  "Check PROCESS and join the validated fragments from STATE."
  (unless (eq (process-status process) 'exit)
    (error "File read cancelled or interrupted"))
  (pcase (process-exit-status process)
    (0 nil)
    (2 (error "Cannot open local file"))
    (3 (error "Expected a regular file"))
    (4 (error "File changed while reading"))
    (5 (error "File contains invalid UTF-8"))
    (7 (error "File contains invalid UTF-16"))
    (_ (error "File reader failed")))
  (unless (equal (cf-emacs--read-expected state) (cf-emacs--read-bytes state))
    (error "Incomplete file read"))
  (cf-emacs--freeze-read state)
  (unless (cf-emacs--read-base state)
    (let ((parts (cf-emacs--read-fragments state)))
      (if (and parts (null (cdr parts))) (car parts)
        (internal--snapshot-fragment (vconcat (nreverse parts)))))))

(defun cf-emacs--local-read-path (file)
  "Expand FILE and reject paths requiring file handlers."
  (let ((path (expand-file-name file)))
    (when (or (file-remote-p path) (find-file-name-handler path 'insert-file-contents)
              (string-search "\0" path))
      (user-error "Expected a plain local file name"))
    path))

(defun cf-emacs--discard-read (state)
  "Drop pending text and frozen roots in STATE before calling user code."
  (setf (cf-emacs--read-base state) nil
        (cf-emacs--read-chunks state) nil
        (cf-emacs--read-fragments state) nil
        (cf-emacs--read-pending state) 0
        (cf-emacs--read-deliveries state) 0))

(defun cf-emacs--abort-read (process state failure)
  "Stop PROCESS and preserve FAILURE for the completion callback."
  ;; Deleting a live process can call its sentinel synchronously.
  (setf (cf-emacs--read-failure state) failure)
  (cf-emacs--discard-read state)
  (set-process-filter process #'ignore)
  (when (process-live-p process) (delete-process process)))

(defun cf-emacs--pending-reads ()
  "Return live local file readers across buffers."
  (seq-filter (lambda (p) (and (cf-emacs--read-p (process-get p 'cf-file-read))
                               (process-live-p p)))
              (process-list)))

(defun cf-emacs-cancel-file-read (&optional process)
  "Cancel a pending asynchronous insertion, replacement or visit from any buffer.
Interactively choose among simultaneous reads.  From Lisp specify the
returned PROCESS when multiple reads are active.  The original callback
receives a cancellation error."
  (interactive
   (let ((jobs (cf-emacs--pending-reads)))
     (when (cdr jobs)
       (let ((choices
              (mapcar (lambda (p)
                        (cons (format "%s  %s  [%s]"
                                      (let ((state (process-get p 'cf-file-read)))
                                        (cond ((cf-emacs--read-base state) "Replace")
                                              ((cf-emacs--read-visit state) "Visit")
                                              (t "Insert")))
                                      (cadr (process-command p)) (process-name p))
                              p))
                      jobs)))
         (list (or (cdr (assoc (completing-read "Cancel read: " choices nil t) choices))
                   (user-error "No read selected")))))))
  (let ((jobs (cf-emacs--pending-reads)))
    (unless process
      (when (cdr jobs) (user-error "Specify which read to cancel"))
      (setq process (car jobs)))
    (unless (memq process jobs) (user-error "No matching file read"))
    (cf-emacs--abort-read process (process-get process 'cf-file-read)
                          '(error "File read cancelled"))))

(defun cf-emacs--filter-read (process state target text filter)
  "Stage TEXT received by FILTER from PROCESS while TARGET remains usable."
  (condition-case err
      (progn
        ;; A temporary restriction can be restored.  A dead buffer or
        ;; changed character tick cannot recover.
        (when target
          (let ((buffer (cf-emacs--snapshot-buffer target)))
            (unless (and (buffer-live-p buffer)
                         (= (cf-emacs--snapshot-tick target)
                            (buffer-chars-modified-tick buffer)))
              (error (if (cf-emacs--read-base state) "File replacement target changed"
                       "File insertion target changed")))))
        (if (vectorp text)
            (cf-emacs--receive-match state text)
          (cf-emacs--receive-read state text))
        ;; A wrapper installed by a caller must still receive strings.
        (when (and (cf-emacs--read-base state)
                   (cf-emacs--read-expected state)
                   (eq (process-filter process) filter)
                   (fboundp 'internal--process-match-next-output))
          (let* ((before (cf-emacs--read-bytes state))
                 (remaining (- (cf-emacs--read-expected state) before)))
            (when (>= remaining 4096)
              (internal--process-match-next-output
               process (cf-emacs--read-base state) before remaining)))))
    ((error quit) (cf-emacs--abort-read process state err))))

(defun cf-emacs--read-file (path finish callback &optional target replace)
  "Read PATH, run FINISH with storage and state, and deliver to CALLBACK.
TARGET captures the destination.  Detect coding for REPLACE and visits."
  (let* ((reader (or (cf-emacs--file-reader) (user-error "File reader unavailable")))
         (default-directory exec-directory)
         ;; Avoid accumulating multiple blocks in a single filter call.
         (read-process-output-max (min read-process-output-max cf-emacs--read-block))
         (state (cf-emacs--make-read
                 :visit (or replace (not target))
                 :base (and replace (cf-emacs--snapshot-storage target))))
         (sentinel
          (lambda (process _event)
            (when (and state (memq (process-status process) '(exit signal)))
              (let ((read-state state))
                (setq state nil)
                (process-put process 'cf-file-read nil)
                (set-process-sentinel process #'ignore)
                (set-process-filter process #'ignore)
                (funcall callback
                         (unwind-protect
                             (or (cf-emacs--read-failure read-state)
                                 (condition-case err
                                     (funcall finish (cf-emacs--read-result process read-state)
                                              read-state)
                                   ((error quit) err)))
                           (cf-emacs--discard-read read-state)))))))
         (filter (letrec ((receive
                            (lambda (p text)
                              (when state (cf-emacs--filter-read p state target text receive)))))
                   receive))
         (process
          (make-process
           :name "cf-read-file" :buffer nil
           :command (if (cf-emacs--read-visit state)
                        (list reader path "--visit") (list reader path))
           :connection-type 'pipe :coding 'no-conversion :noquery t
           :filter filter
           :sentinel sentinel)))
    (process-put process 'cf-file-read state)
    process))

(defun cf-emacs-file-snapshot-async (file callback)
  "Read local UTF-8 or BOM-marked UTF-16 FILE into a detached Unicode snapshot.
Use the same BOM and newline detection as `cf-emacs-find-file-async'.
No buffer is visited and no file hooks run.  CALLBACK receives the
immutable snapshot or an error object.  Return a reader process that
can be cancelled with `cf-emacs-cancel-file-read'."
  (unless (functionp callback) (user-error "Expected a completion function"))
  (cf-emacs--read-file
   (cf-emacs--local-read-path file)
   (lambda (storage state)
     (cf-emacs--snapshot-create :size (cf-emacs--read-characters state)
                                :storage storage))
   callback))

(defun cf-emacs-insert-file-async (file &optional callback)
  "Insert local UTF-8 FILE at the current point when reading finishes.
Keep CR, LF and any leading byte order mark.  Reject non-regular files,
file name handlers, invalid UTF-8 and stale targets.  Moving point alone
does not redirect the insertion.  The target must have undo enabled.
Return a process, cancellable with `cf-emacs-cancel-file-read'.
CALLBACK receives the character count on success or an error on failure."
  (interactive "FInsert local UTF-8 file asynchronously: ")
  (barf-if-buffer-read-only)
  (when (eq buffer-undo-list t) (user-error "Enable undo first"))
  (let ((path (cf-emacs--local-read-path file))
        (snapshot (cf-emacs-buffer-snapshot))
        (offset (- (point) (point-min)))
        (visited buffer-file-name))
    (cf-emacs--read-file
     path
     (lambda (fragment state)
       (unless (and (cf-emacs-snapshot-current-p snapshot)
                    (equal visited (buffer-local-value
                                    'buffer-file-name (cf-emacs--snapshot-buffer snapshot))))
         (error "File insertion target changed"))
       (let ((inhibit-read-only nil))
         (cf-emacs--apply-batch snapshot (list (vector offset offset fragment))))
       (cf-emacs--read-characters state))
     (or callback
         (lambda (result)
           (if (integerp result) (message "Inserted %d characters" result)
             (message "%s" (error-message-string result)))))
     snapshot)))

(defun cf-emacs--file-version (attributes)
  "Return the reader's version tuple for local file ATTRIBUTES."
  (when attributes
    (let ((mtime (time-convert (file-attribute-modification-time attributes) 1000000000))
          (ctime (time-convert (file-attribute-status-change-time attributes) 1000000000)))
      (list (file-attribute-size attributes)
            (file-attribute-inode-number attributes)
            (file-attribute-device-number attributes)
            (floor (car mtime) (cdr mtime)) (mod (car mtime) (cdr mtime))
            (floor (car ctime) (cdr ctime)) (mod (car ctime) (cdr ctime))))))

(defun cf-emacs-replace-from-file-async (file &optional callback)
  "Replace accessible text from UTF-8 or BOM-marked UTF-16 FILE in one undo step.
Decode the signature and uniform line endings as for an async visit.
Keep the visited file name, coding and saved version.  Reject changes
to the destination or file during the read.  Return a process that
can be cancelled with `cf-emacs-cancel-file-read'.  CALLBACK receives
the count of inserted characters in the changed range or an error."
  (interactive "fReplace accessible text from local Unicode file: ")
  (barf-if-buffer-read-only)
  (when (eq buffer-undo-list t) (user-error "Enable undo first"))
  (unless (and (fboundp 'internal--snapshot-match-block)
               (fboundp 'internal--snapshot-slice))
    (user-error "Native snapshot comparison unavailable"))
  (let ((path (cf-emacs--local-read-path file))
        (snapshot (cf-emacs-buffer-snapshot))
        (visited buffer-file-name))
    (cf-emacs--read-file
     path
     (lambda (_ state)
       (unless (equal (cf-emacs--read-version state)
                      (cf-emacs--file-version (file-attributes (file-truename path))))
         (error "File changed before replacement"))
       (unless (and (cf-emacs-snapshot-current-p snapshot)
                    (equal visited (buffer-local-value
                                    'buffer-file-name (cf-emacs--snapshot-buffer snapshot))))
         (error "File replacement target changed"))
       (let* ((inhibit-read-only nil)
              (size (cf-emacs--snapshot-size snapshot))
              (batch (cf-emacs--replacement-read state size)))
         (cf-emacs--apply-batch snapshot batch)
         (if batch (+ (- (cf-emacs--read-characters state) size)
                      (- (aref (car batch) 1) (aref (car batch) 0)))
           0)))
     (or callback
         (lambda (result)
           (if (integerp result) (message "Applied file changes (%d inserted)" result)
             (message "%s" (error-message-string result)))))
     snapshot t)))

(defun cf-emacs--visit-read (path fragment version coding)
  "Visit PATH using FRAGMENT and CODING if VERSION still matches the file."
  (or (find-buffer-visiting path)
      (let ((buffer (create-file-buffer path))
            published)
        (unwind-protect
            (with-current-buffer buffer
              (set-buffer-multibyte t)
              (let ((buffer-undo-list t))
                (internal--snapshot-load fragment))
              (set-buffer-modified-p nil)
              (set-buffer-auto-saved)
              (setq buffer-file-name path)
              (set-visited-file-modtime)
              (let* ((true (file-truename path))
                     (attrs (file-attributes true)))
                (unless (and (equal version (cf-emacs--file-version attrs))
                             (time-equal-p (visited-file-modtime)
                                           (file-attribute-modification-time attrs)))
                  (error "File changed before visit"))
                (let ((coding-system-for-read coding)
                      (last-coding-system-used coding))
                  (after-insert-file-set-coding (buffer-size) t))
                ;; From here hooks may edit or display the buffer.  Keep
                ;; those edits even if a later hook signals an error.
                (files--record-visited-version path (file-attribute-status-change-time attrs))
                (setq published t)
                (files--finish-visit path (abbreviate-file-name true)
                                     (file-attribute-file-identifier attrs)
                                     nil nil nil)
                (unless (buffer-live-p buffer) (error "Visiting buffer killed"))
                buffer))
          (unless (or published (not (buffer-live-p buffer)))
            (with-current-buffer buffer
              (setq buffer-file-name nil)
              (let ((kill-buffer-query-functions nil)
                    (kill-buffer-hook nil))
                (kill-buffer buffer))))))))

(defun cf-emacs--visit-reporter (window)
  "Report the visit, displaying it only if WINDOW is still current."
  (let ((origin (and window (window-buffer window))))
    (lambda (result)
      (cond ((not (bufferp result))
             (message "%s" (error-message-string result)))
            ((and (eq window (selected-window))
                  (eq origin (window-buffer window)))
             (switch-to-buffer result))
            (t (message "Ready: %s" (buffer-name result)))))))

(defun cf-emacs-find-file-async (file &optional callback)
  "Visit a local UTF-8 or BOM-marked UTF-16 FILE, detecting line endings.
Use LF internally for uniform CRLF or CR.  Preserve mixed line endings.
Return a process, cancellable with `cf-emacs-cancel-file-read'.
CALLBACK receives a visiting buffer or an error.  If FILE is already visited,
deliver and return that buffer immediately without reloading it.
Interactive use selects the result if the original window is unchanged."
  (interactive "FVisit local Unicode file asynchronously: ")
  (let* ((path (cf-emacs--local-read-path file))
         (window (and (called-interactively-p 'interactive) (selected-window)))
         (deliver (or callback (cf-emacs--visit-reporter window)))
         (existing (find-buffer-visiting path)))
    (if existing
        (progn (funcall deliver existing) existing)
      (cf-emacs--read-file
       path (lambda (fragment state)
              (cf-emacs--visit-read path fragment (cf-emacs--read-version state)
                                    (cf-emacs--read-coding state)))
       deliver))))

(declare-function ns--open-file-sheet "nsfns.m" (action &optional save-name))

(defvar cf-emacs--panel-timer nil)

(defun cf-emacs-cancel-file-panel ()
  "Dismiss the pending file panel and notify its caller."
  (interactive)
  (when cf-emacs--panel-timer
    (ns--open-file-sheet t)))

(defun cf-emacs-read-file-panel-async (callback &optional directory save-name)
  "Choose one existing file on Cocoa, starting in DIRECTORY.
With a non-nil SAVE-NAME, suggest that basename in a Save As sheet.
Call CALLBACK with the path, or nil if canceled or the frame dies.
Only one panel may be pending.  Use `cf-emacs-cancel-file-panel'
to dismiss it before a selection is made."
  (unless (and (eq window-system 'ns) (fboundp 'ns--open-file-sheet))
    (user-error "Requires Cocoa file sheets"))
  (unless (functionp callback) (user-error "Expected a callback"))
  (when cf-emacs--panel-timer (user-error "File panel already active"))
  (let ((frame (selected-frame))
        (dir (cf-emacs--local-read-path (or directory default-directory)))
        (inhibit-quit t))
    (if save-name
        (progn
          (unless (and (stringp save-name)
                       (not (string-search "/" save-name))
                       (not (string-search "\0" save-name)))
            (user-error "Expected a file basename"))
          (ns--open-file-sheet dir save-name))
      (ns--open-file-sheet dir))
    (unwind-protect
        (setq cf-emacs--panel-timer
              (run-at-time
               0.05 0.05
               (lambda ()
                 (let ((result (ns--open-file-sheet (not (frame-live-p frame)))))
                   (when result
                     (cancel-timer cf-emacs--panel-timer)
                     (setq cf-emacs--panel-timer nil)
                     (funcall callback (and (stringp result) result)))))))
      (unless cf-emacs--panel-timer (ns--open-file-sheet t))))
  t)

(defun cf-emacs-open-file-panel ()
  "Choose and visit a local Unicode file asynchronously on Cocoa."
  (interactive)
  (unless (cf-emacs--file-reader) (user-error "File reader unavailable"))
  (let ((deliver (cf-emacs--visit-reporter (selected-window))))
    (cf-emacs-read-file-panel-async
     (lambda (path)
       (when path (cf-emacs-find-file-async path deliver))))))

(provide 'cf-emacs-file)
;;; cf-emacs-file.el ends here
