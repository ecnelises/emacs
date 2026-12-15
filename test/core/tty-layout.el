;;; tty-layout.el --- Check redisplay in a pseudo-terminal  -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(defconst core-tty-source (expand-file-name load-file-name))

(defun core-tty-case (text size positions)
  "Compare SIZE and trailing cursor POSITIONS after redisplaying TEXT."
  (erase-buffer)
  (insert text)
  (goto-char (point-min))
  (redraw-frame)
  (redisplay t)
  (let ((actual (window-text-pixel-size nil (point-min) (point-max)))
        (xy (mapcar (lambda (i) (posn-x-y (posn-at-point i)))
                    (number-sequence (- (1+ (point-max)) (length positions))
                                     (point-max)))))
    (unless (and (equal actual size) (equal xy positions))
      (error "%S gave %S %S, expected %S %S" text actual xy size positions))))

(defun core-tty-child ()
  (let ((result
         (condition-case err
             (progn
               (delete-other-windows)
               (switch-to-buffer (get-buffer-create "*tty-layout*"))
               (setq-local tab-width 8 mode-line-format nil)
               (unless (and (null window-system) (= (window-body-width) 80)
                            (= (char-width ?界) 2))
                 (error "Expected an 80-column UTF-8 terminal"))
               (core-tty-case "A界\tZ" '(9 . 1)
                              '((0 . 0) (1 . 0) (3 . 0) (8 . 0) (9 . 0)))
               (core-tty-case "12345678\tX" '(17 . 1)
                              '((8 . 0) (16 . 0) (17 . 0)))
               (core-tty-case "e\u0301\tQ" '(9 . 1)
                              '((0 . 0) (1 . 0) (1 . 0) (8 . 0) (9 . 0)))
               (core-tty-case "אבג\tד" '(9 . 1)
                              '((79 . 0) (78 . 0) (77 . 0) (76 . 0) (71 . 0) (70 . 0)))
               (core-tty-case "אב界ג" '(5 . 1)
                              '((79 . 0) (78 . 0) (77 . 0) (75 . 0) (74 . 0)))
               (core-tty-case (concat "A" (propertize " " 'display '(space :width 5)) "B")
                              '(7 . 1) '((0 . 0) (1 . 0) (6 . 0) (7 . 0)))
               (core-tty-case (concat (make-string 77 ?x) "\tZ") '(79 . 2)
                              '((77 . 0) (1 . 1) (2 . 1)))
               "ok")
           (error (error-message-string err)))))
    (with-temp-file (getenv "EMACS_TTY_OUTPUT") (insert result))
    (kill-emacs (if (equal result "ok") 0 1))))

(defun core-tty-check ()
  "Run the same executable interactively under a PTY with a bounded wait."
  (let ((process-environment (copy-sequence process-environment))
        (process-connection-type t)
        (file (make-temp-file "tty-layout-"))
        (exe (expand-file-name invocation-name invocation-directory))
        child)
    (unwind-protect
        (progn
          (setenv "TERM" "xterm-256color")
          (setenv "LC_ALL" "en_US.UTF-8")
          (setenv "EMACS_TTY_OUTPUT" file)
          (setenv "COLUMNS" "80")
          (setenv "LINES" "24")
          (setq child (start-process "layout" nil exe "-Q" "-nw" "--no-splash"
                                     "-l" core-tty-source "-f" "core-tty-child"))
          (set-process-window-size child 24 80)
          (let ((deadline (+ 15 (float-time))))
            (while (and (process-live-p child) (< (float-time) deadline))
              (accept-process-output child 0.1)))
          (with-temp-buffer
            (insert-file-contents file)
            (unless (and (eq (process-status child) 'exit)
                         (zerop (process-exit-status child))
                         (equal (buffer-string) "ok"))
              (error "TTY layout %s (%s): %s" (process-status child)
                     (process-exit-status child) (buffer-string))))
          (message "TTY layout passed"))
      (when (and child (process-live-p child)) (delete-process child))
      (delete-file file))))

;;; tty-layout.el ends here
