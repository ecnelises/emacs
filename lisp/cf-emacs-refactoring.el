;;; cf-emacs-refactoring.el --- Fork services and snapshot edits -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Run a trusted local Chez script on the accessible text of a buffer.
;; The process receives plain text and returns data only.  See EVOLUTION.md.

;;; Code:

(require 'cf-emacs-snapshot)
(require 'cf-emacs-file)
(require 'cf-emacs-save)

(declare-function internal--process-send-snapshot "process.c" (process text))
(declare-function internal--process-send-snapshot-range "process.c"
                  (process storage start end))
(declare-function internal--process-snapshot-sent-p "process.c" (process))

(autoload 'cf-emacs-view-large-file "cf-emacs-remote" nil t)
(autoload 'cf-emacs-remote-view "cf-emacs-remote" nil t)
(autoload 'cf-emacs-ssh-peer "cf-emacs-page-peer" nil t)
(autoload 'cf-emacs-remote-peer "cf-emacs-page-peer" nil t)
(autoload 'cf-emacs-peer-run "cf-emacs-peer-rpc" nil t)
(autoload 'cf-emacs-peer-run-many "cf-emacs-peer-rpc" nil t)

(autoload 'cf-emacs-workspace-edit "cf-emacs-workspace")
(autoload 'cf-emacs-workspace-undo "cf-emacs-workspace" nil t)
(autoload 'cf-emacs-chez-transaction "cf-emacs-chez" nil t)
(autoload 'cf-emacs-chez-load "cf-emacs-chez" nil t)
(autoload 'cf-emacs-chez-start "cf-emacs-chez" nil t)
(autoload 'cf-emacs-chez-call "cf-emacs-chez" nil t)
(autoload 'cf-emacs-chez-call-with-resource "cf-emacs-chez" nil t)
(autoload 'cf-emacs-chez-stop "cf-emacs-chez" nil t)
(autoload 'cf-emacs-chez-commands "cf-emacs-chez")

(defvar cf-emacs-chez-program nil
  "Local Chez Scheme executable, or nil to discover chez or chezscheme.")
(put 'cf-emacs-chez-program 'risky-local-variable t)

(defun cf-emacs--chez ()
  (if cf-emacs-chez-program
      (executable-find cf-emacs-chez-program)
    (or (executable-find "chez") (executable-find "chezscheme"))))

(defun cf-emacs-capability-p (feature)
  "Return non-nil if FEATURE is available in this editor session."
  (pcase feature
    ('buffer-snapshot (and (fboundp 'cf-emacs-apply-edits)
                           (fboundp 'internal--snapshot-replace)))
    ('snapshot-worker (and (featurep 'threads)
                           (fboundp 'internal--check-buffer-writer)
                           (fboundp 'cf-emacs-edit-async)))
    ('snapshot-utf16 (fboundp 'internal--snapshot-utf16))
    ('snapshot-lines (and (fboundp 'internal--snapshot-line)
                          (fboundp 'internal--snapshot-line-at)))
    ('shared-snapshot (and (fboundp 'internal--buffer-snapshot)
                           (fboundp 'internal--snapshot-copy-text)))
    ('buffer-utf16 (and (fboundp 'buffer-utf16-offset)
                        (fboundp 'buffer-utf16-position)))
    ('jank-profiler (fboundp 'jank-profiler-events))
    ('command-jank (fboundp 'command-jank-samples))
    ('cocoa-appearance (and (eq window-system 'ns)
                            (fboundp 'ns-effective-appearance)
                            (bound-and-true-p toolkit-theme) t))
    ('cocoa-input-context (and (eq window-system 'ns)
                               (fboundp 'ns-text-input-substring)))
    ('cocoa-replacement (and (eq window-system 'ns)
                             (featurep 'cocoa)
                             (fboundp 'ns-text-edit)
                             (eq (lookup-key special-event-map [ns-text-edit])
                                 'ns-text-edit)))
    ('cocoa-text-ranges (and (eq window-system 'ns)
                             (fboundp 'ns-text-input-range)
                             (fboundp 'ns-accessibility-text)))
    ('async-file-panel (and (eq window-system 'ns)
                            (fboundp 'ns--open-file-sheet)))
    ('async-file-save (and (cf-emacs--file-writer) t))
    ('async-file-visit (and (cf-emacs--file-reader)
                            (fboundp 'internal--snapshot-load)
                            (fboundp 'files--finish-visit)))
    ('async-file-replace (and (cf-emacs--file-reader)
                              (fboundp 'internal--snapshot-match-block)
                              (fboundp 'internal--snapshot-slice)))
    ('async-file-insert (and (cf-emacs--file-reader) t))
    ('async-snapshot-input (and (fboundp 'internal--process-send-snapshot)
                                (fboundp 'internal--process-snapshot-sent-p)))
    ('ssh-page-peer (and (cf-emacs-capability-p 'page-peer)
                         (cf-emacs-capability-p 'ssh-page-client)))
    ('page-peer (and (cf-emacs-capability-p 'page-recovery)
                     (cf-emacs-capability-p 'peer-multiplex)
                     (locate-library "cf-emacs-page-peer") t))
    ('page-recovery (and (fboundp 'internal--region-changes)
                         (cf-emacs-capability-p 'edit-review)
                         (locate-library "cf-emacs-recover") t))
    ('paged-file (and (fboundp 'internal--process-send-page-edit)
                      (fboundp 'internal--page-digest)
                      (fboundp 'internal--process-send-frame)
                      (file-executable-p (expand-file-name "emacs-remote" exec-directory))))
    ('ssh-page-client (and (fboundp 'internal--process-send-page-edit)
                           (fboundp 'internal--page-digest)
                           (fboundp 'internal--process-send-frame)
                           (executable-find "ssh") t))
    ('peer-multiplex (and (cf-emacs-capability-p 'peer-pipe)
                          (fboundp 'cf-emacs-peer-run-many)))
    ('peer-pipe (and (cf-emacs-capability-p 'local-peer)
                     (fboundp 'internal--process-send-frame)
                     (locate-library "cf-emacs-peer-rpc") t))
    ('local-peer (and (cf-emacs-capability-p 'edit-review)
                      (locate-library "cf-emacs-peer") t))
    ('snapshot-check (and (cf-emacs-capability-p 'async-snapshot-input)
                          (cf-emacs-capability-p 'shared-snapshot)
                          (locate-library "cf-emacs-check") t))
    ('snapshot-branch (and (cf-emacs-capability-p 'shared-snapshot)
                           (fboundp 'internal--snapshot-branch)
                           (fboundp 'internal--snapshot-prepare-edits)))
    ('edit-review (and (cf-emacs-capability-p 'snapshot-lines)
                       (cf-emacs-capability-p 'snapshot-branch)
                       (fboundp 'internal--snapshot-load)
                       (locate-library "cf-emacs-review") t))
    ('chez-worker (and (cf-emacs-capability-p 'chez-peer)
                       (locate-library "cf-emacs-chez") t))
    ('chez-peer (and (cf-emacs-capability-p 'chez-snapshot)
                     (cf-emacs-capability-p 'peer-multiplex)))
    ('chez-lines (and (cf-emacs-capability-p 'chez-snapshot)
                      (cf-emacs-capability-p 'snapshot-lines)
                      (cf-emacs-capability-p 'async-snapshot-input)
                      (fboundp 'internal--process-send-snapshot-range)))
    ('chez-snapshot (and (cf-emacs--chez) t))
    (_ nil)))

(defvar jank-profiler-enabled)
(declare-function jank-profiler-events "keyboard.c" ())
(declare-function internal--jank-session "keyboard.c" ())
(declare-function internal--jank-input-session "keyboard.c" ())
(declare-function jank-profiler-call "keyboard.c" (kind function &rest args))

(defun jank-profiler--distribution (samples)
  "Consume nonempty SAMPLES in nanoseconds and report milliseconds."
  (let* ((v (vconcat (sort samples #'<)))
         (n (length v))
         (percentile (lambda (p) (/ (aref v (1- (ceiling (* p n) 100))) 1e6)))
         (above (lambda (ms)
                  (seq-count (lambda (ns) (>= ns (* ms 1000000))) v))))
    (list :count n :p50 (funcall percentile 50)
          :p95 (funcall percentile 95) :p99 (funcall percentile 99)
          :ge8 (funcall above 8) :ge16 (funcall above 16)
          :ge33 (funcall above 33) :ge100 (funcall above 100))))

(defun jank-profiler-summary (&optional events)
  "Summarize EVENTS or the current ring by kind, using milliseconds.
Percentiles use nearest ranks.  Threshold counts are cumulative."
  (let ((jank-profiler-enabled nil)
        (groups (make-hash-table))
        result)
    (dolist (event (or events (jank-profiler-events)))
      (push (aref event 5) (gethash (aref event 3) groups)))
    (maphash (lambda (kind samples)
               (push (cons kind (jank-profiler--distribution samples)) result))
             groups)
    (sort result (lambda (a b) (string< (car a) (car b))))))

(defun jank-profiler-session ()
  "Summarize completed events since startup or the last profiler reset.
:retained counts details still in the ring.  :evicted counts older
completions included in these totals.  :depth-drops counts scopes that
could not be opened because the nesting stack was full.
:by-kind ranks phases by cumulative main-thread self time.  Durations
are in milliseconds.  Percentiles bound the nearest rank from above
with less than 6.25 percent relative error.  Threshold counts and
peaks are exact.  :ge8330us and :ge16670us count durations at or above
8.33 and 16.67 ms respectively.  Peak IDs may refer to events no
longer retained.  The rope-materialize row includes :copies, a list
of (REASON COUNT TOTAL-BYTES LARGEST-BYTES) for whole raw views."
  (let ((jank-profiler-enabled nil)
        (completed 0) rows)
    (pcase-let ((`[,retained ,dropped ,stats ,copies] (internal--jank-session)))
      (pcase-dolist (`[,kind ,count ,main ,peak ,id ,input ,a ,b ,c ,d ,p50 ,p95 ,p99 ,fast ,slow]
                     stats)
        (cl-incf completed count)
        (push (list kind :count count :main-self-ms (/ main 1e6)
                    :peak-ms (/ peak 1e6) :peak-id id :peak-input input
                    :ge8 a :ge16 b :ge33 c :ge100 d
                    :p50-upper (/ p50 1e6) :p95-upper (/ p95 1e6)
                    :p99-upper (/ p99 1e6) :ge8330us fast :ge16670us slow)
              rows))
      (when copies
        (setf (plist-get (alist-get 'rope-materialize rows) :copies) copies))
      (list :completed completed :retained retained :evicted (- completed retained)
            :depth-drops dropped
            :by-kind (sort rows (lambda (a b)
                                  (> (plist-get (cdr a) :main-self-ms)
                                     (plist-get (cdr b) :main-self-ms))))))))

(defconst jank-profiler--detached-kinds
  '(keyboard input-queue jsonrpc-reply jsonrpc-error jsonrpc-timeout
    jsonrpc-cancel jsonrpc-disconnect treesit-worker treesit-used treesit-late
    treesit-stale treesit-failed treesit-abandoned)
  "Events without a frame that do not participate in the main-thread stack.")

(defun jank-profiler-treesit-session (&optional session)
  "Summarize Tree-sitter costs and prefetch outcomes since reset.
SESSION defaults to `jank-profiler-session'.  The reuse percentage counts
only observed decisions, excluding unresolved submissions.  Worker timing
arrives on collection and never contributes to main-thread milliseconds."
  (let ((rows (plist-get (or session (jank-profiler-session)) :by-kind)))
    (cl-flet ((stat (kind key) (or (plist-get (alist-get kind rows) key) 0)))
      (let* ((submitted (stat 'treesit-submit :count))
             (used (stat 'treesit-used :count))
             (late (stat 'treesit-late :count))
             (stale (stat 'treesit-stale :count))
             (failed (stat 'treesit-failed :count))
             (abandoned (stat 'treesit-abandoned :count))
             (resolved (+ used late stale failed abandoned)))
        (list :submitted submitted :used used :late late :stale stale
              :failed failed :abandoned abandoned :unresolved (- submitted resolved)
              :used-percent (and (> resolved 0) (/ (* 100.0 used) resolved))
              :synchronous (stat 'treesit-sync :count)
              :main-ms (+ (stat 'treesit-sync :main-self-ms)
                          (stat 'treesit-submit :main-self-ms)
                          (stat 'treesit-dispose :main-self-ms))
              :workers (stat 'treesit-worker :count)
              :worker-p95-upper (stat 'treesit-worker :p95-upper))))))

(defun jank-profiler-breakdown (kind &optional events)
  "Rank completed synchronous KIND calls in EVENTS by total duration.
EVENTS defaults to the current ring in completion order.  Each outermost
call has :id, :total-ms, :self-ms grouped by phase, and :missing-ms for
lost descendants.  Calls still open and detached spans are excluded."
  (let ((jank-profiler-enabled nil)
        (owners (make-hash-table :test #'eql))
        roots)
    ;; Parents complete last.  Walk backwards to propagate the outer
    ;; call to its descendants, even across multiple cursor reads.
    (dolist (e (reverse (or events (jank-profiler-events))))
      (when (and (zerop (aref e 7))
                 (not (memq (aref e 3) jank-profiler--detached-kinds)))
        (let ((root (gethash (aref e 1) owners)))
          (when (and (not root) (eq kind (aref e 3)))
            (setq root (vector (aref e 0) (aref e 5) (aref e 5) nil))
            (push root roots))
          (when root
            (puthash (aref e 0) root owners)
            (cl-decf (aref root 2) (aref e 6))
            (cl-incf (alist-get (aref e 3) (aref root 3) 0) (aref e 6))))))
    (mapcar
     (lambda (r)
       (list :id (aref r 0) :total-ms (/ (aref r 1) 1e6)
             :missing-ms (/ (aref r 2) 1e6)
             :self-ms (mapcar (lambda (p) (cons (car p) (/ (cdr p) 1e6)))
                              (sort (aref r 3) (lambda (a b) (> (cdr a) (cdr b)))))))
     (sort roots (lambda (a b) (> (aref a 1) (aref b 1)))))))

(defun jank-profiler-display-summary (&optional events)
  "Count Metal frame outcomes in EVENTS or the current ring.
Only retained offers contribute to the outcome counts.  :orphaned
counts outcomes without an offer and :duplicates counts additional
outcomes for the same frame.  :unresolved includes pending work.
Measure offer to display and display to callback only for a retained
presentation with a usable display timestamp.  :gpu-display-ms measures
the interval from GPU completion to display for the same frame, excluding
missing or out-of-order timestamps.  Callback order does not matter."
  (let ((jank-profiler-enabled nil)
        (offers (make-hash-table :test #'eql))
        (ends (make-hash-table :test #'eql))
        (displays (make-hash-table :test #'eql))
        (gpu (make-hash-table :test #'eql))
        (duplicates 0) (matched 0) counts samples delays waits)
    (dolist (event (or events (jank-profiler-events)))
      (let ((id (aref event 7)) (kind (aref event 3)))
        (when (> id 0)
          (pcase kind
            ('metal-offer (puthash id (aref event 4) offers))
            ('metal-gpu (puthash id event gpu))
            ('metal-display (puthash id (+ (aref event 4) (aref event 5)) displays))
            ((or 'metal-present 'metal-skipped 'metal-coalesced
                 'metal-failed 'metal-abandoned)
             (if (gethash id ends)
                 (setq duplicates (1+ duplicates))
               (puthash id event ends)))))))
    (maphash
     (lambda (id start)
       (when-let* ((event (gethash id ends))
                   (kind (aref event 3)))
         (setq matched (1+ matched))
         (cl-incf (alist-get kind counts 0))
         (when-let* (((eq kind 'metal-present))
                     (display (gethash id displays))
                     (end (+ (aref event 4) (aref event 5)))
                     ((<= start display end)))
           (when-let* ((work (gethash id gpu))
                       (begin (aref work 4))
                       (done (+ begin (aref work 5)))
                       ((<= start begin done display)))
             (push (- display done) waits))
           (push (- display start) samples)
           (push (- end display) delays))))
     offers)
    (list :offers (hash-table-count offers)
          :presented (alist-get 'metal-present counts 0)
          :skipped (alist-get 'metal-skipped counts 0)
          :coalesced (alist-get 'metal-coalesced counts 0)
          :failed (alist-get 'metal-failed counts 0)
          :abandoned (alist-get 'metal-abandoned counts 0)
          :unresolved (- (hash-table-count offers) matched)
          :orphaned (- (hash-table-count ends) matched)
          :duplicates duplicates
          :untimed-presented (- (alist-get 'metal-present counts 0) (length samples))
          :display-ms (and samples (jank-profiler--distribution samples))
          :gpu-display-ms (and waits (jank-profiler--distribution waits))
          :callback-delay-ms (and delays (jank-profiler--distribution delays)))))

(defun jank-profiler--input-row (row)
  (when row
    (pcase-let ((`[,count ,peak ,frame ,input ,p50 ,p95 ,p99 ,a ,fast ,b ,slow ,c ,d]
                 row))
      (list :count count :peak-ms (/ peak 1e6) :peak-frame frame :peak-input input
            :p50-upper (/ p50 1e6) :p95-upper (/ p95 1e6) :p99-upper (/ p99 1e6)
            :ge8 a :ge8330us fast :ge16 b :ge16670us slow :ge33 c :ge100 d))))

(defun jank-profiler-input-session ()
  "Summarize keyboard dispatch to first timed Metal display since reset.
Each input counts once.  :display-ms starts at dispatch.  The subset
:native-display-ms starts at native event creation.  Both give upper
bounds for percentiles, exact peaks and cumulative threshold counts.
Recent keys can acquire a display or an earlier timestamp on a later read.
:no-offer includes commands without a redraw.  :pending has an open
offer and no timed display.  :coalesced-only and :skipped-only require
all offers for that input to have that outcome.  :other includes mixed,
failed, abandoned and untimed outcomes.  :expired counts incomplete
groups retired after 256 newer inputs with offers, excluded from timing.
Use `jank-profiler-input-summary' for exact percentiles of retained events."
  (let ((jank-profiler-enabled nil))
    (pcase-let ((`[,keys ,offered ,pending ,expired ,coalesced ,skipped ,other
                  ,dispatch ,native] (internal--jank-input-session)))
      (list :inputs keys :no-offer (- keys offered) :pending pending :expired expired
            :coalesced-only coalesced :skipped-only skipped :other other
            :display-ms (jank-profiler--input-row dispatch)
            :native-display-ms (jank-profiler--input-row native)))))

(defun cf-emacs--insert-input-session (stats)
  (when (> (plist-get stats :inputs) 0)
    (insert (format "Since reset    %d inputs    %d without a Metal offer\n"
                    (plist-get stats :inputs) (plist-get stats :no-offer))
            (format "  %d coalesced only    %d skipped only    %d pending    %d expired    %d other\n"
                    (plist-get stats :coalesced-only) (plist-get stats :skipped-only)
                    (plist-get stats :pending) (plist-get stats :expired)
                    (plist-get stats :other)))
    (dolist (entry '((:display-ms . "Dispatch") (:native-display-ms . "Native key")))
      (when-let* ((row (plist-get stats (car entry))))
        (insert (format "  %s to first display in ms    %d samples    P50 ≤%.2f    P95 ≤%.2f    P99 ≤%.2f\n"
                        (cdr entry) (plist-get row :count) (plist-get row :p50-upper)
                        (plist-get row :p95-upper) (plist-get row :p99-upper))
                (format "    ≥8.33 ms %d    ≥16.67 ms %d    ≥33 ms %d    ≥100 ms %d    peak %.3f ms (frame %d)\n"
                        (plist-get row :ge8330us) (plist-get row :ge16670us)
                        (plist-get row :ge33) (plist-get row :ge100)
                        (plist-get row :peak-ms) (plist-get row :peak-frame)))))
    (insert "\n")))

(defun jank-profiler-input-summary (&optional events)
  "Measure keyboard dispatch to first associated Metal display in EVENTS.
Use the current ring by default.  Count each retained input at most
once, by display time even if callbacks arrived out of order.  No
display is inferred from a callback, a skipped frame or a newer input.
:unmatched includes keys without a redraw and missing or pending data.
For timestamped Cocoa keys, :queue-ms measures event creation through
dispatch.  :native-display-ms includes that time for matched displays.
:slowest-native-frame ranks those frames by total latency.
:slowest-frame can be passed to `jank-profiler-frame' with the same
history.  Association by input ID does not prove a key changed pixels."
  (let ((jank-profiler-enabled nil)
        (keys (make-hash-table :test #'eql))
        (frames (make-hash-table :test #'eql))
        (origins (make-hash-table :test #'eql))
        samples slowest frame delays native native-slowest native-frame)
    (dolist (e (or events (jank-profiler-events)))
      (pcase (aref e 3)
        ('keyboard (puthash (aref e 0) (aref e 4) keys))
        ('input-queue (puthash (aref e 2) (aref e 4) origins))
        ('metal-display
         (let* ((input (aref e 2))
                (old (gethash input frames))
                (end (+ (aref e 4) (aref e 5))))
           (when (and (> input 0) (> (aref e 7) 0)
                      (or (not old) (< end (car old))))
             (puthash input (cons end (aref e 7)) frames))))))
    (maphash
     (lambda (input start)
       (let ((display (gethash input frames))
             (origin (gethash input origins)))
         (when (and origin (<= origin start))
           (push (- start origin) delays))
         (when (and display (>= (car display) start))
           (when (and origin (<= origin start))
             (let ((total (- (car display) origin)))
               (push total native)
               (when (or (not native-slowest) (> total native-slowest))
                 (setq native-slowest total native-frame (cdr display)))))
           (let ((ns (- (car display) start)))
             (push ns samples)
             (when (or (not slowest) (> ns slowest))
               (setq slowest ns frame (cdr display)))))))
     keys)
    (append
     (list :inputs (hash-table-count keys)
           :unmatched (- (hash-table-count keys) (length samples))
           :slowest-frame frame
           :display-ms (and samples (jank-profiler--distribution samples)))
     (when delays (list :queue-ms (jank-profiler--distribution delays)))
     (when native (list :native-display-ms (jank-profiler--distribution native)
                        :slowest-native-frame native-frame)))))

(defun jank-profiler-frame (&optional frame events)
  "Explain FRAME or the most recently presented Metal frame in EVENTS.
Return nil if the input or presentation has fallen out of the ring.
The ranked synchronous phases use exclusive time.  Asynchronous Metal
spans overlap the main thread and are reported separately.
When available, :metal-ms includes queue, drawable, encoding, GPU and
offer-to-display measurements.  These intervals may overlap.
:latency-ms ends at callback delivery.  When :display-latency-ms is
available, synchronous phases end no later than the display timestamp.
For timestamped Cocoa keys :queue-ms includes time before dispatch and
:native-display-ms measures from the native event to display."
  (let* ((jank-profiler-enabled nil)
         (history (or events (jank-profiler-events)))
         (present (car (last (seq-filter
                              (lambda (e)
                                (and (eq (aref e 3) 'metal-present)
                                     (or (null frame) (= frame (aref e 7)))))
                              history))))
         (input (and present (aref present 2)))
         (key (and input (seq-find (lambda (e) (and (eq (aref e 3) 'keyboard)
                                                    (= input (aref e 0)))) history)))
         (display (and key (seq-find (lambda (e)
                                       (and (eq (aref e 3) 'metal-display)
                                            (= input (aref e 2))
                                            (= (aref e 7) (aref present 7))))
                                     history)))
         (visible (and display (+ (aref display 4) (aref display 5)))))
    (when key
      (let ((end (+ (aref present 4) (aref present 5)))
            phases submit metal queue)
        (dolist (e history)
          (cond
           ((and (eq (aref e 3) 'input-queue) (= (aref e 2) input)
                 (<= (aref e 4) (aref key 4)))
            (setq queue (- (aref key 4) (aref e 4))))
           ((and (eq (aref e 3) 'metal-submit) (= (aref e 7) (aref present 7)))
            (setq submit (/ (aref e 5) 1e6)))
           ((and (= (aref e 7) (aref present 7))
                 (memq (aref e 3) '(metal-queue metal-drawable metal-encode
                                    metal-gpu metal-display metal-draw-offer
                                    metal-draw-display metal-callback-delay)))
            (push (cons (aref e 3) (/ (aref e 5) 1e6)) metal))
           ((and (= (aref e 2) input) (zerop (aref e 7))
                 (not (memq (aref e 3) jank-profiler--detached-kinds))
                 (>= (aref e 4) (aref key 4))
                 (<= (+ (aref e 4) (aref e 5)) (or visible end)))
            (push (cons (aref e 3) (/ (aref e 6) 1e6)) phases))))
        (append
         (list :frame (aref present 7) :input input
               :latency-ms (/ (- end (aref key 4)) 1e6)
               :submit-ms submit :presentation-ms (/ (aref present 5) 1e6)
               :self-ms (sort phases (lambda (a b) (> (cdr a) (cdr b)))))
         (when visible (list :display-latency-ms (/ (- visible (aref key 4)) 1e6)))
         (when queue (list :queue-ms (/ queue 1e6)))
         (when (and visible queue)
           (list :native-display-ms (/ (+ queue (- visible (aref key 4))) 1e6)))
         (when metal (list :metal-ms (nreverse metal))))))))

(defun jank-profiler-export (&optional file)
  "Return a snapshot as NDJSON.  Write it only when FILE is supplied."
  (interactive "FExport latency events to file: ")
  (let ((jank-profiler-enabled nil)
        (coding-system-for-write 'utf-8-unix))
    (with-temp-buffer
      (dolist (e (jank-profiler-events))
        (insert (json-serialize
                 (list :id (aref e 0) :parent (aref e 1) :input (aref e 2)
                       :kind (symbol-name (aref e 3)) :start_ns (aref e 4)
                       :total_ns (aref e 5) :self_ns (aref e 6) :frame (aref e 7))) "\n"))
      (when file (write-region (point-min) (point-max) file nil 'silent))
      (buffer-string))))

(defun cf-emacs--profile-service (kind function &rest args)
  (if jank-profiler-enabled
      (apply #'jank-profiler-call kind function args)
    (apply function args)))

(when (fboundp 'jank-profiler-call)
  (dolist (entry '((eglot eglot--request eglot)
                   (eglot jsonrpc-request lsp)
                   (magit magit-refresh magit)
                   (cf-emacs-peer-rpc cf-emacs-rpc--request remote-rpc)))
    (pcase-let ((`(,feature ,fn ,kind) entry))
      (with-eval-after-load feature
        (when (and (fboundp fn) (not (advice-member-p 'cf-emacs-jank fn)))
          (advice-add fn :around (apply-partially #'cf-emacs--profile-service kind)
                      '((name . cf-emacs-jank))))))))

(declare-function command-jank-samples "keyboard.c" (&optional clear details))

(defun cf-emacs--insert-rpc-latency (events)
  "Show detached request outcomes and local dispatch work in EVENTS."
  (let ((rpc (seq-filter (lambda (e)
                           (memq (aref e 3) '(jsonrpc-dispatch jsonrpc-reply
                                              jsonrpc-error jsonrpc-cancel
                                              jsonrpc-timeout jsonrpc-disconnect)))
                         events)))
    (when rpc
      (insert "JSON-RPC in ms    Dispatch runs locally.  Async times include transport.\n"
              "                   Count      P50      P95      P99     ≥8    ≥16    ≥33   ≥100\n")
      (pcase-dolist (`(,kind . ,dist) (jank-profiler-summary rpc))
        (insert (format "%-18s %5d %8.2f %8.2f %8.2f %6d %6d %6d %6d\n"
                        kind (plist-get dist :count) (plist-get dist :p50)
                        (plist-get dist :p95) (plist-get dist :p99)
                        (plist-get dist :ge8) (plist-get dist :ge16)
                        (plist-get dist :ge33) (plist-get dist :ge100))))
      (when (seq-some (lambda (e) (eq (aref e 3) 'jsonrpc-dispatch)) rpc)
        (when-let* ((slow (car (jank-profiler-breakdown 'jsonrpc-dispatch events)))
                    (id (plist-get slow :id))
                    (event (seq-find (lambda (e) (= (aref e 0) id)) rpc)))
          (insert (format "Slowest outer dispatch    %.3f ms    event %d    input %s\n"
                          (plist-get slow :total-ms) id
                          (if (zerop (aref event 2)) "none" (aref event 2))))
          (dolist (phase (seq-take (plist-get slow :self-ms) 5))
            (insert (format "  %-20s %8.3f ms self\n" (car phase) (cdr phase))))
          (when (> (plist-get slow :missing-ms) 0)
            (insert (format "  %.3f ms missing from history\n" (plist-get slow :missing-ms))))))
      (insert "\n"))))

(defun cf-emacs--insert-jank-session (session)
  "Rank main-thread costs since reset in SESSION, including evicted details."
  (when (> (plist-get session :completed) 0)
    (insert (format "Since reset    %d events    %d evicted    %d depth drops\n"
                    (plist-get session :completed) (plist-get session :evicted)
                    (plist-get session :depth-drops))
            "Top phases by main-thread self time in ms.  P95 and P99 are upper bounds.\n"
            (format "%-20s %9s %11s %9s %9s %9s\n"
                    "Phase" "Count" "Self" "P95" "P99" "Peak"))
    (cl-flet ((ms (v) (if (< 0 v 0.001) "<0.001" (format "%.3f" v))))
      (pcase-dolist (`(,kind . ,row) (seq-take (plist-get session :by-kind) 10))
        (when (> (plist-get row :main-self-ms) 0)
          (insert (format "%-20s %9d %11s %9s %9s %9s\n"
                          kind (plist-get row :count) (ms (plist-get row :main-self-ms))
                          (ms (plist-get row :p95-upper)) (ms (plist-get row :p99-upper))
                          (ms (plist-get row :peak-ms))))
          (when (> (plist-get row :ge8) 0)
            (insert (format "  ≥8 ms %d    ≥16 ms %d    ≥33 ms %d    ≥100 ms %d\n"
                            (plist-get row :ge8) (plist-get row :ge16)
                            (plist-get row :ge33) (plist-get row :ge100)))))))
    (let ((stats (plist-get session :by-kind)))
      (when-let* ((slice (alist-get 'gc-slice stats)))
        (insert (format "GC slices    %d    P95 upper %.3f ms    peak %.3f ms\n"
                        (plist-get slice :count) (plist-get slice :p95-upper)
                        (plist-get slice :peak-ms))))
      (when-let* ((gc (alist-get 'gc-pause stats)))
        (insert (format "GC pauses    %d    P95 upper %.3f ms    peak %.3f ms\n"
                        (plist-get gc :count) (plist-get gc :p95-upper)
                        (plist-get gc :peak-ms)))
        (insert (format "  ≥8.33 ms %d    ≥16.67 ms %d\n"
                        (plist-get gc :ge8330us) (plist-get gc :ge16670us))))
      (pcase-dolist (`(,reason ,count ,total ,largest)
                     (plist-get (alist-get 'rope-materialize stats) :copies))
        (insert (format "Rope raw view    %s    %d copies    %d bytes    largest %d bytes\n"
                        reason count total largest)))
      (when (or (assq 'treesit-submit stats) (assq 'treesit-sync stats))
        (let ((ts (jank-profiler-treesit-session session)))
          (insert (format "Tree-sitter    %d synchronous parses    %.3f ms main thread\n"
                          (plist-get ts :synchronous) (plist-get ts :main-ms)))
          (when (> (plist-get ts :submitted) 0)
            (insert (format "  %d submitted    %d used    %d late    %d stale    %d failed    %d abandoned    %d unresolved\n"
                            (plist-get ts :submitted) (plist-get ts :used)
                            (plist-get ts :late) (plist-get ts :stale)
                            (plist-get ts :failed) (plist-get ts :abandoned)
                            (plist-get ts :unresolved))))
          (when (> (plist-get ts :workers) 0)
            (insert (format "  %d worker samples    P95 upper %.3f ms\n"
                            (plist-get ts :workers) (plist-get ts :worker-p95-upper))))))
      (when (assq 'metal-offer stats)
        (insert (format "Metal since reset    %d offers    %d skipped    %d coalesced\n"
                        (plist-get (alist-get 'metal-offer stats) :count)
                        (or (plist-get (alist-get 'metal-skipped stats) :count) 0)
                        (or (plist-get (alist-get 'metal-coalesced stats) :count) 0)))
        (unless (assq 'metal-draw-display stats)
          (insert "No timed draw-to-display samples.\n"))
        (insert (format "%-20s %9s %12s %10s %10s\n"
                        "Elapsed phase" "Count" "P95 upper ms" "≥8.33 ms" "≥16.67 ms"))
        (dolist (kind '(metal-draw-offer metal-display metal-draw-display metal-callback-delay))
          (when-let* ((row (alist-get kind stats)))
            (insert (format "%-20s %9d %12.3f %10d %10d\n"
                            kind (plist-get row :count) (plist-get row :p95-upper)
                            (plist-get row :ge8330us) (plist-get row :ge16670us)))))))
    (insert "\n")))

(defun cf-emacs--refresh-jank (&rest _ignored)
  "Refresh the current latency report."
  (let ((inhibit-read-only t)
        (jank-profiler-enabled nil)
        (samples (command-jank-samples nil t)))
    (erase-buffer)
    (when (fboundp 'jank-profiler-events)
      (let* ((events (jank-profiler-events))
             (report (jank-profiler-input-summary events))
             (ms (plist-get report :display-ms)))
        (dolist (row '((:queue-ms . "Native key to dispatch")
                       (:native-display-ms . "Native key to Metal display")))
          (when-let* ((dist (plist-get report (car row))))
            (insert (format "%s in ms    %d samples    P50 %.2f    P95 %.2f    P99 %.2f\n"
                            (cdr row) (plist-get dist :count)
                            (plist-get dist :p50) (plist-get dist :p95) (plist-get dist :p99)))))
        (when-let* ((id (plist-get report :slowest-native-frame))
                    (frame (jank-profiler-frame id events)))
          (insert (format "Slowest native frame %d    %.2f ms queued + %.2f ms after dispatch\n"
                          id (plist-get frame :queue-ms)
                          (plist-get frame :display-latency-ms))))
        (when ms
          (insert (format "Input to Metal display in ms    %d matched, %d unmatched\n"
                          (plist-get ms :count) (plist-get report :unmatched))
                  (format "P50 %7.2f    P95 %7.2f    P99 %7.2f\n"
                          (plist-get ms :p50) (plist-get ms :p95) (plist-get ms :p99))
                  (format "≥8 ms %d    ≥16 ms %d    ≥33 ms %d    ≥100 ms %d\n"
                          (plist-get ms :ge8) (plist-get ms :ge16)
                          (plist-get ms :ge33) (plist-get ms :ge100)))
          (when-let* ((id (plist-get report :slowest-frame))
                      (frame (jank-profiler-frame id events)))
            (insert (format "Slowest first display    frame %d    %.2f ms\n"
                            id (plist-get frame :display-latency-ms)))
            (dolist (phase (seq-take (plist-get frame :self-ms) 5))
              (insert (format "  %-20s %8.3f ms self\n" (car phase) (cdr phase)))))
          (insert "\n"))
        (when-let* ((dist (plist-get (jank-profiler-display-summary events)
                                     :gpu-display-ms)))
          (insert (format "GPU completion to display in ms    %d samples    P50 %.2f    P95 %.2f    P99 %.2f\n\n"
                          (plist-get dist :count) (plist-get dist :p50)
                          (plist-get dist :p95) (plist-get dist :p99))))
        (cf-emacs--insert-input-session (jank-profiler-input-session))
        (cf-emacs--insert-rpc-latency events)
        (when (fboundp 'internal--jank-session)
          (cf-emacs--insert-jank-session (jank-profiler-session)))))
    (insert "Slow commands in milliseconds, newest first.  g refreshes, q quits.\n"
            "Times include nested input waits and exclude the next redisplay.\n\n")
    (insert (format "%10s %9s %9s %9s %4s  %s\n"
                    "Total" "Pre" "Body" "Post" "GCs" "Command"))
    (unless samples (insert "No samples recorded.\n"))
    (pcase-dolist (`[,command ,total ,pre ,body ,post ,gcs] samples)
      (insert (format "%10.2f %9.2f %9.2f %9.2f %4d  %s\n"
                      total pre body post gcs
                      (if command (prin1-to-string command) "<anonymous>"))))
    (goto-char (point-min))
    (set-buffer-modified-p nil)))

(defvar cf-emacs--jank-buffer nil)

(defun cf-emacs-jank-report ()
  "Show slow commands, JSON-RPC timings and keyboard-to-display measurements."
  (interactive)
  (unless (cf-emacs-capability-p 'command-jank)
    (user-error "No command latency sampler in this editor"))
  (unless (and (buffer-live-p cf-emacs--jank-buffer)
               (eq (buffer-local-value 'revert-buffer-function cf-emacs--jank-buffer)
                   #'cf-emacs--refresh-jank))
    (setq cf-emacs--jank-buffer (generate-new-buffer "*Command Latency*"))
    (with-current-buffer cf-emacs--jank-buffer
      (special-mode)
      (setq-local revert-buffer-function #'cf-emacs--refresh-jank)))
  (with-current-buffer cf-emacs--jank-buffer
    (cf-emacs--refresh-jank))
  (pop-to-buffer cf-emacs--jank-buffer))

(defun cf-emacs--diagnostics (pipe text)
  "Keep a bounded prefix of script diagnostics separate from JSON."
  (let* ((previous (or (process-get pipe 'diagnostics) ""))
         (space (- 2048 (length previous))))
    (when (> space 0)
      (process-put pipe 'diagnostics
                   (concat previous (substring text 0 (min space (length text))))))))

(declare-function cf-emacs-review--open "cf-emacs-review" (snapshot batch &optional origin conflicts))

(defun cf-emacs--chez-batch (snapshot span edits)
  "Validate EDITS inside SPAN before translating to SNAPSHOT coordinates."
  (let* ((base (or (car span) 0))
         (limit (or (cdr span) (cf-emacs--snapshot-size snapshot)))
         (batch (internal--snapshot-prepare-edits edits (- limit base))))
    (when span
      (dolist (edit batch)
        (aset edit 0 (+ base (aref edit 0)))
        (aset edit 1 (+ base (aref edit 1)))))
    batch))

(defun cf-emacs--apply-chez-edits (snapshot span edits review)
  "Commit EDITS to SNAPSHOT or stage for REVIEW."
  (if (and (null span) (not review))
      (cf-emacs-apply-edits snapshot edits)
    (let ((batch (cf-emacs--chez-batch snapshot span edits)))
      (if review
          (cf-emacs-review--open snapshot batch review)
        (cf-emacs--apply-batch snapshot batch)
        (length edits)))))

(defun cf-emacs--chez-response (output)
  "Read exactly one UTF-8 JSON value directly from unibyte OUTPUT."
  (with-current-buffer output
    (save-restriction
      (widen)
      (goto-char (point-min))
      (prog1 (json-parse-buffer)
        ;; Unlike json-parse-string, the buffer parser accepts another
        ;; value after the first.  Only JSON whitespace may follow.
        (skip-chars-forward " \t\r\n")
        (unless (eobp)
          (signal 'json-trailing-content
                  (list (line-number-at-pos) nil (- (point) (point-min)))))))))

(defun cf-emacs--collect-chez (process output stderr async)
  "Check PROCESS and release its raw response before preparing edits."
  (unwind-protect
      (progn
        (when (process-get process 'cf-chez-cancelled)
          (error "Chez request cancelled"))
        (unless (and (eq (process-status process) 'exit)
                     (zerop (process-exit-status process)))
          (let ((detail (process-get stderr 'diagnostics)))
            (error "Chez process failed (%s)%s"
                   (process-exit-status process)
                   (if detail (concat " " (string-trim detail)) ""))))
        (when (and async (not (internal--process-snapshot-sent-p process)))
          (error "Chez exited before snapshot delivery"))
        (cf-emacs--chez-response output))
    (delete-process stderr)
    (when (buffer-live-p output) (kill-buffer output))))

(defun cf-emacs--finish (process output stderr async consume callback review)
  "Validate the completed PROCESS response and deliver the result."
  (let ((result
         (condition-case err
             (let ((edits (cf-emacs--collect-chez process output stderr async))
                   (inhibit-read-only nil))
               (funcall consume edits))
           (error err))))
    (cond (callback (funcall callback result))
          ((bufferp result)
           (display-buffer result '(nil (inhibit-same-window . t)))
           (message "Edits ready in %s" (buffer-name result)))
          ((and review (eq result 0)) (message "No edits proposed"))
          ((integerp result) (message "Applied %d edits" result))
          (t (message "%s" (error-message-string result))))))

(defun cf-emacs-chez-peer (script &optional buffers callback resources)
  "Run trusted local Chez SCRIPT as a peer on BUFFERS.
BUFFERS is a vector of 1 to 16 live buffers, defaulting to the current
buffer.  SCRIPT can read their accessible text, including unsaved edits.
RESOURCES grants additional read access per slot as described by
`cf-emacs-peer-run-many'.  SCRIPT can propose edits for review.
Return the process.  CALLBACK receives the same result as
`cf-emacs-peer-run-many'.  Cancel with `delete-process'."
  (interactive "fTrusted Chez peer script: ")
  (let ((path (expand-file-name script)))
    (when (file-remote-p path) (user-error "Select a local script"))
    (let ((default-directory (file-name-directory path)))
      (cf-emacs-peer-run-many
       (list (or (cf-emacs--chez) (user-error "Chez Scheme unavailable"))
             "--script" path)
       (or buffers (vector (current-buffer))) callback resources))))

(defun cf-emacs-chez-edit (script &optional callback)
  "Run trusted local SCRIPT asynchronously on accessible buffer text.
Apply its JSON edits as one undo step if the snapshot is still current.
CALLBACK receives the edit count or an error object.  Return the process."
  (interactive "fTrusted local Chez script: ")
  (cf-emacs--run-chez script callback nil))

(defun cf-emacs-chez-edit-lines (script &optional first limit callback)
  "Run trusted local SCRIPT on logical lines FIRST up to but excluding LIMIT.
Line numbers start at zero in the accessible buffer.  Omit both to use
the lines touched by the active region, or the current line.  Include
each terminating LF.  SCRIPT counts characters from the start of its
input.  CALLBACK and the return value are as in `cf-emacs-chez-edit'."
  (interactive "fTrusted local Chez script for selected lines: ")
  (unless (cf-emacs-capability-p 'chez-lines)
    (user-error "Requires Chez and native snapshot range delivery"))
  (cf-emacs--run-chez script callback (cons first limit)))

(defun cf-emacs-chez-review (script &optional lines callback)
  "Review edits from trusted local Chez SCRIPT before applying them.
With prefix LINES, send only the lines touched by the active region
or the current line.  Otherwise send the entire accessible snapshot.
Return the process.  CALLBACK receives a review buffer, 0 for no
changes, or an error object.  Without CALLBACK, show the review."
  (interactive "fTrusted local Chez script to review: \nP")
  (unless (and (cf-emacs-capability-p 'edit-review)
               (or (not lines) (cf-emacs-capability-p 'chez-lines)))
    (user-error "Snapshot review unavailable"))
  (require 'cf-emacs-review)
  (cf-emacs--run-chez script callback (and lines (cons nil nil)) t))

(defun cf-emacs--chez-span (snapshot lines)
  "Resolve LINES against SNAPSHOT before starting the process."
  (let ((first (car lines)) (limit (cdr lines)))
    (unless (or first limit)
      (let* ((region (use-region-p))
             (lo (if region (region-beginning) (point)))
             (hi (if region (max lo (1- (region-end))) lo))
             (base (cf-emacs--snapshot-begin snapshot)))
        (setq first (cf-emacs-snapshot-line-at snapshot (- lo base))
              limit (1+ (cf-emacs-snapshot-line-at snapshot (- hi base))))))
    (unless (and (natnump first) (natnump limit)
                 (< first limit) (<= limit (cf-emacs-snapshot-line-count snapshot)))
      (user-error "Invalid snapshot line range"))
    (cons (car (cf-emacs-snapshot-line-range snapshot first))
          (cdr (cf-emacs-snapshot-line-range snapshot (1- limit))))))

(defun cf-emacs--run-chez (script callback lines &optional review)
  "Send the accessible snapshot or its LINES to SCRIPT and notify CALLBACK."
  (unless enable-multibyte-characters (user-error "Expected a text buffer"))
  (when (eq buffer-undo-list t) (user-error "Enable undo first"))
  (barf-if-buffer-read-only)
  (let* ((snapshot (cf-emacs-buffer-snapshot))
         (span (and lines (cf-emacs--chez-span snapshot lines)))
         (origin (and review (expand-file-name script)))
         (process (cf-emacs--start-chez
                   script snapshot span
                   (lambda (edits) (cf-emacs--apply-chez-edits snapshot span edits origin))
                   callback review)))
    ;; Peer requests share the transport but have their own lifetime.
    (process-put process 'cf-chez-source (current-buffer))
    (process-put process 'cf-chez-operation
                 (cond (review "Review") (span "Edit lines") (t "Edit buffer")))
    process))

(defun cf-emacs--chez-jobs ()
  "Return live edit and review processes started from the current buffer."
  (seq-filter (lambda (p) (and (eq (process-get p 'cf-chez-source) (current-buffer))
                               (process-live-p p)))
              (process-list)))

(defun cf-emacs-chez-cancel (&optional process)
  "Cancel a running Chez edit or review in the current buffer.
When several requests are running, prompt for one interactively.
From Lisp, pass the returned PROCESS to disambiguate concurrent requests.
The completion callback receives an error and any output is discarded."
  (interactive
   (let ((jobs (cf-emacs--chez-jobs)))
     (when (cdr jobs)
       (let ((choices (mapcar (lambda (p)
                                (cons (format "%s  %s  [%s]" (process-get p 'cf-chez-operation)
                                              (car (last (process-command p)))
                                              (process-name p))
                                      p))
                              jobs)))
         (list (or (cdr (assoc (completing-read "Cancel Chez request: " choices nil t)
                               choices))
                   (user-error "No Chez request selected")))))))
  (let ((jobs (cf-emacs--chez-jobs)))
    (unless process
      (when (cdr jobs) (user-error "Specify which Chez process to cancel"))
      (setq process (car jobs)))
    (unless (memq process jobs) (user-error "No matching Chez request in this buffer"))
    (process-put process 'cf-chez-cancelled t)
    (delete-process process)))

(defun cf-emacs--start-chez (script snapshot span consume callback &optional review)
  "Send SNAPSHOT or SPAN to SCRIPT and pass parsed edits to CONSUME.
Deliver its result or error to CALLBACK, or display it for an interactive
edit or REVIEW.  CONSUME determines which version may accept the edits."
  (when (file-remote-p (expand-file-name script)) (user-error "Select a local script"))
  (let* ((program (or (cf-emacs--chez) (user-error "Chez Scheme unavailable")))
         (path (expand-file-name script))
         (default-directory (file-name-directory path))
         (output (generate-new-buffer " *Chez edits*"))
         (async (cf-emacs-capability-p 'async-snapshot-input))
         (started nil) (proc nil) (stderr nil))
    (unwind-protect
        (progn
          (with-current-buffer output (set-buffer-multibyte nil))
          (setq stderr
                (make-pipe-process
                 :name "chez-stderr" :buffer nil :coding 'utf-8-unix :noquery t
                 :filter #'cf-emacs--diagnostics :sentinel #'ignore))
          (setq proc
                (make-process
                 :name "chez-edit" :buffer output :stderr stderr
                 :connection-type 'pipe
                 :command (list program "--script" path)
                 :coding '(no-conversion . utf-8-unix) :noquery t
                 :sentinel
                 (lambda (process _event)
                   (when (and started
                              (memq (process-status process) '(exit signal)))
                     (set-process-sentinel process #'ignore)
                     (process-put process 'cf-chez-source nil)
                     (cf-emacs--finish process output stderr async consume
                                       callback review)))))
          (cond
           (span (internal--process-send-snapshot-range
                  proc (cf-emacs--snapshot-storage snapshot) (car span) (cdr span)))
           (async (internal--process-send-snapshot
                   proc (cf-emacs--snapshot-storage snapshot)))
           (t (process-send-string proc (cf-emacs-snapshot-text snapshot))
              (process-send-eof proc)))
          (prog1 proc (setq started t)))
      (unless started
        (when proc
          (set-process-sentinel proc #'ignore)
          (delete-process proc))
        (when stderr (delete-process stderr))
        (when (buffer-live-p output) (kill-buffer output))))))

(provide 'cf-emacs-refactoring)
;;; cf-emacs-refactoring.el ends here
