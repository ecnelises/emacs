;;; cocoa-face-bench.el --- Family overrides during redisplay -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(defun core-face-cost (label count function)
  (garbage-collect)
  (let* ((gc-cons-threshold most-positive-fixnum)
         (start (current-time))
         (conses cons-cells-consed)
         (cells vector-cells-consed))
    (dotimes (_ count) (funcall function))
    (let ((used (- cons-cells-consed conses))
          (slots (- vector-cells-consed cells)))
      (princ (format "Face %s n=%d cons=%d slots=%d ms=%.3f\n"
                     label count used slots (* 1000 (float-time (time-since start))))
             'external-debugging-output))))

(defun core-cocoa-face-and-exit ()
  (condition-case err
      (progn
        (delete-other-windows)
        (switch-to-buffer (get-buffer-create "*faces*"))
        (setq-local truncate-lines t mode-line-format nil)
        (dotimes (i 480)
          (insert (propertize (format "%04d" i) 'face '(:family "Menlo"))
                  (format "  (defun 处理文本-%d (输入)   ; 日本語 한글 𠀀 👩‍💻\n" i)))
        (select-frame-set-input-focus (selected-frame))
        (redisplay t)
        (sit-for 0.5)
        (dolist (enabled '(nil t))
          (let ((jank-profiler-enabled enabled))
            (goto-char 1)
            (set-window-start nil 1)
            (redisplay t)
            (dotimes (_ 20) (forward-line 3) (set-window-start nil (point)) (redisplay t))
            (princ (format "Recording %S\n" enabled) 'external-debugging-output)
            (core-face-cost 'lookup 10000 (lambda () (font-at 1)))
            (core-face-cost 'idle 100 (lambda () (redisplay t)))
            (core-face-cost 'scroll 100 (lambda ()
                                         (forward-line 3)
                                         (set-window-start nil (point))
                                         (redisplay t)))
            (unless (internal--buffer-view-deferred-p) (error "Materialized buffer"))))
        (kill-emacs 0))
    (error (princ (format "Failed %S\n" err) 'external-debugging-output)
           (kill-emacs 1))))

;;; cocoa-face-bench.el ends here
