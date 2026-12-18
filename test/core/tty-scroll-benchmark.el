;;; tty-scroll-benchmark.el --- Vertical terminal updates -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(defconst core-tty-scroll-source (expand-file-name load-file-name))
(load (expand-file-name "tty-layout.el" (file-name-directory load-file-name)) nil t)

(defun core-tty-scroll-cycle (starts)
  (dolist (start starts)
    (goto-char start)
    (set-window-start nil start)
    (force-mode-line-update)
    (redisplay t)))

(defun core-tty-scroll-sample (distance)
  (let* ((starts (list (save-excursion (goto-char 1) (forward-line distance) (point)) 1))
         (trace (make-temp-file "tty-scroll-"))
         bytes samples)
    (unwind-protect
        (progn
          (core-tty-scroll-cycle starts)
          (open-termscript trace)
          (unwind-protect
              (dotimes (_ 10) (core-tty-scroll-cycle starts))
            (open-termscript nil))
          (setq bytes (file-attribute-size (file-attributes trace)))
          (dotimes (_ 5)
            (garbage-collect)
            (let ((start (current-time)))
              (dotimes (_ 50) (core-tty-scroll-cycle starts))
              (push (* 1000 (float-time (time-since start))) samples)))
          (format "%d rows, +/- %d, %d bytes/20 frames, %.3f ms/100 frames\n"
                  (frame-height) distance bytes (nth 2 (sort samples #'<))))
      (delete-file trace))))

(defun core-tty-scroll-child ()
  (let ((result
         (condition-case err
             (progn
               (unless (= (window-body-width) 80)
                 (error "Expected an 80-column PTY"))
               (switch-to-buffer (get-buffer-create "*tty-scroll*"))
               (setq-local mode-line-format '("line %l  %p") truncate-lines t)
               (dotimes (i (+ 20 (frame-height)))
                 (insert (format "row %04d (defun 处理 (入力) 한글 👩‍💻)  value-%04d\n" i i)))
               (goto-char 1)
               (redraw-frame)
               (redisplay t)
               (let ((report (mapconcat #'core-tty-scroll-sample '(1 4) "")))
                 (with-temp-file (getenv "EMACS_TTY_REPORT") (insert report)))
               "ok")
           (error (error-message-string err)))))
    (with-temp-file (getenv "EMACS_TTY_OUTPUT") (insert result))
    (kill-emacs (if (equal result "ok") 0 1))))

(defun core-tty-scroll-benchmark ()
  (let ((process-environment (copy-sequence process-environment))
        (report (make-temp-file "tty-scroll-")))
    (unwind-protect
        (progn
          (setenv "EMACS_TTY_REPORT" report)
          (dolist (rows '(24 96 256))
            (core-tty-run core-tty-scroll-source "core-tty-scroll-child" nil 80 rows)
            (with-temp-buffer
              (insert-file-contents report)
              (princ (buffer-string)))))
      (delete-file report))))

;;; tty-scroll-benchmark.el ends here
