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
