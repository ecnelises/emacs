;;; native-terminal-benchmark.el --- Local replay -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'native-terminal)
(declare-function eat-term-make "eat" (buffer position))
(declare-function eat-term-resize "eat" (terminal width height))
(declare-function eat-term-process-output "eat" (terminal output))
(declare-function eat-term-redisplay "eat" (terminal))
(defvar eat-term-scrollback-size)

(defun core-native-terminal-replay (backend)
  "Replay 1000 synthetic lines using BACKEND, either native or eat."
  (with-temp-buffer
    (let* ((text (apply #'concat (make-list 100 "build \e[32mOK\e[0m 你好 0123456789\r\n")))
           (bytes (encode-coding-string text 'utf-8-unix))
           (eat-term-scrollback-size (* 512 25))
           (eat (when (eq backend 'eat)
                  (require 'eat)
                  (eat-term-make (current-buffer) 1))))
      (if eat
          (eat-term-resize eat 80 24)
        (native-terminal-mode)
        (setq native-terminal--screen (internal--vt-size nil 80 24))
        (native-terminal--paint t))
      (garbage-collect)
      (let ((start (current-time)) (gc gcs-done))
        (dotimes (_ 10)
          (if eat
              (progn (eat-term-process-output eat text) (eat-term-redisplay eat))
            (internal--vt-feed native-terminal--screen bytes)
            (native-terminal--paint)))
        (let ((ms (* 1000 (float-time (time-since start)))))
          (goto-char (point-max))
          (unless (re-search-backward "build OK +你 *好 0123456789" nil t)
            (error "Missing replay output"))
          (princ (format "%s %.3f ms %d GCs\n" backend ms (- gcs-done gc))))))))

(defun core-native-terminal-scroll (rows steps)
  "Time STEPS single-line scrolls on an 80-column screen with ROWS."
  (with-temp-buffer
    (native-terminal-mode)
    (setq native-terminal--screen (internal--vt-size nil 80 rows))
    (let ((bytes (encode-coding-string "build \e[32mOK\e[0m 你好 0123456789\r\n" 'utf-8)))
      (dotimes (_ rows) (internal--vt-feed native-terminal--screen bytes))
      (native-terminal--paint t)
      (garbage-collect)
      (let ((start (current-time)) (gc gcs-done) (conses (car (memory-use-counts))))
        (dotimes (_ steps)
          (internal--vt-feed native-terminal--screen bytes)
          (native-terminal--paint))
        (princ (format "%d rows %.3f ms %d GCs %d conses\n" rows
                       (* 1000 (float-time (time-since start))) (- gcs-done gc)
                       (- (car (memory-use-counts)) conses))))
      (unless (and (= (line-number-at-pos) rows)
                   (= (1- rows) (count-matches "build OK 你好" 1 (point-max))))
        (error "Scroll replay changed the screen")))))

(defun core-native-terminal-flood (&optional cold)
  "Measure scheduled edit to redisplay return during 100000 PTY lines.
Run in a fresh graphical editor.  COLD skips the initial mixed-script edit.
This excludes physical input and scanout."
  (unless (display-graphic-p) (error "Requires a graphical frame"))
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (let* ((terminal (with-selected-window (split-window-below)
                         (native-terminal "/bin/sh")))
             (proc (get-buffer-process terminal))
             (period 0.008) (missed 0) times)
        (unwind-protect
            (progn
              (unless cold
                (insert "edit中\n")
                (redisplay t)
                (erase-buffer))
              (redisplay t)
              (with-current-buffer terminal
                (native-terminal--send
                 (concat "awk 'BEGIN {for(i=0;i<100000;i++)"
                         "print i,\"中0123456789abcdefghijklmnop\"}'; exit $?\r")))
              (let* ((start (float-time)) (due (+ start period)))
                (while (process-live-p proc)
                  (when (> (- (float-time) start) 30) (error "PTY timeout"))
                  (if (< (float-time) due)
                      (accept-process-output proc (max 0.0001 (- due (float-time))))
                    (insert "edit中\n")
                    (redisplay t)
                    (let* ((elapsed (- (float-time) due))
                           (skips (floor elapsed period)))
                      (push (* elapsed 1000) times)
                      (setq missed (+ missed skips)
                            due (+ due (* (1+ skips) period))))))
                ;; SIGCHLD can arrive before the final filter and sentinel.
                (while (accept-process-output proc 0.01))
                (redisplay t)
                (unless (and times (= (buffer-size) (* 6 (length times)))
                             (eq (process-status proc) 'exit)
                             (zerop (process-exit-status proc))
                             (with-current-buffer terminal
                               (string-match-p "99999 中0123456789" (buffer-string))))
                  (error "PTY %s/%d edits %d size %d tail %S"
                         (process-status proc) (process-exit-status proc)
                         (length times) (buffer-size)
                         (with-current-buffer terminal
                           (buffer-substring-no-properties
                            (max 1 (- (point-max) 250)) (point-max)))))
                (setq times (sort times #'<))
                (message "%.3f s, %d edits, %d missed slots, P50/P95/max %.2f/%.2f/%.2f ms"
                         (- (float-time) start) (length times) missed
                         (nth (/ (length times) 2) times)
                         (nth (floor (* 0.95 (length times))) times)
                         (car (last times)))))
          (when (process-live-p proc) (delete-process proc))
          (kill-buffer terminal))))))

(defun core-native-terminal-first-paint ()
  "Time the first mixed-script PTY row in a fresh graphical editor."
  (unless (display-graphic-p) (error "Requires a graphical frame"))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (native-terminal-mode)
      (setq native-terminal--direct t
            native-terminal--screen (internal--vt-size nil 60 12))
      (native-terminal--paint t)
      (redisplay t)
      (dolist (text '("中" "文" "。" "，" "👋" "你好"))
        (let ((bytes (encode-coding-string text 'utf-8))
              (start (float-time)))
          (internal--vt-feed native-terminal--screen bytes)
          (native-terminal--paint)
          (redisplay t)
          (princ (format "%s %.2f ms\n" text (* 1000 (- (float-time) start)))
                 'external-debugging-output))))))
