;;; cf-emacs-snapshot.el --- Versioned text edits -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Capture accessible Unicode text and commit character-indexed edits.
;; Buffer objects and ticks stay inside the editor.

;;; Code:

(require 'cl-lib)
(require 'timer)

(declare-function internal--check-buffer-writer "thread.c" ())
(declare-function internal--thread-on-exit "thread.c" (thread function))

(declare-function internal--buffer-snapshot "editfns.c" (&optional storage))
(declare-function internal--snapshot-line "editfns.c" (storage &optional line text))
(declare-function internal--snapshot-utf16 "editfns.c" (storage offset &optional reverse))
(declare-function internal--snapshot-slice "editfns.c" (storage start end))
(declare-function internal--snapshot-length "editfns.c" (storage))
(declare-function internal--snapshot-line-at "editfns.c" (storage offset))
(declare-function internal--snapshot-copy-text "editfns.c" (storage &optional start end))
(declare-function internal--snapshot-prepare-edits "editfns.c" (edits size &optional immediate))
(declare-function internal--snapshot-branch "editfns.c" (storage batch))
(declare-function internal--snapshot-commit "editfns.c" (storage batch))
(declare-function internal--snapshot-replace "editfns.c" (start end text))


(cl-defstruct (cf-emacs--snapshot (:constructor cf-emacs--snapshot-create)
                                 (:copier nil))
  (buffer nil :read-only t)
  (tick nil :read-only t)
  (begin nil :read-only t)
  (size nil :read-only t)
  (storage nil :read-only t))

(defun cf-emacs--unicode-text (text)
  "Reject TEXT that cannot round-trip as UTF-8 scalar values."
  (let ((case-fold-search nil))
    (when (string-match-p "[^\0-\ud7ff\ue000-\U0010ffff]" text)
      (user-error "Expected Unicode text without raw bytes or surrogates")))
  text)

(defun cf-emacs-buffer-snapshot (&optional buffer)
  "Capture the accessible Unicode text of BUFFER, defaulting to current.
Use `cf-emacs-snapshot-text' to read the result and `cf-emacs-apply-edits'
to submit edits to the original buffer.  Read-only buffers can be read."
  (with-current-buffer (or buffer (current-buffer))
    (unless enable-multibyte-characters (user-error "Expected a text buffer"))
    (let* ((source (current-buffer))
           (begin (point-min))
           (storage (if (fboundp 'internal--buffer-snapshot)
                        (internal--buffer-snapshot)
                      (cf-emacs--unicode-text
                       (buffer-substring-no-properties begin (point-max))))))
      (unless storage
        (user-error "Expected Unicode text without raw bytes or surrogates"))
      (cf-emacs--snapshot-create
       :buffer source :tick (buffer-chars-modified-tick) :begin begin
       :size (- (point-max) begin) :storage storage))))


(defun cf-emacs-snapshot-text (snapshot &optional start end)
  "Copy SNAPSHOT text from START to END without properties.
Offsets count characters from zero, excluding END.  Default to the
whole accessible text as captured, even after the source changes."
  (let ((storage (cf-emacs--snapshot-storage snapshot)))
    (if (stringp storage)
        (progn
          (unless (<= 0 (or start 0) (or end (length storage)) (length storage))
            (signal 'args-out-of-range (list start end)))
          (substring storage (or start 0) end))
      (internal--snapshot-copy-text storage start end))))

(defun cf-emacs--branch-batch (snapshot batch)
  "Derive an independent root from SNAPSHOT and a validated BATCH."
  (pcase-let ((`(,size . ,storage)
               (internal--snapshot-branch (cf-emacs--snapshot-storage snapshot) batch)))
    (cf-emacs--snapshot-create :size size :storage storage)))

(defun cf-emacs-snapshot-branch (snapshot edits)
  "Return a detached snapshot containing EDITS on SNAPSHOT.
Use the character ranges of `cf-emacs-apply-edits'.  The original source
may have changed or been killed.  The result supports reading, indexed
lines and further branches.  It has no source buffer to commit to."
  (cf-emacs--branch-batch
   snapshot (internal--snapshot-prepare-edits edits (cf-emacs--snapshot-size snapshot) t)))

(defun cf-emacs--replacement-length (text)
  "Count characters in a replacement string or frozen fragment."
  (if (stringp text) (length text) (internal--snapshot-length text)))

(defun cf-emacs-snapshot-fragment (snapshot)
  "Return immutable replacement text sharing the contents of SNAPSHOT.
Use this value in an edit vector for `cf-emacs-apply-edits' or
`cf-emacs-snapshot-branch'.  The fragment retains no source buffer."
  (if (cf-emacs--snapshot-buffer snapshot)
      (cf-emacs--snapshot-storage (cf-emacs-snapshot-branch snapshot []))
    (cf-emacs--snapshot-storage snapshot)))

(defun cf-emacs-snapshot-line-count (snapshot)
  "Count logical lines in SNAPSHOT, including an empty final line.
An empty snapshot has one line.  Only LF starts a new line."
  (internal--snapshot-line (cf-emacs--snapshot-storage snapshot)))

(defun cf-emacs-snapshot-line-range (snapshot line)
  "Return (START . END) for zero-based LINE in SNAPSHOT.
Offsets count characters from the captured accessible start.  END
is exclusive and follows the terminating LF when present.  Use these
offsets directly with `cf-emacs-apply-edits'."
  (cl-check-type line natnum)
  (internal--snapshot-line (cf-emacs--snapshot-storage snapshot) line))

(defun cf-emacs-snapshot-line-text (snapshot line)
  "Copy zero-based LINE of SNAPSHOT, including any terminating LF.
The result contains no text properties.  No other lines are copied."
  (cl-check-type line natnum)
  (internal--snapshot-line (cf-emacs--snapshot-storage snapshot) line t))

(defun cf-emacs-snapshot-line-at (snapshot offset)
  "Return the zero-based logical line at character OFFSET in SNAPSHOT.
The LF belongs to the line it terminates.  The end offset is valid."
  (internal--snapshot-line-at (cf-emacs--snapshot-storage snapshot) offset))

(defun cf-emacs-snapshot-utf16-offset (snapshot character)
  "Return the UTF-16 offset of CHARACTER in SNAPSHOT, or nil beyond EOF.
Both offsets count from zero at the captured accessible start."
  (internal--snapshot-utf16 (cf-emacs--snapshot-storage snapshot) character))

(defun cf-emacs-snapshot-utf16-character (snapshot offset)
  "Return the character offset of UTF-16 OFFSET in SNAPSHOT.
Return nil beyond EOF or inside a surrogate pair."
  (internal--snapshot-utf16 (cf-emacs--snapshot-storage snapshot) offset t))

(defun cf-emacs-snapshot-utf16-position (snapshot character)
  "Return (LINE . UTF-16-COLUMN) for character offset CHARACTER in SNAPSHOT.
Both coordinates count from zero.  LF terminates a line and CR counts
as one unit.  Signal an error for an invalid character offset."
  (let* ((line (cf-emacs-snapshot-line-at snapshot character))
         (start (car (cf-emacs-snapshot-line-range snapshot line))))
    (cons line (- (cf-emacs-snapshot-utf16-offset snapshot character)
                  (cf-emacs-snapshot-utf16-offset snapshot start)))))

(defun cf-emacs-snapshot-utf16-at (snapshot line column)
  "Return the character offset at zero-based LINE and UTF-16 COLUMN.
Use the same LF convention as `cf-emacs-snapshot-utf16-position'.
Return nil for a nonexistent line, a split surrogate pair or a column
past the line end.  Do not round or spill into the next line."
  (cl-check-type line natnum)
  (cl-check-type column natnum)
  (let ((count (cf-emacs-snapshot-line-count snapshot)))
    (when (< line count)
      (pcase-let* ((`(,start . ,end) (cf-emacs-snapshot-line-range snapshot line))
                   (limit (if (< (1+ line) count) (1- end) end)))
        (when (<= column (* 2 (- limit start)))
          (let ((offset (cf-emacs-snapshot-utf16-character
                         snapshot (+ (cf-emacs-snapshot-utf16-offset snapshot start)
                                     column))))
            (and offset (<= offset limit) offset)))))))

(defun cf-emacs-snapshot-current-p (snapshot)
  "Return non-nil if SNAPSHOT still matches its source text and bounds."
  (let ((source (cf-emacs--snapshot-buffer snapshot)))
    (and (buffer-live-p source)
         (with-current-buffer source
           (and enable-multibyte-characters
                (= (cf-emacs--snapshot-tick snapshot) (buffer-chars-modified-tick))
                (= (cf-emacs--snapshot-begin snapshot) (point-min))
                (= (cf-emacs--snapshot-size snapshot)
                   (- (point-max) (point-min))))))))

(defun cf-emacs--prepare-edits-fallback (edits size)
  "Validate EDITS against SIZE and copy them into descending order."
  (unless (vectorp edits) (error "Expected an array of edits"))
  (let ((last 0) prepared)
    (mapc (lambda (edit)
            (pcase edit
              (`[,(and (pred integerp) a) ,(and (pred integerp) b)
                 ,(and (pred stringp) text)]
               (unless (<= last a b size)
                 (error "Overlapping or out-of-range edits"))
               ;; Do not retain caller-owned vectors, strings or properties
               ;; across calls to buffer modification hooks.
               (push (vector a b (substring-no-properties
                                  (cf-emacs--unicode-text text)))
                     prepared)
               (setq last b))
              (_ (error "Invalid edit"))))
          edits)
    prepared))

(defun cf-emacs--commit-batch (begin batch storage)
  "Apply BATCH relative to BEGIN, updating native STORAGE when present."
  ;; A hook that rewrote the buffer must not run again during rollback.
  (let ((inhibited inhibit-modification-hooks)
        (inhibit-modification-hooks t))
    (save-excursion
      (save-restriction
        (atomic-change-group
          (let ((inhibit-modification-hooks inhibited)
                (buffer-access-fontify-functions nil))
            (with-undo-amalgamate
              (if (and storage (not (stringp storage)))
                  (internal--snapshot-commit storage batch)
                (pcase-dolist (`[,a ,b ,replacement] batch)
                  (internal--snapshot-replace (+ begin a) (+ begin b)
                                              replacement))))))))))

(defvar cf-emacs--committing nil
  "Base buffers with an active snapshot transaction on this call stack.")

(defun cf-emacs--commit-edits (begin batch &optional storage)
  "Commit BATCH relative to BEGIN and derive the next version of STORAGE."
  (internal--check-buffer-writer)
  ;; A before-change function may wait for another script while
  ;; the old tick still matches.  Include indirect buffers too.
  (let ((base (or (buffer-base-buffer) (current-buffer))))
    (when (memq base cf-emacs--committing)
      (error "Snapshot transaction already in progress"))
    (let ((cf-emacs--committing (cons base cf-emacs--committing)))
      (undo-boundary)
      (cf-emacs--commit-batch begin batch storage)
      (undo-boundary))))

(defun cf-emacs-apply-edits (snapshot edits)
  "Apply EDITS to the source of SNAPSHOT and return the edit count.
EDITS is a vector of [START END TEXT] vectors in ascending order.
TEXT can be a Unicode string or a `cf-emacs-snapshot-fragment' value.
Offsets count characters from zero, excluding END.  Reject stale
snapshots and overlapping ranges.  Commit as a single undo step."
  (cf-emacs--apply-batch
   snapshot
   (if (fboundp 'internal--snapshot-prepare-edits)
       (internal--snapshot-prepare-edits
        edits (cf-emacs--snapshot-size snapshot)
        (not (stringp (cf-emacs--snapshot-storage snapshot))))
     (cf-emacs--prepare-edits-fallback edits (cf-emacs--snapshot-size snapshot))))
  (length edits))

(defun cf-emacs-edit-async (snapshot compute callback)
  "Run COMPUTE on a detached copy of SNAPSHOT and commit on the main thread.
Call this on the main thread.  COMPUTE receives an immutable, detached
snapshot and returns an edit vector as for `cf-emacs-apply-edits'.
The worker must not edit buffers.  It should yield periodically during
long Lisp computations.  The main thread checks the original revision,
restriction and write permissions again before applying any edits.

Call CALLBACK on the main thread with (COUNT nil) on success, or
(nil CONDITION) on failure.  CONDITION is a pair (SYMBOL . DATA).
Return a timer.  Cancel it before dispatch with `cancel-timer'
to discard the result and callback.  Cancellation leaves COMPUTE running."
  (internal--check-buffer-writer)
  (unless (and (functionp compute) (functionp callback))
    (error "Expected worker and completion functions"))
  (unless (cf-emacs-snapshot-current-p snapshot)
    (error "Stale buffer snapshot"))
  (let* ((input (cf-emacs-snapshot-branch snapshot []))
         (worker
          (make-thread
           (lambda ()
             ;; Unhandled worker errors go to thread-last-error, shared
             ;; by all threads.  Carry this task's condition explicitly.
             (condition-case err
                 (let ((edits (funcall compute input)))
                   ;; Freeze mutable vectors and strings before handoff.
                   (cons t (internal--snapshot-prepare-edits
                            edits (cf-emacs--snapshot-size input) nil)))
               ((error quit) (cons nil err))))
           "snapshot edits" 'silently))
         (timer (timer-create))
         (deliver
          (lambda ()
            ;; Timer diagnostics retain the last few dispatched timers.
            ;; Release the closure holding the source and worker result.
            (timer-set-function timer #'ignore)
            (let (count failure)
              (condition-case err
                  (let ((result (thread-join worker)))
                    (cond
                     ((null result) (error "Snapshot worker terminated"))
                     ((car result)
                      (cf-emacs--apply-batch snapshot (cdr result))
                      (setq count (length (cdr result))))
                     (t (setq failure (cdr result)))))
                ((error quit) (setq failure err)))
              (funcall callback count failure)))))
    ;; Keep a dormant one-shot timer in the ordinary queue so that
    ;; cancellation, profiling and redisplay use normal timer semantics.
    (timer-set-time timer (current-time))
    (timer-set-function timer deliver)
    (timer-activate timer t)
    (let (registered)
      (unwind-protect
          (setq registered
                (internal--thread-on-exit
                 worker (lambda () (setf (timer--triggered timer) nil))))
        (unless registered (cancel-timer timer)))
      (unless registered
        ;; Hosts without selectable pipes still check only live tasks.
        (setq timer
              (run-at-time 0.01 0.01
                           (lambda ()
                             (unless (thread-live-p worker)
                               (cancel-timer timer)
                               (funcall deliver))))))
      timer)))

(defun cf-emacs--inverse-batch (snapshot batch)
  "Build descending edits that reverse BATCH, before any hooks run.
Compute destinations from left to right so adjacent deletions restore
in order.  Retain large deletions as immutable Rope slices."
  (let ((shift 0) inverse)
    (pcase-dolist (`[,a ,b ,text] (reverse batch))
      (let* ((start (+ a shift))
             (end (+ start (cf-emacs--replacement-length text))))
        (push (vector start end
                      (if (> (- b a) 256)
                          (internal--snapshot-slice (cf-emacs--snapshot-storage snapshot) a b)
                        (cf-emacs-snapshot-text snapshot a b)))
              inverse)
        (setq shift (- end b))))
    inverse))

(defun cf-emacs--workspace-check (proposals &optional writing)
  "Check all versions and return the reserved base buffers.
Nil batches are read dependencies.  Check writability only for actual
changes, immediately before WRITING."
  (let (bases)
    (pcase-dolist (`(,snapshot . ,batch) proposals)
      (unless (cf-emacs-snapshot-current-p snapshot)
        (user-error "Stale workspace snapshot"))
      (with-current-buffer (cf-emacs--snapshot-buffer snapshot)
        (let ((base (or (buffer-base-buffer) (current-buffer))))
          (when (or (memq base bases) (memq base cf-emacs--committing))
            (user-error "Duplicate or busy workspace buffer"))
          (push base bases))
        (when (and writing batch)
          (barf-if-buffer-read-only)
          (when (eq buffer-undo-list t) (user-error "Undo disabled")))))
    bases))

(defvar cf-emacs-workspace-rollback-hook nil
  "Hook run in each surviving participant after a workspace rollback.")

(defun cf-emacs--apply-workspace (proposals)
  "Commit validated (SNAPSHOT . BATCH) pairs together.
Return fresh snapshots for changed buffers in input order.  Reserve
every base, including read dependencies, before the first edit."
  (internal--check-buffer-writer)
  (let* ((inhibit-read-only nil)
         (bases (cf-emacs--workspace-check proposals t))
         (cf-emacs--committing (append bases cf-emacs--committing))
         (undo-outer-limit nil)
         (undo-limit most-positive-fixnum)
         (undo-strong-limit most-positive-fixnum)
         group finished committed guards)
    (pcase-dolist (`(,snapshot . ,_) proposals)
      (setq group (nconc (prepare-change-group (cf-emacs--snapshot-buffer snapshot)) group)))
    (unwind-protect
        (progn
          (activate-change-group group)
          (pcase-dolist (`(,snapshot . ,batch) proposals)
            (unless (cf-emacs-snapshot-current-p snapshot)
              (error "Workspace changed during commit"))
            (if (null batch)
                (push snapshot guards)
              (with-current-buffer (cf-emacs--snapshot-buffer snapshot)
                (barf-if-buffer-read-only)
                (when (eq buffer-undo-list t) (error "Undo disabled during commit"))
                (undo-boundary)
                (cf-emacs--commit-batch (cf-emacs--snapshot-begin snapshot)
                                        batch (cf-emacs--snapshot-storage snapshot))
                (undo-boundary)
                (push (cf-emacs-buffer-snapshot) committed))))
          ;; A later hook may have edited or narrowed an earlier target.
          (unless (and (seq-every-p #'cf-emacs-snapshot-current-p committed)
                       (seq-every-p #'cf-emacs-snapshot-current-p guards))
            (error "Workspace changed during commit"))
          (setq finished t)
          (nreverse committed))
      (let ((inhibit-quit t))
        (if finished
            (accept-change-group group)
          (let ((inhibit-modification-hooks t)
                (inhibit-read-only t))
            ;; A killed target must not strand changes in other buffers.
            (let ((live (seq-filter (lambda (entry) (buffer-live-p (car entry))) group)))
              (cancel-change-group live)
              (dolist (entry live)
                (with-current-buffer (car entry)
                  (run-hooks 'cf-emacs-workspace-rollback-hook))))))))))

(defun cf-emacs--apply-batch (snapshot batch)
  "Commit a validated vector or private descending BATCH to SNAPSHOT."
  (internal--check-buffer-writer)
  (unless (cf-emacs--snapshot-buffer snapshot)
    (error "Cannot commit to a detached snapshot"))
  (unless (buffer-live-p (cf-emacs--snapshot-buffer snapshot))
    (error "Source buffer killed"))
  (unless (cf-emacs-snapshot-current-p snapshot)
    (error "Stale buffer snapshot"))
  (when batch
    (with-current-buffer (cf-emacs--snapshot-buffer snapshot)
      (barf-if-buffer-read-only)
      (when (eq buffer-undo-list t) (error "Undo disabled"))
      (cf-emacs--commit-edits (cf-emacs--snapshot-begin snapshot)
                              batch (cf-emacs--snapshot-storage snapshot)))))

(provide 'cf-emacs-snapshot)
;;; cf-emacs-snapshot.el ends here
