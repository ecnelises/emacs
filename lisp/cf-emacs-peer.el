;;; cf-emacs-peer.el --- Independent local editing sessions -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; One session owns a detached rope and a virtual cursor.  Track runs
;; inherited from the common base to compose repeated edits for review.
;; Only the reviewer commits to the live source.

;;; Code:

(require 'cf-emacs-refactoring)
(require 'cf-emacs-review)

(cl-defstruct (cf-emacs-peer-resources (:constructor cf-emacs-peer-resources))
  "Host grants captured at peer open.
WINDOW must display the source.  PROCESS grants its status and the entire
accessible text of its output buffer.  FILE is a detached snapshot as
returned by `cf-emacs-file-snapshot-async'.  All fields are optional."
  window process file)

(cl-defstruct (cf-emacs-peer--state (:constructor cf-emacs-peer--state-create))
  snapshot (revision 0) cursor pieces window)

(cl-defstruct (cf-emacs-peer (:constructor cf-emacs-peer--create)
                            (:conc-name cf-emacs-peer--) (:copier nil))
  name base state processes status output file)

(defun cf-emacs-peer--window (window)
  "Capture the visible origin and point relative to the accessible text."
  (unless (and (window-live-p window) (eq (window-buffer window) (current-buffer)))
    (user-error "Expected a window displaying the source buffer"))
  (cl-flet ((relative (pos) (- (min (point-max) (max (point-min) pos)) (point-min))))
    (vector (relative (window-start window)) (relative (window-point window))
            (window-body-width window) (window-body-height window)
            (window-hscroll window))))

(defun cf-emacs-peer-open (name &optional buffer resources)
  "Open a local peer NAME on the accessible text of BUFFER.
Start at BUFFER's point, relative to its accessible start, at revision 0.
BUFFER defaults to the current buffer.  The source is never selected.
Optional RESOURCES are explicit grants from `cf-emacs-peer-resources'."
  (unless (and (stringp name) (not (string-empty-p name)))
    (user-error "Expected a peer name"))
  (with-current-buffer (or buffer (current-buffer))
    (let* ((window (and resources (cf-emacs-peer-resources-window resources)))
           (process (and resources (cf-emacs-peer-resources-process resources)))
           (file (and resources (cf-emacs-peer-resources-file resources))))
      (when (and file (not (and (cf-emacs--snapshot-p file)
                                (null (cf-emacs--snapshot-buffer file)))))
        (user-error "Expected a detached file snapshot"))
      (when (and process (not (processp process)))
        (user-error "Expected a process object"))
      (let* ((out (and process (process-buffer process)))
             (output (and (buffer-live-p out)
                          (cf-emacs-snapshot-branch (cf-emacs-buffer-snapshot out) [])))
             (status (and process (process-status process)))
             (view (and window (cf-emacs-peer--window window)))
             (base (cf-emacs-buffer-snapshot))
             (size (cf-emacs--snapshot-size base)))
        (cf-emacs-peer--create
         :name (substring-no-properties name) :base base :file file :output output
         :status (and status
                      (vector (symbol-name status)
                              (if (memq status '(exit signal)) (process-exit-status process) :null)
                              (if output (cf-emacs--snapshot-size output) :null)))
         :state (cf-emacs-peer--state-create
                 :snapshot (cf-emacs-snapshot-branch base []) :window view
                 :cursor (- (point) (point-min))
                 :pieces (when (> size 0) (list (cons 0 size)))))))))

(defun cf-emacs-peer-close (peer)
  "Release PEER's roots and cancel its pending Chez processes.
Reviews already opened retain their frozen proposals."
  (let ((pending (cf-emacs-peer--processes peer)))
    (setf (cf-emacs-peer--state peer) nil
          (cf-emacs-peer--base peer) nil
          (cf-emacs-peer--output peer) nil
          (cf-emacs-peer--status peer) nil
          (cf-emacs-peer--file peer) nil
          (cf-emacs-peer--processes peer) nil)
    (dolist (proc pending)
      (when (process-live-p proc) (delete-process proc)))))

(defun cf-emacs-peer--head (peer)
  (or (cf-emacs-peer--state peer) (user-error "Closed peer")))

(defun cf-emacs-peer--expect (peer revision)
  (let ((state (cf-emacs-peer--head peer)))
    (unless (eql revision (cf-emacs-peer--state-revision state))
      (user-error "Stale peer revision"))
    state))

(defun cf-emacs-peer-revision (peer)
  "Return PEER's current revision, including cursor moves."
  (cf-emacs-peer--state-revision (cf-emacs-peer--head peer)))

(defun cf-emacs-peer-cursor (peer)
  "Return PEER's zero-based virtual cursor in characters."
  (cf-emacs-peer--state-cursor (cf-emacs-peer--head peer)))

(defun cf-emacs-peer-snapshot (peer)
  "Return the current detached, immutable text of PEER."
  (cf-emacs-peer--state-snapshot (cf-emacs-peer--head peer)))

(defun cf-emacs-peer--read (snapshot start end budget)
  (unless (and snapshot (natnump start) (natnump end)
               (<= start end (cf-emacs--snapshot-size snapshot))
               (<= (- end start) budget))
    (user-error "Invalid peer read range"))
  (cf-emacs-snapshot-text snapshot start end))

(defun cf-emacs-peer--query (peer revision request budget)
  "Run a read-only REQUEST with BUDGET remaining characters."
  (let* ((state (cf-emacs-peer--expect peer revision))
         (snapshot (cf-emacs-peer--state-snapshot state))
         (window (cf-emacs-peer--state-window state))
         (status (cf-emacs-peer--status peer))
         (file (cf-emacs-peer--file peer)))
    (pcase request
      ('("services")
       (cl-map 'vector #'copy-sequence
               (append (when window '("window"))
                       (when status '("process")) (when file '("file")))))
      ('("window") (if window (copy-sequence window) (user-error "No window grant")))
      ('("process")
       (unless status (user-error "No process grant"))
       (vector (copy-sequence (aref status 0)) (aref status 1) (aref status 2)))
      ('("file") (unless file (user-error "No file grant"))
       (vector (cf-emacs--snapshot-size file) (cf-emacs-snapshot-line-count file)))
      (`("process-read" ,a ,b) (cf-emacs-peer--read (cf-emacs-peer--output peer) a b budget))
      (`("file-read" ,a ,b) (cf-emacs-peer--read file a b budget))
      (`("read" ,a ,b) (cf-emacs-peer--read snapshot a b budget))
      ((or '("line") `("line" ,_))
       (let* ((line (cf-emacs-snapshot-line-at snapshot (cf-emacs-peer--state-cursor state)))
              (range (cf-emacs-snapshot-line-range snapshot line))
              (a (car range)) (b (cdr range)) (limit (cadr request)))
         (if (null (cdr request)) (vector a b)
           (unless (and (integerp limit) (<= 1 limit 8192))
             (user-error "Invalid peer line read"))
           (vector a b (cf-emacs-peer--read snapshot a (min b (+ a limit)) budget)))))
      (`("utf16-position" ,offset)
       (unless (and (natnump offset) (<= offset (cf-emacs--snapshot-size snapshot)))
         (user-error "Invalid peer character offset"))
       (pcase-let ((`(,line . ,column) (cf-emacs-snapshot-utf16-position snapshot offset)))
         (vector line column)))
      (`("utf16-at" ,line ,column)
       (unless (and (natnump line) (natnump column))
         (user-error "Invalid peer position"))
       (or (cf-emacs-snapshot-utf16-at snapshot line column)
           (user-error "Invalid peer UTF-16 boundary")))
      (_ (user-error "Invalid peer query")))))

(defun cf-emacs-peer-query (peer revision operation &rest arguments)
  "Read PEER at REVISION using v2 OPERATION and ARGUMENTS.
OPERATION is a string.  Use \"services\" to list optional grants.
Read up to 8192 characters from \"read\", \"file-read\" or \"process-read\"
with zero-based start and exclusive end.  See EVOLUTION.md for shapes."
  (cf-emacs-peer--query peer revision (cons operation arguments) 8192))

(defun cf-emacs-peer--publish (peer state next)
  ;; A delayed result may have been superseded or the session closed.
  (unless (eq state (cf-emacs-peer--head peer))
    (user-error "Stale peer revision"))
  (setf (cf-emacs-peer--state peer) next)
  (cf-emacs-peer--state-revision next))

(defun cf-emacs-peer-move (peer revision offset)
  "Move PEER at REVISION to character OFFSET and return its new revision."
  (let* ((state (cf-emacs-peer--expect peer revision))
         (next (copy-cf-emacs-peer--state state)))
    (unless (and (natnump offset)
                 (<= offset (cf-emacs--snapshot-size (cf-emacs-peer--state-snapshot state))))
      (user-error "Invalid peer cursor"))
    (setf (cf-emacs-peer--state-cursor next) offset
          (cf-emacs-peer--state-revision next) (1+ revision))
    (cf-emacs-peer--publish peer state next)))

(defun cf-emacs-peer--splice (pieces size batch)
  "Transform PIECES covering SIZE characters by descending BATCH.
A piece is (BASE-OFFSET . LENGTH), with nil offset for new text.
Store only provenance, keeping all text in the rope.  Never mutate
pieces of the previous version."
  (let ((position 0) (skip 0) result)
    (cl-labels
        ((emit (base n)
           (when (> n 0)
             (let ((last (car result)))
               (if (and last (if base
                                 (and (car last) (= base (+ (car last) (cdr last))))
                               (null (car last))))
                   (cl-incf (cdr last) n)
                 (push (cons base n) result)))))
         (advance (target keep)
           (while (< position target)
             (let* ((piece (car pieces))
                    (base (car piece))
                    (n (min (- target position) (- (cdr piece) skip))))
               (when keep (emit (and base (+ base skip)) n))
               (cl-incf position n)
               (cl-incf skip n)
               (when (= skip (cdr piece))
                 (pop pieces)
                 (setq skip 0))))))
      (pcase-dolist (`[,start ,end ,text] (reverse batch))
        (advance start t)
        (advance end nil)
        (emit nil (length text)))
      (advance size t)
      (nreverse result))))

(defun cf-emacs-peer--edit (peer state batch)
  "Publish validated descending BATCH if STATE is still current."
  (unless (eq state (cf-emacs-peer--head peer))
    (user-error "Stale peer revision"))
  (let* ((snapshot (cf-emacs-peer--state-snapshot state))
         (size (cf-emacs--snapshot-size snapshot))
         (window (copy-sequence (cf-emacs-peer--state-window state)))
         (cursor (cf-emacs-peer--state-cursor state))
         (revision (cf-emacs-peer--state-revision state)))
    (pcase-dolist (`[,start ,end ,text] batch)
      (cl-flet ((after (pos) (+ start (length text) (max 0 (- pos end)))))
        (when (>= cursor start) (setq cursor (after cursor)))
        (when window
          ;; Left affinity for the visible start, right affinity for point.
          (when (> (aref window 0) start)
            (aset window 0 (if (< (aref window 0) end) start (after (aref window 0)))))
          (when (>= (aref window 1) start)
            (aset window 1 (after (aref window 1)))))))
    (cf-emacs-peer--publish
     peer state
     (cf-emacs-peer--state-create
      :revision (1+ revision) :cursor cursor :window window
      :snapshot (if batch (cf-emacs--branch-batch snapshot batch) snapshot)
      :pieces (cf-emacs-peer--splice (cf-emacs-peer--state-pieces state) size batch)))))

(defun cf-emacs-peer-edit (peer revision edits)
  "Apply ascending EDITS to PEER at REVISION, returning its new revision.
Use `cf-emacs-apply-edits' coordinates relative to the current branch.
The cursor follows insertions at its position and moves to the end
of a replacement covering it."
  (let* ((state (cf-emacs-peer--expect peer revision))
         (size (cf-emacs--snapshot-size (cf-emacs-peer--state-snapshot state))))
    (cf-emacs-peer--edit peer state (internal--snapshot-prepare-edits edits size))))

(defun cf-emacs-peer-chez (peer revision script callback &optional line-only)
  "Run trusted local Chez SCRIPT on PEER at REVISION, returning a process.
With LINE-ONLY send the virtual cursor's logical line, including its LF.
CALLBACK receives the new revision or an error object.  An intervening
edit or cursor move invalidates the result, even if text is unchanged."
  (unless (functionp callback) (user-error "Expected a completion function"))
  (when (and line-only (not (cf-emacs-capability-p 'chez-lines)))
    (user-error "Requires Chez and native snapshot range delivery"))
  (let* ((state (cf-emacs-peer--expect peer revision))
         (snapshot (cf-emacs-peer--state-snapshot state))
         (span (when line-only
                 (cf-emacs-snapshot-line-range
                  snapshot (cf-emacs-snapshot-line-at
                            snapshot (cf-emacs-peer--state-cursor state)))))
         proc)
    (setq proc
          (cf-emacs--start-chez
           script snapshot span
           (lambda (edits)
             (cf-emacs-peer--edit peer state (cf-emacs--chez-batch snapshot span edits)))
           (lambda (result)
             (setf (cf-emacs-peer--processes peer)
                   (delq proc (cf-emacs-peer--processes peer)))
             (funcall callback result))))
    (push proc (cf-emacs-peer--processes peer))
    proc))

(defun cf-emacs-peer--changes (base state)
  "Return net edits from BASE to STATE in descending order."
  (let ((snapshot (cf-emacs-peer--state-snapshot state))
        (old 0) (pos 0) (start 0) changes)
    ;; Unchanged runs bound maximal changed spans in both coordinate
    ;; systems.  A zero-length sentinel closes any trailing change.
    (dolist (piece (append (cf-emacs-peer--state-pieces state)
                           (list (cons (cf-emacs--snapshot-size base) 0))))
      (when-let* ((offset (car piece)))
        (when (or (< old offset) (< start pos))
          (let ((text (cf-emacs-snapshot-text snapshot start pos)))
            (unless (and (= (- offset old) (length text))
                         (equal text (cf-emacs-snapshot-text base old offset)))
              (push (vector old offset text) changes))))
        (setq old (+ offset (cdr piece))
              start (+ pos (cdr piece))))
      (cl-incf pos (cdr piece)))
    changes))

(defun cf-emacs-peer-review (peer revision)
  "Freeze PEER at REVISION for manual review against the original source.
Return a review buffer or 0 for no net change.  Reject stale sources."
  (let* ((state (cf-emacs-peer--expect peer revision))
         (base (cf-emacs-peer--base peer)))
    (unless (cf-emacs-snapshot-current-p base) (error "Stale buffer snapshot"))
    (cf-emacs-review--open
     base (cf-emacs-peer--changes base state)
     (format "%s r%d" (cf-emacs-peer--name peer) revision))))

(provide 'cf-emacs-peer)
;;; cf-emacs-peer.el ends here
