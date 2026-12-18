;;; cocoa-scroll.el --- Measure mixed-script scroll updates -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-refactoring)
(require 'cocoa-metal (expand-file-name "cocoa-metal.el" (file-name-directory load-file-name)))


(defun core-scroll-percentiles (samples)
  (when samples
    (let* ((sorted (vconcat (sort samples #'<)))
           (n (length sorted)))
      (cons n (mapcar (lambda (p) (aref sorted (1- (ceiling (* p n) 100))))
                      '(50 95 99))))))

(defun core-scroll-wait (seconds)
  "Pump native events until SECONDS elapse in this isolated editor."
  (let ((start (current-time)) (remaining seconds))
    (while (> remaining 0)
      (read-event nil nil remaining)
      (setq remaining (- seconds (float-time (time-since start)))))))

(defun core-scroll-step (lines)
  (unless (zerop (forward-line lines)) (error "Incomplete scroll step"))
  (set-window-start nil (point))
  (redisplay t))

(defun core-scroll-breakdown (events)
  "Report the slowest five percent of the 120 timed scroll calls."
  (let* ((jank-profiler-enabled nil)
         (calls (jank-profiler-breakdown 'benchmark events)))
    (unless (and (= 120 (length calls))
                 (seq-every-p (lambda (c)
                                (and (zerop (plist-get c :missing-ms))
                                     (assq 'frame-flush (plist-get c :self-ms))))
                              calls))
      (error "Incomplete scroll timing history"))
    (dolist (kind '(benchmark frame-flush layout layout-reuse glyph cocoa-scroll
                    cocoa-prepare cocoa-repair cocoa-repair-scroll cocoa-damage metal-handoff))
      (let ((times (mapcar (lambda (call)
                             (alist-get kind (plist-get call :self-ms) 0.0))
                           calls)))
        (princ (format "Scroll self %s %S\n" kind (core-scroll-percentiles times))
               'external-debugging-output)))
    (dolist (call (seq-take calls 6))
      (princ (format "Scroll slow %.3f%s\n" (plist-get call :total-ms)
                     (mapconcat (lambda (pair)
                                  (format " %s=%.3f" (car pair) (cdr pair)))
                                (plist-get call :self-ms) ""))
             'external-debugging-output))))

(defun core-scroll-sample (hz lines)
  "Scroll LINES physical lines per request on a schedule of HZ requests per second."
  (let ((period (/ 1.0 hz))
        ;; Two ringfuls suffice for this fixture.  A full buffer signals
        ;; before overwriting any part of the history.
        (storage (and (fboundp 'jank-profiler-read-into)
                      (make-vector (* 8192 8) nil)))
        (count 0) alloc collections timings display-times phases gaps batches events
        report offered
        before cursor started elapsed (materialized 0) (visible 0))
    (goto-char (point-min))
    (when (< lines 0) (forward-line (* -120 lines)))
    (set-window-start nil (point))
    (redisplay t)
    (core-scroll-wait 0.2)
    (when-let* ((state (core-cocoa-metal-probe 'display-state)))
      (princ (apply #'format "Scroll window active=%d key=%d space=%d occluded=%d asleep=%d max-hz=%d\n"
                    state)
             'external-debugging-output))
    ;; Keep the preceding rate's reporting allocations out of this
    ;; measurement.  Automatic GC stays enabled throughout the trial.
    (garbage-collect)
    (setq before (core-cocoa-metal-probe))
    (jank-profiler-reset)
    (setq cursor (aref (jank-profiler-read) 0)
          collections gcs-done alloc (memory-use-counts) started (current-time))
    (dotimes (i 120)
      (let ((start (current-time)))
        (when (= i 119) (setq elapsed (float-time (time-since started))))
        (jank-profiler-call 'benchmark #'core-scroll-step lines)
        (push (* 1000.0 (float-time (time-since start))) timings)
        (unless (and (= (point) (window-start))
                     (internal--buffer-view-deferred-p))
          (error "Unexpected window or buffer state at step %d" i))
        ;; Let AppKit deliver frame callbacks.  Leave the generation
        ;; intact between reads, including while draining the last frame.
        (if (= i 119)
            (core-scroll-wait 0.2)
          (core-scroll-wait (- (* (1+ i) period) (float-time (time-since started)))))
        (when (= (mod i 6) 5)
          (let ((batch (if storage (jank-profiler-read-into cursor storage count)
                         (jank-profiler-read cursor))))
            (setq cursor (aref batch 0))
            (if storage
                (cl-incf count (aref batch 2))
              (push (aref batch 2) batches)
              (cl-incf count (length (aref batch 2))))
            (unless (zerop (aref batch 1)) (error "Event ring overrun"))
            (when (core-cocoa-metal-probe 'visible)
              (setq visible (1+ visible)))))))
    (let ((end (memory-use-counts)))
      (princ (format "Scroll reader=%s events=%d cons=%d cells=%d gc=%d\n"
                     (if storage 'flat 'list) count (- (car end) (car alloc))
                     (- (nth 2 end) (nth 2 alloc)) (- gcs-done collections))
             'external-debugging-output))
    ;; Decode and account only after the last timed update.
    (let ((jank-profiler-enabled nil))
      (setq events (if storage
                       (cl-loop for i from 0 below (* 8 count) by 8
                                collect (seq-subseq storage i (+ i 8)))
                     (apply #'append (nreverse batches))))
      (setq report (jank-profiler-display-summary events)
            offered (plist-get report :offers))
      (princ (format "Scroll outcomes=%S\n" report) 'external-debugging-output)
      (dolist (event events)
        (let ((kind (aref event 3)))
          (when (memq kind '(frame-flush cocoa-prepare cocoa-repair cocoa-repair-scroll
                             cocoa-damage metal-handoff metal-queue metal-drawable metal-encode metal-submit
                             metal-gpu metal-coalesced metal-skipped metal-display metal-present
                             metal-draw-offer metal-draw-display metal-callback-delay))
            (push (/ (aref event 5) 1e6) (alist-get kind phases)))
          (when (eq kind 'metal-display)
            (push (+ (aref event 4) (aref event 5)) display-times))
          (when (eq kind 'rope-materialize)
            (setq materialized (1+ materialized))))))
    (setq display-times (sort display-times #'<))
    (while (cdr display-times)
      (push (/ (- (cadr display-times) (car display-times)) 1e6) gaps)
      (pop display-times))
    (princ (format "Scroll backend=%s hz=%d lines=%d achieved=%.1f visible=%d pixels=%dx%d main=%S intervals=%S offered=%d unresolved=%d materializations=%d\n"
                   (or (getenv "EMACS_COCOA_METAL") "cocoa") hz lines
                   (/ 119.0 elapsed) visible (frame-pixel-width) (frame-pixel-height)
                   (core-scroll-percentiles timings) (core-scroll-percentiles gaps)
                   offered (plist-get report :unresolved) materialized)
           'external-debugging-output)
    (when before
      (let ((stats (plist-get (jank-profiler-session) :by-kind)))
        (dolist (kind '(benchmark metal-draw-offer metal-draw-display))
          (when-let* ((row (alist-get kind stats)))
            (princ (format "Scroll budget %s samples=%d >=8330us=%d >=16670us=%d\n"
                           kind (plist-get row :count) (plist-get row :ge8330us)
                           (plist-get row :ge16670us))
                   'external-debugging-output)))))
    (core-scroll-breakdown events)
    (when before
      (let ((after (core-cocoa-metal-probe)))
        (core-metal-report-glyphs "Scroll" before after)
        (princ (format "Scroll partial-repeats=%d unchanged=%d errors=%d\n"
                       (- (core-metal-partial-repeats after) (core-metal-partial-repeats before))
                       (- (core-metal-unchanged after) (core-metal-unchanged before))
                       (- (core-metal-errors after) (core-metal-errors before)))
               'external-debugging-output)
        (princ (format "Scroll async-flushes=%d\n"
                       (- (core-metal-async-flushes after)
                          (core-metal-async-flushes before)))
               'external-debugging-output)
        (princ (format "Scroll texture-creates=%d texture-hits=%d\n"
                       (- (core-metal-texture-creates after) (core-metal-texture-creates before))
                       (- (core-metal-texture-hits after) (core-metal-texture-hits before)))
               'external-debugging-output)
        (princ (format "Scroll blits=%d pixels=%d repair=%d total=%d moved=%d requested=%d\n"
                       (- (core-metal-scroll-copies after) (core-metal-scroll-copies before))
                       (- (core-metal-scroll-pixels after) (core-metal-scroll-pixels before))
                       (- (core-metal-copied after) (core-metal-copied before))
                       (- (core-metal-full after) (core-metal-full before))
                       (- (core-metal-scroll-written after) (core-metal-scroll-written before))
                       (- (core-metal-scroll-requested after) (core-metal-scroll-requested before)))
               'external-debugging-output)))
    (dolist (phase phases)
      (princ (format "Scroll %s %S\n" (car phase) (core-scroll-percentiles (cdr phase)))
             'external-debugging-output))
    (when (and (equal (getenv "EMACS_COCOA_METAL") "atlas")
               (not (assq 'metal-submit phases)))
      (error "No Metal frames submitted"))
    (unless (= offered (length (alist-get 'metal-handoff phases)))
      (error "Missing or duplicate main-thread handoff"))
    (dolist (key '(:failed :abandoned :orphaned :duplicates :unresolved))
      (unless (zerop (plist-get report key)) (error "Bad Metal outcome %S" report)))
    (unless (zerop materialized) (error "Scroll populated a compatibility view"))))

(defun core-cocoa-scroll-and-exit ()
  (condition-case err
      (progn
        (delete-other-windows)
        (switch-to-buffer (get-buffer-create "*scroll*"))
        (setq-local truncate-lines t mode-line-format nil)
        (let ((lines (string-to-number (or (getenv "EMACS_BENCH_SCROLL_LINES") "1"))))
          (unless (and (integerp lines) (<= 1 (abs lines) 32))
            (error "Expected a nonzero step of up to 32 lines"))
          (dotimes (i (max 320 (+ 160 (* 120 (abs lines)))))
            (insert (format "%04d  (defun 处理文本-%d (输入)   ; 日本語 한글 𠀀 👩‍💻\n" i i)))
          (internal--buffer-snapshot)
          (select-frame-set-input-focus (selected-frame))
          (redisplay t)
          (core-scroll-wait 0.2)
          (princ (format "Scroll drawables=%S\n" (core-cocoa-metal-probe 'scroll-setup))
                 'external-debugging-output)
          (core-scroll-wait 0.5)
          (if-let* ((rate (getenv "EMACS_BENCH_SCROLL_HZ")))
              (progn
                (unless (string-match-p "\\`[1-9][0-9]\\{0,2\\}\\'" rate)
                  (error "Expected a scroll rate of 1 to 999 Hz"))
                (core-scroll-sample (string-to-number rate) lines))
            (dolist (hz '(60 120)) (core-scroll-sample hz lines))))
        (kill-emacs 0))
    (error
     (princ (format "Scroll failed %S\n" err) 'external-debugging-output)
     (kill-emacs 1))))

(defun core-cocoa-sip-and-exit ()
  "Measure the first redisplay of supplementary Han characters."
  (condition-case err
      (progn
        (when (equal (getenv "EMACS_BENCH_SIP") "legacy")
          (set-fontset-font "fontset-default" '(#x20000 . #x2ffff)
                            '(nil . "unicode-sip")))
        (switch-to-buffer (get-buffer-create "*supplementary*"))
        (setq-local mode-line-format nil)
        (insert "入力 文a")
        (redisplay t)
        (dolist (ch '(#x20000 #x20bb7 #x20087 #x2a6a5 #x2ffff #x20bb7))
          (let ((start (current-time)))
            (insert ch)
            (redisplay t)
            (let* ((ms (* 1000 (float-time (time-since start))))
                   (font (font-at (1- (point))))
                   (glyph (and font (aref (font-get-glyphs font 0 1 (vector ch)) 0))))
              (princ (format "SIP %x %.3f ms %S %S\n" ch ms
                             (and font (font-get font :core-text-name))
                             (and glyph (aref glyph 3)))
                     'external-debugging-output))))
        (unless (internal--buffer-view-deferred-p)
          (error "Unexpected buffer materialization"))
        (kill-emacs 0))
    (error
     (princ (format "SIP failed %S\n" err) 'external-debugging-output)
     (kill-emacs 1))))

(defun core-cocoa-check-input-session (summary)
  "Compare session totals against a complete incremental event trace."
  (let ((session (jank-profiler-input-session)))
    (princ (format "Input session=%S\n" session) 'external-debugging-output)
    (unless (= (plist-get session :inputs) (plist-get summary :inputs))
      (error "Session input count differs from complete history"))
    (dolist (kind '(:display-ms :native-display-ms))
      (let ((row (plist-get session kind))
            (exact (plist-get summary kind)))
        (dolist (field '(:count :ge8 :ge16 :ge33 :ge100))
          (unless (equal (plist-get row field) (plist-get exact field))
            (error "Session %s %s differs from complete history" kind field)))
        (when exact
          (unless (and (<= (plist-get exact :p50) (plist-get row :p50-upper))
                       (<= (plist-get exact :p95) (plist-get row :p95-upper))
                       (<= (plist-get exact :p99) (plist-get row :p99-upper)))
            (error "Invalid session percentile bounds for %s" kind)))))))

(defun core-cocoa-input-and-exit ()
  "Dispatch synthetic mixed-script keys and measure first display."
  (condition-case err
      (let ((keys (apply #'concat (make-list 15 "文a𠀀한")))
            before cursor events started (visible 0) (index 0) slow layouts)
        (delete-other-windows)
        (switch-to-buffer (get-buffer-create "*input*"))
        (setq-local mode-line-format nil)
        (insert "入力 ")
        (internal--buffer-snapshot)
        (select-frame-set-input-focus (selected-frame))
        (redisplay t)
        (core-scroll-wait 0.2)
        (core-cocoa-metal-probe 'scroll-setup)
        (core-scroll-wait 0.5)
        (jank-profiler-reset)
        (setq before (core-cocoa-metal-probe)
              cursor (aref (jank-profiler-read) 0))
        (dotimes (i (length keys))
          (setq started (current-time))
          (execute-kbd-macro (vector (aref keys i)))
          (redisplay t)
          (core-scroll-wait (if (= (1+ i) (length keys)) 0.2
                              (- 0.05 (float-time (time-since started)))))
          (when (core-cocoa-metal-probe 'visible) (cl-incf visible))
          (let ((batch (jank-profiler-read cursor)))
            (unless (zerop (aref batch 1)) (error "Event ring overrun"))
            (let ((ns 0))
              (dolist (e (aref batch 2))
                (when (eq (aref e 3) 'layout)
                  (cl-incf ns (aref e 6))))
              (push (/ ns 1e6) layouts))
            (setq cursor (aref batch 0)
                  events (nconc (nreverse (aref batch 2)) events))))
        (setq events (nreverse events))
        (unless (and (internal--buffer-view-deferred-p)
                     (equal (buffer-string) (concat "入力 " keys)))
          (error "Unexpected input or buffer state"))
        (let* ((stats (jank-profiler-summary events))
               (summary (jank-profiler-input-summary events))
               (id (plist-get summary :slowest-frame))
               (frame (and id (jank-profiler-frame id events))))
          (dolist (e events)
            (when (eq (aref e 3) 'keyboard)
              (cl-incf index)
              (when (and frame (= (aref e 0) (plist-get frame :input)))
                (setq slow index))))
          (core-cocoa-check-input-session summary)
          (core-metal-report-glyphs "Input" before (core-cocoa-metal-probe))
          (princ (format "Input first four layout self ms=%S\n"
                         (seq-take (nreverse layouts) 4))
                 'external-debugging-output)
          (princ (format "Input visible=%d summary=%S offers=%S skipped=%S slowest-key=%S self=%S metal=%S\n"
                         visible summary (assq 'metal-offer stats)
                         (assq 'metal-skipped stats) slow
                         (seq-take (plist-get frame :self-ms) 5) (plist-get frame :metal-ms))
                 'external-debugging-output)
          (unless (and (>= (plist-get summary :inputs) (length keys))
                       (assq 'metal-submit stats)
                       (not (assq 'rope-materialize stats))
                       (or (not (assq 'metal-display stats)) frame))
            (error "Incomplete input trace")))
        (kill-emacs 0))
    (error
     (princ (format "Input failed %S\n" err) 'external-debugging-output)
     (kill-emacs 1))))

(defun core-cocoa-replace-sample (target path async)
  "Post a native key before each replacement in the hidden TARGET."
  (let ((coding-system-for-read 'utf-8-dos)
        (visible 0) events cursor elapsed)
    (jank-profiler-reset)
    (setq cursor (aref (jank-profiler-read) 0))
    (cl-labels ((collect ()
                  (let ((batch (jank-profiler-read cursor)))
                    (unless (zerop (aref batch 1)) (error "Event ring overrun"))
                    (setq cursor (aref batch 0))
                    (dolist (e (aref batch 2))
                      (when (memq (aref e 3) '(keyboard input-queue metal-display
                                               metal-present metal-offer metal-submit
                                               metal-skipped rope-materialize))
                        (push e events))))))
      (dotimes (_ 12)
        (with-current-buffer target
          (let ((at (1+ (/ (buffer-size) 2))))
            (subst-char-in-region at (1+ at) ?a ?b)))
        (garbage-collect)
        (collect)
        (let (process answer event (start (float-time)))
          (unwind-protect
              (progn
                (unless (core-cocoa-post-key) (error "No test window"))
                (with-current-buffer target
                  (if async
                      (setq process (cf-emacs-replace-from-file-async
                                     path (lambda (value) (setq answer value))))
                    (setq answer (cadr (insert-file-contents path nil nil nil t)))))
                (setq event (read-event nil nil 2))
                (unless (eq event ?a) (error "Missing local key event"))
                (let ((last-command-event event)) (self-insert-command 1))
                (redisplay t)
                (collect)
                (with-timeout (10 (error "Replacement timed out"))
                  (while (not answer)
                    (accept-process-output process 0.005)
                    (collect)))
                (push (* 1000 (- (float-time) start)) elapsed)
                (unless (and (equal answer 1)
                             (with-current-buffer target
                               (and (internal--buffer-view-deferred-p)
                                    (= ?a (char-after (1+ (/ (buffer-size) 2)))))))
                  (error "Unexpected replacement result %S" answer))
                (core-scroll-wait 0.10)
                (when (core-cocoa-metal-probe 'visible) (cl-incf visible))
                (collect))
            (when (and process (process-live-p process)) (delete-process process))))))
    (setq events (nreverse events))
    (let* ((summary (jank-profiler-input-summary events))
           (stats (jank-profiler-summary events)))
      (core-cocoa-check-input-session summary)
      (princ (format "Native replace=%s visible=%d summary=%S elapsed=%S offers=%S skipped=%S\n"
                     (if async "async" "sync") visible summary
                     (core-scroll-percentiles elapsed)
                     (assq 'metal-offer stats) (assq 'metal-skipped stats))
             'external-debugging-output)
      (unless (and (= 12 (plist-get summary :inputs))
                   (= 12 (plist-get (plist-get summary :queue-ms) :count))
                   (assq 'metal-submit stats) (not (assq 'rope-materialize stats))
                   (or (not (assq 'metal-display stats))
                       (plist-get summary :native-display-ms)))
        (error "Incomplete native input trace")))))

(defun core-cocoa-replace-and-exit ()
  "Measure native input while replacing one scalar in 100 MiB of text."
  (condition-case err
      (let ((path (make-temp-file "cf-cocoa-replace-"))
            (target (generate-new-buffer " *replacement*"))
            (coding-system-for-write 'utf-8-dos)
            (coding-system-for-read 'utf-8-dos)
            (block (apply #'concat (make-list 4096 (concat (make-string 252 ?a) "漢\n")))))
        (unwind-protect
            (progn
              (delete-other-windows)
              (switch-to-buffer (get-buffer-create "*native input*"))
              (setq-local mode-line-format nil)
              (insert "入力 ")
              (dotimes (_ 100) (write-region block nil path t 'silent))
              (with-current-buffer target
                (insert-file-contents path)
                (buffer-enable-undo))
              (select-frame-set-input-focus (selected-frame))
              (redisplay t)
              (core-scroll-wait 0.5)
              (core-cocoa-replace-sample target path nil)
              (core-cocoa-replace-sample target path t)
              (unless (equal (buffer-string) (concat "入力 " (make-string 24 ?a)))
                (error "Unexpected native input text")))
          (kill-buffer target)
          (delete-file path))
        (kill-emacs 0))
    (error
     (princ (format "Native replacement failed %S\n" err) 'external-debugging-output)
     (kill-emacs 1))))

(defun core-cocoa-key-cost (enabled)
  "Time 200 AppKit event deliveries with recording ENABLED."
  (let ((jank-profiler-enabled enabled)
        (gc-cons-threshold most-positive-fixnum))
    (garbage-collect)
    (jank-profiler-reset)
    (let ((start (float-time)))
      (dotimes (_ 200)
        (unless (core-cocoa-post-key) (error "No test window"))
        (unless (eq (read-event nil nil 1) ?a) (error "Missing test key")))
      (let ((elapsed (- (float-time) start)))
        (when enabled
          (unless (= 200 (plist-get (cdr (assq 'input-queue (jank-profiler-summary)))
                                    :count))
            (error "Incomplete native queue samples")))
        elapsed))))

(defun core-cocoa-key-cost-and-exit ()
  "Alternate recorder states in an isolated Cocoa event loop."
  (condition-case err
      (progn
        (select-frame-set-input-focus (selected-frame))
        (redisplay t)
        (core-scroll-wait 0.5)
        (core-cocoa-key-cost t)
        (core-cocoa-key-cost nil)
        (let (off on ratios)
          (dotimes (i 20)
            (if (zerop (% i 2))
                (progn (push (core-cocoa-key-cost nil) off)
                       (push (core-cocoa-key-cost t) on))
              (push (core-cocoa-key-cost t) on)
              (push (core-cocoa-key-cost nil) off))
            (push (* 100 (1- (/ (car on) (car off)))) ratios))
          (princ (format "Native dispatch 200 keys off-ms=%S on-ms=%S paired-percent=%S\n"
                         (core-scroll-percentiles (mapcar (lambda (x) (* 1000 x)) off))
                         (core-scroll-percentiles (mapcar (lambda (x) (* 1000 x)) on))
                         (core-scroll-percentiles ratios))
                 'external-debugging-output))
        (kill-emacs 0))
    (error
     (princ (format "Native key cost failed %S\n" err) 'external-debugging-output)
     (kill-emacs 1))))

;;; cocoa-scroll.el ends here
