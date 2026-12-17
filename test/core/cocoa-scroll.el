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

(defun core-scroll-sample (hz)
  "Scroll one line per request on a schedule of HZ requests per second."
  (let ((period (/ 1.0 hz))
        timings display-times phases gaps
        (pending (make-hash-table :test #'eql)) (offered 0)
        before cursor started elapsed (materialized 0) (visible 0))
    (goto-char (point-min))
    (set-window-start nil (point))
    (redisplay t)
    (core-scroll-wait 0.2)
    (setq before (core-cocoa-metal-probe))
    (jank-profiler-reset)
    (setq cursor (aref (jank-profiler-read) 0) started (current-time))
    (dotimes (i 120)
      (let ((start (current-time)))
        (when (= i 119) (setq elapsed (float-time (time-since started))))
        (forward-line 1)
        (set-window-start nil (point))
        (redisplay t)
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
          (let ((batch (jank-profiler-read cursor)))
            (setq cursor (aref batch 0))
            (unless (zerop (aref batch 1)) (error "Event ring overrun"))
            (when (core-cocoa-metal-probe 'visible)
              (setq visible (1+ visible)))
            (dolist (event (aref batch 2))
              (let ((kind (aref event 3)) (id (aref event 7)))
                (cond ((eq kind 'metal-offer)
                       (setq offered (1+ offered))
                       (puthash id t pending))
                      ((memq kind '(metal-skipped metal-coalesced metal-present))
                       (unless (gethash id pending)
                         (error "Missing or duplicate frame outcome %d" id))
                       (remhash id pending)))
                (when (memq kind '(metal-queue metal-drawable metal-encode metal-submit
                                   metal-gpu metal-coalesced metal-skipped metal-display metal-present))
                  (push (/ (aref event 5) 1e6) (alist-get kind phases)))
                (when (eq kind 'metal-display)
                  (push (+ (aref event 4) (aref event 5)) display-times))
                (when (eq kind 'rope-materialize)
                  (setq materialized (1+ materialized)))))))))
    (setq display-times (sort display-times #'<))
    (while (cdr display-times)
      (push (/ (- (cadr display-times) (car display-times)) 1e6) gaps)
      (pop display-times))
    (princ (format "Scroll backend=%s hz=%d achieved=%.1f visible=%d pixels=%dx%d main=%S intervals=%S offered=%d unresolved=%d materializations=%d\n"
                   (or (getenv "EMACS_COCOA_METAL") "cocoa") hz
                   (/ 119.0 elapsed) visible (frame-pixel-width) (frame-pixel-height)
                   (core-scroll-percentiles timings) (core-scroll-percentiles gaps)
                   offered (hash-table-count pending) materialized)
           'external-debugging-output)
    (when before
      (let ((after (core-cocoa-metal-probe)))
        (princ (format "Scroll blits=%d pixels=%d repair=%d total=%d\n"
                       (- (core-metal-scroll-copies after) (core-metal-scroll-copies before))
                       (- (core-metal-scroll-pixels after) (core-metal-scroll-pixels before))
                       (- (core-metal-copied after) (core-metal-copied before))
                       (- (core-metal-full after) (core-metal-full before)))
               'external-debugging-output)))
    (dolist (phase phases)
      (princ (format "Scroll %s %S\n" (car phase) (core-scroll-percentiles (cdr phase)))
             'external-debugging-output))
    (when (and (equal (getenv "EMACS_COCOA_METAL") "atlas")
               (not (assq 'metal-submit phases)))
      (error "No Metal frames submitted"))
    (unless (zerop materialized) (error "Scroll populated a compatibility view"))))

(defun core-cocoa-scroll-and-exit ()
  (condition-case err
      (progn
        (delete-other-windows)
        (switch-to-buffer (get-buffer-create "*scroll*"))
        (setq-local truncate-lines t mode-line-format nil)
        (dotimes (i 320)
          (insert (format "%04d  (defun 处理文本-%d (输入)   ; 日本語 한글 𠀀 👩‍💻\n" i i)))
        (internal--buffer-snapshot)
        (select-frame-set-input-focus (selected-frame))
        (core-scroll-wait 0.5)
        (mapc #'core-scroll-sample '(60 120))
        (kill-emacs 0))
    (error
     (princ (format "Scroll failed %S\n" err) 'external-debugging-output)
     (kill-emacs 1))))

;;; cocoa-scroll.el ends here
