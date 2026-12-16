;;; cf-emacs-snapshot.el --- Versioned text edits -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Capture accessible Unicode text and commit character-indexed edits.
;; Buffer objects and ticks stay inside the editor.

;;; Code:

(require 'cl-lib)

(declare-function internal--buffer-snapshot "editfns.c" (&optional storage))
(declare-function internal--snapshot-restrict "editfns.c" (storage))
(declare-function internal--snapshot-line "editfns.c" (storage &optional line text))
(declare-function internal--snapshot-utf16 "editfns.c" (storage offset &optional reverse))
(declare-function internal--snapshot-line-at "editfns.c" (storage offset))
(declare-function internal--snapshot-copy-text "editfns.c" (storage &optional start end))
(declare-function internal--snapshot-prepare-edits "editfns.c" (edits size))
(declare-function internal--snapshot-branch "editfns.c" (storage batch))
(declare-function internal--snapshot-after-edits "editfns.c" (storage batch))
(declare-function internal--snapshot-replace "editfns.c" (start end text))

(defvar cf-emacs--snapshot-cache
  (make-hash-table :test 'eq :weakness 'key-and-value)
  "Live reference snapshot per base buffer.  Read-only subranges keep their parent.")

(cl-defstruct (cf-emacs--snapshot (:constructor cf-emacs--snapshot-create)
                                 (:copier nil))
  (buffer nil :read-only t)
  (tick nil :read-only t)
  (begin nil :read-only t)
  (size nil :read-only t)
  (storage nil :read-only t)
  ;; Keep a borrowed baseline alive across GC while a view is in use.
  (parent nil :read-only t))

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
           (owner (or (buffer-base-buffer) source))
           (begin (point-min))
           (native (fboundp 'internal--buffer-snapshot))
           (old (and native (gethash owner cf-emacs--snapshot-cache)))
           (view (and old (buffer-narrowed-p)
                      (fboundp 'internal--snapshot-restrict)
                      (internal--snapshot-restrict old)))
           (storage (cond (view)
                          (native (internal--buffer-snapshot old))
                          (t (cf-emacs--unicode-text
                              (buffer-substring-no-properties begin (point-max)))))))
      (unless storage
        (user-error "Expected Unicode text without raw bytes or surrogates"))
      (when (and native (not view) (not (eq old storage)))
        (puthash owner storage cf-emacs--snapshot-cache))
      (cf-emacs--snapshot-create
       :buffer source :tick (buffer-chars-modified-tick) :begin begin
       :size (- (point-max) begin) :storage storage
       :parent (and view (not (eq view old)) old)))))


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
  "Derive an independent root from SNAPSHOT and a validated descending BATCH."
  (pcase-let ((`(,size . ,storage)
               (internal--snapshot-branch (cf-emacs--snapshot-storage snapshot) batch)))
    (cf-emacs--snapshot-create :size size :storage storage)))

(defun cf-emacs-snapshot-branch (snapshot edits)
  "Return a detached snapshot containing EDITS on SNAPSHOT.
Use the character ranges of `cf-emacs-apply-edits'.  The original source
may have changed or been killed.  The result supports reading, indexed
lines and further branches.  It has no source buffer to commit to."
  (cf-emacs--branch-batch
   snapshot (internal--snapshot-prepare-edits edits (cf-emacs--snapshot-size snapshot))))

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

(defun cf-emacs--full-snapshot-for-edit (storage)
  "Return a current full-buffer root enclosing the narrowed STORAGE."
  (when (and storage (buffer-narrowed-p) (fboundp 'internal--snapshot-restrict))
    (let ((root (gethash (or (buffer-base-buffer) (current-buffer))
                         cf-emacs--snapshot-cache)))
      ;; Check before running any hooks.  They can capture intermediate
      ;; versions, replacing both the cache entry and its edit history.
      (when (and root (not (eq root storage)))
        (save-restriction
          (widen)
          (and (not (buffer-narrowed-p))
               (eq root (internal--snapshot-restrict root))
               root))))))

(defun cf-emacs--verify-batch (storage batch begin full)
  "Verify BATCH against STORAGE or its enclosing FULL root.
Only the immutable edit plan uses translated offsets.  Buffer edits and
their hooks run with the original restriction starting at BEGIN."
  (if (not full)
      (internal--snapshot-after-edits storage batch)
    (save-restriction
      (widen)
      (let ((offset (- begin (point-min))))
        (internal--snapshot-after-edits
         full (if (zerop offset) batch
                (mapcar (pcase-lambda (`[,a ,b ,text])
                          (vector (+ offset a) (+ offset b) text))
                        batch)))))))

(defun cf-emacs--commit-batch (begin batch storage)
  "Apply BATCH relative to BEGIN, updating native STORAGE when present."
  ;; A hook that rewrote the buffer must not run again during rollback.
  (let ((full (cf-emacs--full-snapshot-for-edit storage))
        (inhibited inhibit-modification-hooks)
        (inhibit-modification-hooks t))
    (save-excursion
      (save-restriction
        (atomic-change-group
          (let ((inhibit-modification-hooks inhibited)
                (buffer-access-fontify-functions nil))
            (with-undo-amalgamate
              (pcase-dolist (`[,a ,b ,replacement] batch)
                ;; Pass detached fragments through to the gap writer.
                (internal--snapshot-replace (+ begin a) (+ begin b) replacement)))
            ;; A mismatch must abort while rollback is still possible.
            (when (and storage (not (stringp storage)))
              (puthash (or (buffer-base-buffer) (current-buffer))
                       (cf-emacs--verify-batch storage batch begin full)
                       cf-emacs--snapshot-cache))))))))

(defvar cf-emacs--committing nil
  "Base buffers with an active snapshot transaction on this call stack.")

(defun cf-emacs--commit-edits (begin batch &optional storage)
  "Commit BATCH relative to BEGIN and derive the next version of STORAGE."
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
Offsets count characters from zero, excluding END.  Reject stale
snapshots and overlapping ranges.  Commit as a single undo step."
  (cf-emacs--apply-batch
   snapshot
   (funcall (if (fboundp 'internal--snapshot-prepare-edits)
                #'internal--snapshot-prepare-edits
              #'cf-emacs--prepare-edits-fallback)
            edits (cf-emacs--snapshot-size snapshot)))
  (length edits))

(defun cf-emacs--apply-workspace (proposals)
  "Commit validated (SNAPSHOT . BATCH) pairs together, one undo per buffer.
Batches must be private, descending and nonempty.  Reserve every base
buffer before any hook can launch another snapshot transaction."
  (let ((cf-emacs--committing cf-emacs--committing)
        (undo-outer-limit nil)
        (undo-limit most-positive-fixnum)
        (undo-strong-limit most-positive-fixnum)
        group finished committed)
    (pcase-dolist (`(,snapshot . ,_) proposals)
      (unless (cf-emacs-snapshot-current-p snapshot)
        (error "Stale workspace snapshot"))
      (with-current-buffer (cf-emacs--snapshot-buffer snapshot)
        (barf-if-buffer-read-only)
        (when (eq buffer-undo-list t) (error "Undo disabled"))
        (let ((base (or (buffer-base-buffer) (current-buffer))))
          (when (memq base cf-emacs--committing)
            (error "Duplicate or busy workspace buffer"))
          (push base cf-emacs--committing))
        (setq group (nconc (prepare-change-group) group))))
    (unwind-protect
        (progn
          (activate-change-group group)
          (pcase-dolist (`(,snapshot . ,batch) proposals)
            (unless (cf-emacs-snapshot-current-p snapshot)
              (error "Workspace changed during commit"))
            (with-current-buffer (cf-emacs--snapshot-buffer snapshot)
              (undo-boundary)
              (cf-emacs--commit-batch (cf-emacs--snapshot-begin snapshot)
                                      batch (cf-emacs--snapshot-storage snapshot))
              (undo-boundary)
              (push (cons (current-buffer) (buffer-chars-modified-tick)) committed)))
          ;; A later document's hooks can change an earlier document.
          (pcase-dolist (`(,buffer . ,tick) committed)
            (unless (= tick (buffer-chars-modified-tick buffer))
              (error "Workspace changed during commit")))
          (setq finished t))
      (if finished
          (accept-change-group group)
        (let ((inhibit-modification-hooks t)
              (inhibit-read-only t))
          (cancel-change-group group))))))

(defun cf-emacs--apply-batch (snapshot batch)
  "Commit a validated, private descending BATCH to SNAPSHOT."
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
