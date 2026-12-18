;;; tty-keyboard.el --- Kitty protocol over a PTY  -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(defconst core-keyboard-source (expand-file-name load-file-name))

(defun core-keyboard-expect (expected)
  (let ((event (read-event nil nil 2)))
    (unless (equal event expected)
      (error "Expected %S, received %S" expected event))))

(defun core-keyboard-expand (n)
  (when (> n 0)
    (pcase (char-after)
      (?x (insert (make-string 32 ?𠀀)))
      (?z (delete-char 1)))
    (internal--buffer-snapshot))
  (buffer-size))

(defun core-keyboard-child ()
  (let ((result
         (condition-case err
             (progn
               (when (tty-kitty-keyboard-mode 'status)
                 (error "Unexpected initial mode"))
               (tty-kitty-keyboard-mode 1)
               (tty-kitty-keyboard-mode 1)
               (unless (tty-kitty-keyboard-mode 'status)
                 (error "Not enabled"))
               (mapc #'core-keyboard-expect
                     '(tab ?\C-i ?\C-\; ?\s-a ?\M-b C-tab escape return
                       backspace s-left kp-1 ?\C-x ?\C-f))
               (dolist (key '("C-S-;" "C-S-g" "s-界" "H-x"))
                 (core-keyboard-expect (aref (kbd key) 0)))
               ;; Bracketed paste must deliver raw bytes to xterm.el.
               (mapc #'core-keyboard-expect "\e[200~\t\e[105;5u\e[201~")
               (core-keyboard-expect ?\s-z)
               (let ((overriding-local-map (make-sparse-keymap)))
                 (define-key overriding-local-map [tab] #'ignore)
                 (define-key overriding-local-map "\C-i" #'forward-char)
                 (dolist (expected '([tab] [9]))
                   (let ((keys (read-key-sequence-vector nil)))
                     (unless (equal keys expected)
                       (error "Wrong binding for %S: %S" expected keys)))))
               (suspend-tty)
               (resume-tty)
               (send-string-to-terminal "WAIT-RESUME")
               (core-keyboard-expect ?\s-b)
               (send-string-to-terminal "WAIT-QUIT")
               (condition-case nil
                   (let ((deadline (+ (float-time) 3)))
                     (while (< (float-time) deadline)
                       (input-pending-p))
                     (error "Encoded C-g did not interrupt Lisp"))
                 (quit nil))
               (tty-kitty-keyboard-mode -1)
               (tty-kitty-keyboard-mode -1)
               (mapc #'core-keyboard-expect "\t\e[105;5u")
               ;; One decoded byte can produce more events than fit in
               ;; the keyboard reader's fixed input array.
               (define-coding-system 'core-keyboard-hook "Expand input."
                 :coding-type 'utf-8 :mnemonic ?U :charset-list '(unicode)
                 :post-read-conversion 'core-keyboard-expand)
               (set-keyboard-coding-system-internal 'core-keyboard-hook-unix)
               (send-string-to-terminal "WAIT-EXPAND")
               (dotimes (i 33)
                 (let ((event (read-char nil t 2)))
                   (unless (eq event (if (= i 32) ?x ?𠀀))
                     (error "Expanded event %d was %S" i event))))
               (send-string-to-terminal "WAIT-SPLIT")
               (let ((event (read-char nil t 2)))
                 (unless (eq event ?界)
                   (error "Expected 界 after filtered z, got %S" event)))
               (load (expand-file-name "editing-defaults.el"
                                       (file-name-directory core-keyboard-source)))
               (let ((result (ert-run-test (ert-get-test 'core-interactive-defaults))))
                 (unless (ert-test-passed-p result)
                   (error "Interactive defaults failed %S"
                          (ert-test-result-with-condition-condition result))))
               ;; Leave enabled to exercise terminal reset on exit.
               (tty-kitty-keyboard-mode 1)
               "ok")
           (error (error-message-string err))
           (quit "Unexpected quit"))))
    (with-temp-file (getenv "EMACS_TTY_OUTPUT") (insert result))
    (kill-emacs (if (equal result "ok") 0 1))))

(defun core-keyboard-check ()
  (let ((process-environment (copy-sequence process-environment))
        (process-connection-type t)
        (file (make-temp-file "tty-keyboard-"))
        (exe (expand-file-name invocation-name invocation-directory))
        (buf (generate-new-buffer " *tty-keyboard*"))
        child)
    (unwind-protect
        (progn
          (setenv "TERM" "xterm-256color")
          (setenv "LC_ALL" "en_US.UTF-8")
          (setenv "EMACS_TTY_OUTPUT" file)
          (setq child (start-process "keyboard" buf exe "-Q" "-nw" "--no-splash"
                                     "-l" core-keyboard-source "-f" "core-keyboard-child"))
          (set-process-coding-system child nil 'no-conversion)
          (set-process-window-size child 24 80)
          (with-current-buffer buf
            (let ((deadline (+ 20 (float-time))) (pos 1)
                  (steps '(("\e[>1u" "\t\e[10" "5;5u\e[59;5u\e[97;9u\e[98;3u\e[9;5u\e[27u\r\177"
                            "\e[1;9D\e[57400u\e[120;5u\e[102;5u"
                            "\e[59;6u\e[103;6u\e[30028;9u\e[120;17u\e[20" "0~\t\e[105;5u\e[201" "~\e[122;9u\t\e[105;5u")
                           ("WAIT-RESUME" "\e[98;9u")
                           ("WAIT-QUIT" "\e[103;5u")
                           ("\e[<u" "\t\e[105;5u")
                           ("WAIT-EXPAND" "x")
                           ("WAIT-SPLIT" "z" "\xe7" "\x95\x8c"))))
              (while (and (process-live-p child) (< (float-time) deadline))
                (accept-process-output child 0.05)
                (goto-char pos)
                (when (and steps (search-forward (caar steps) nil t))
                  (setq pos (point))
                  (dolist (part (cdr (pop steps)))
                    (process-send-string child part)
                    (accept-process-output child 0.03)))))
            (with-temp-buffer
              (insert-file-contents file)
              (unless (and (eq (process-status child) 'exit)
                           (zerop (process-exit-status child))
                           (equal (buffer-string) "ok"))
                (error "TTY keyboard %s: %s" (process-status child) (buffer-string))))
            (dolist (seq '("\e[>1u" "\e[<u"))
              (unless (= 3 (how-many (regexp-quote seq) (point-min) (point-max)))
                (error "Unexpected push/pop count for %S" seq))))
          (message "TTY keyboard passed"))
      (when (and child (process-live-p child)) (delete-process child))
      (kill-buffer buf)
      (delete-file file))))

;;; tty-keyboard.el ends here
