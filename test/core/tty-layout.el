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

(defun core-tty-sync ()
  "Check clear, matrix and final cursor ordering in the terminal trace."
  (let ((trace (make-temp-file "tty-sync-"))
        (original (terminal-parameter nil 'tty-synchronized-output))
        (start "\e[?2026h")
        (end "\e[?2026l"))
    (unwind-protect
        (progn
          (pcase (getenv "TERM")
            ("xterm-cf-sync" (unless original (error "Sync not recognized")))
            ((or "xterm-cf-invalid" "xterm-cf-absent")
             (when original (error "Broken or absent Sync accepted"))))
          (dolist (mode '(t nil t))
            (set-terminal-parameter nil 'tty-synchronized-output mode)
            (erase-buffer)
            (insert "SYNC-PAYLOAD")
            (goto-char 4)
            (open-termscript trace)
            (unwind-protect
                (progn (redraw-frame) (redisplay t))
              (open-termscript nil))
            (with-temp-buffer
              (insert-file-contents-literally trace)
              (goto-char (point-min))
              (if mode
                  (progn
                    (unless (and (search-forward start nil t)
                                 (search-forward "\e[2J" nil t)
                                 (search-forward "SYNC-PAYLOAD" nil t)
                                 (search-forward "\e[2;4H" nil t)
                                 (search-forward end nil t))
                      (error "Incomplete synchronized redraw %S" (buffer-string)))
                    (goto-char (point-min))
                    (dolist (marker (list start end))
                      (unless (= 1 (how-many (regexp-quote marker)
                                             (point-min) (point-max)))
                        (error "Unbalanced sync marker %S" marker))))
                (when (or (search-forward start nil t) (search-forward end nil t))
                  (error "Sync active while disabled"))))))
      (set-terminal-parameter nil 'tty-synchronized-output original)
      (delete-file trace))))

(defun core-tty-damage (&optional width)
  "Check both ends of a sparse update in the actual terminal byte stream."
  (let ((trace (make-temp-file "tty-damage-")))
    (unwind-protect
        (dolist (pair '((?X ?Z) (?界 ?漢) (?X ?Z grow) (?Z ?X shrink)
                        (?X ?Z composed) (?X ?Z insert) (?Z ?X delete)))
          (erase-buffer)
          (insert "pre" (car pair)
                  (if (eq (nth 2 pair) 'composed)
                      (apply #'concat (make-list (or width 48)
                                                 (compose-string "e\u0301")))
                    (make-string (or width 48) ?a))
                  (car pair)
                  (pcase (nth 2 pair)
                    ('grow "") ('shrink "Z")
                    ('insert "0123456789abcdef")
                    ('delete "Z0123456789abcdef")
                    (_ "post")))
          (goto-char 1)
          (redraw-frame)
          (redisplay t)
          (subst-char-in-region 1 (point-max) (car pair) (cadr pair) t)
          (save-excursion
            (goto-char (point-max))
            (pcase (nth 2 pair)
              ('grow (insert "Z")) ('shrink (delete-char -1))
              ('insert (backward-char 16) (insert "Z"))
              ('delete (backward-char 16) (delete-char -1))))
          (open-termscript trace)
          (unwind-protect (redisplay t) (open-termscript nil))
          (with-temp-buffer
            (set-buffer-multibyte nil)
            (insert-file-contents-literally trace)
            (let ((glyph (encode-coding-string (string (cadr pair)) 'utf-8)))
              (unless (and (= (if (memq (nth 2 pair) '(grow insert)) 3 2)
                              (how-many glyph (point-min) (point-max)))
                           (not (string-search "aaaaaaaa" (buffer-string)))
                           (not (string-search "01234567" (buffer-string)))
                           (not (string-search (encode-coding-string "e\u0301" 'utf-8)
                                               (buffer-string)))
                           ;; A shifted suffix must start immediately after
                           ;; the second changed cell on the original row.
                           (or (not (memq (nth 2 pair) '(insert delete composed)))
                               (string-search (format "\e[2;%dH" (+ 5 (or width 48)))
                                              (buffer-string)))
                           (pcase (nth 2 pair)
                             ('delete (string-match-p "\e\\[1?P" (buffer-string)))
                             ('insert (string-match-p "\e\\[1?@" (buffer-string)))
                             (_ t)))
                (error "Unexpected sparse update %S" (buffer-string))))))
      (delete-file trace))))

(defun core-tty-fill ()
  "Exercise reversed row padding, split-window borders and margin fills."
  (setq-local display-fill-column-indicator-character ?%
              display-fill-column-indicator-column 12)
  (display-fill-column-indicator-mode 1)
  (set-window-margins nil 3 3)
  (core-tty-case "אבג\tד" '(9 . 1)
                 '((73 . 0) (72 . 0) (71 . 0) (70 . 0) (65 . 0) (64 . 0)))
  (set-window-margins nil 0 0)
  (set-face-background 'margin "red")
  (split-window-right)
  (set-window-margins nil 2 3)
  (let ((trace (make-temp-file "tty-fill-")))
    (unwind-protect
        (progn
          (open-termscript trace)
          (unwind-protect
              (progn
                (core-tty-case "אבג\tד" '(9 . 1)
                               '((34 . 0) (33 . 0) (32 . 0) (31 . 0) (26 . 0) (25 . 0)))
                (core-tty-case "A界\tZ" '(9 . 1)
                               '((0 . 0) (1 . 0) (3 . 0) (8 . 0) (9 . 0)))
                (core-tty-case "אב界ג" '(5 . 1)
                               '((34 . 0) (33 . 0) (32 . 0) (30 . 0) (29 . 0))))
            (open-termscript nil))
          (with-temp-buffer
            (insert-file-contents-literally trace)
            (goto-char (point-min))
            (unless (search-forward "%" nil t)
              (error "Missing fill-column indicator in terminal output"))))
      (delete-file trace))))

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
               (unless (equal (tty-type) (getenv "TERM"))
                 (error "Unexpected terminal type %s" (tty-type)))
               (core-tty-sync)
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
               (core-tty-damage)
               (core-tty-fill)
               "ok")
           (error (error-message-string err)))))
    (with-temp-file (getenv "EMACS_TTY_OUTPUT") (insert result))
    (kill-emacs (if (equal result "ok") 0 1))))

(defun core-tty-run (source entry &optional type columns)
  "Run the same executable interactively under a PTY with a bounded wait."
  (let ((process-environment (copy-sequence process-environment))
        (process-connection-type t)
        (file (make-temp-file "tty-layout-"))
        (exe (expand-file-name invocation-name invocation-directory))
        child)
    (unwind-protect
        (progn
          (setenv "TERM" (or type "xterm-256color"))
          (setenv "LC_ALL" "en_US.UTF-8")
          (setenv "EMACS_TTY_OUTPUT" file)
          (setenv "COLUMNS" (number-to-string (or columns 80)))
          (setenv "LINES" "24")
          (setq child (start-process "layout" nil exe "-Q" "-nw" "--no-splash"
                                     "-l" source "-f" entry))
          (set-process-window-size child 24 (or columns 80))
          (let ((deadline (+ 15 (float-time))))
            (while (and (process-live-p child) (< (float-time) deadline))
              (accept-process-output nil 0.1)))
          (with-temp-buffer
            (insert-file-contents file)
            (unless (and (eq (process-status child) 'exit)
                         (zerop (process-exit-status child))
                         (equal (buffer-string) "ok"))
              (error "TTY test %s (%s): %s" (process-status child)
                     (process-exit-status child) (buffer-string))))
          (message "%s passed for %s" entry (getenv "TERM")))
      (when (and child (process-live-p child)) (delete-process child))
      (delete-file file))))

(defun core-tty-wide-child ()
  (let ((result (condition-case err
                    (progn
                      (switch-to-buffer (get-buffer-create "*tty-wide*"))
                      (unless (= (frame-width) 1200) (error "Wrong PTY width"))
                      (core-tty-damage 1100)
                      "ok")
                  (error (error-message-string err)))))
    (with-temp-file (getenv "EMACS_TTY_OUTPUT") (insert result))
    (kill-emacs (if (equal result "ok") 0 1))))

(defun core-tty-check (&optional type)
  (unless type (core-tty-run core-tty-source "core-tty-wide-child" nil 1200))
  (core-tty-run core-tty-source "core-tty-child" type))

(defun core-tty-driver-child ()
  "Check the libraries loaded by interactive startup before running this test."
  (let ((failure nil))
    (dolist (driver (delete-dups (list (car (split-string (tty-type) "-")) "xterm")))
      (let ((actual (symbol-file (intern (concat "terminal-init-" driver)) 'defun))
            (expected (expand-file-name (concat "term/" driver ".elc")
                                        (getenv "EMACS_TEST_SERVICES"))))
        (unless (and actual (file-equal-p actual expected))
          (setq failure (format "%s loaded %S, expected %s" (tty-type) actual expected)))))
    (with-temp-file (getenv "EMACS_TTY_OUTPUT") (insert (or failure "ok")))
    (kill-emacs (if failure 1 0))))

(defun core-tty-check-drivers ()
  "Exercise terminal name fallback and driver loading in separate editors."
  (dolist (driver '("xterm" "fbterm" "konsole" "rxvt" "screen" "st" "tmux"))
    (core-tty-run core-tty-source "core-tty-driver-child" (concat driver "-cf-test"))))

(defun core-tty-check-sync ()
  "Run the layout checks against the private terminfo test database."
  (dolist (type '("xterm-cf-sync" "xterm-cf-invalid" "xterm-cf-absent"))
    (core-tty-check type)))

;;; tty-layout.el ends here
