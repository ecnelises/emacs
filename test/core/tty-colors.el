;;; tty-colors.el --- Terminal palette and output tests  -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(defconst core-tty-color-source (expand-file-name load-file-name))
(load (expand-file-name "tty-layout.el" (file-name-directory load-file-name)) nil t)

(defun core-tty-color-mode (mode cells planes)
  (set-frame-parameter nil 'tty-color-mode mode)
  (redraw-frame)
  (redisplay t)
  (unless (and (= cells (display-color-cells)) (= planes (display-planes)))
    (error "%s gave %s cells, %s planes" mode (display-color-cells) (display-planes))))

(defun core-tty-color-output (mode cells planes &rest patterns)
  (let ((trace (make-temp-file "tty-color-")))
    (unwind-protect
        (progn
          (open-termscript trace)
          (unwind-protect
              (core-tty-color-mode mode cells planes)
            (open-termscript nil))
          (with-temp-buffer
            (insert-file-contents-literally trace)
            (dolist (expected patterns)
              (goto-char (point-min))
              (unless (search-forward expected nil t)
                (error "%s missing %S in %S" mode expected (buffer-string))))))
      (delete-file trace))))

(defun core-tty-color-peer ()
  (let ((first (selected-frame))
        (process-environment (copy-sequence process-environment))
        other)
    (unwind-protect
        (progn
          (setenv "COLORTERM" nil)
          (setq xterm-extra-capabilities nil xterm-mouse-mode-called t)
          (setq other (make-frame `((window-system . nil)
                                    (tty . ,(getenv "EMACS_COLOR_PEER"))
                                    (tty-type . "xterm-256color"))))
          (select-frame other)
          (core-tty-color-mode 'auto 256 8)
          (select-frame first)
          (core-tty-color-mode '8bit 256 8)
          (select-frame other)
          (tty-color-define "peer-only" 42 '(111 222 333))
          (unless (and (= 42 (tty-color-translate "peer-only" other))
                       (not (tty-color-translate "peer-only" first)))
            (error "Second palette leaked into first terminal"))
          (core-tty-color-mode '24bit 16777216 24)
          (when (tty-color-translate "peer-only")
            (error "Indexed palette leaked into true color"))
          (core-tty-color-mode 'auto 256 8)
          (unless (= 42 (tty-color-translate "peer-only"))
            (error "Lost custom color after restore"))
          (select-frame first)
          (tty-color-clear other)
          (unless (and (null (tty-color-alist other))
                       (= 1 (tty-color-translate "red" first)))
            (error "Clearing the second palette affected its peer"))
          (core-tty-color-mode 'auto 16777216 24))
      (select-frame first)
      (when (frame-live-p other) (delete-frame other t)))))

(defun core-tty-color-child ()
  (let ((result
         (condition-case err
             (progn
               (switch-to-buffer (get-buffer-create "*color*"))
               (insert (propertize "SAMPLE" 'face '(:foreground "#123456" :background "#abcdef")))
               (core-tty-color-output 'auto 16777216 24 "\e[38;2;18;52;86m\e[48;2;171;205;239mSAMPLE")
               (core-tty-color-peer)
               (core-tty-color-output 'ansi8 8 3 "\e[34m\e[46mSAMPLE")
               (core-tty-color-output '8bit 256 8 "\e[38;5;23m\e[48;5;153mSAMPLE")
               (core-tty-color-output 'never 0 1 "SAMPLE")
               (core-tty-color-output 'auto 16777216 24 "\e[38;2;18;52;86m\e[48;2;171;205;239mSAMPLE")
               "ok")
           (error (error-message-string err)))))
    (with-temp-file (getenv "EMACS_TTY_OUTPUT") (insert result))
    (kill-emacs (if (equal result "ok") 0 1))))

(defun core-tty-rgb-child ()
  (let ((result
         (condition-case err
             (progn
               (switch-to-buffer (get-buffer-create "*rgb*"))
               (let (patterns)
                 (dotimes (i 8)
                   (let ((j (- 7 i)))
                     (insert (propertize (format "D%d" i) 'face
                                         (list :foreground (format "#%06x" i)
                                               :background (format "#%06x" j))))
                     (push (format "\e[38;2;0;0;%dm\e[48;2;0;0;%dmD%d" i j i)
                           patterns)))
                 (insert (propertize "EDGE" 'face
                                     '(:foreground "#000008" :background "#000001")))
                 (apply #'core-tty-color-output 'auto 16777216 24 patterns))
               (core-tty-color-output '8bit 256 8 "\e[38;5;0m")
               (core-tty-color-output 'auto 16777216 24
                                      "\e[38:2::0:0:8m\e[48;2;0;0;1mEDGE")
               "ok")
           (error (error-message-string err)))))
    (with-temp-file (getenv "EMACS_TTY_OUTPUT") (insert result))
    (kill-emacs (if (equal result "ok") 0 1))))

(defun core-tty-rgb-check ()
  (let ((process-environment (copy-sequence process-environment)))
    (setenv "COLORTERM" nil)
    (core-tty-run core-tty-color-source "core-tty-rgb-child" "xterm-cf-rgb")))

(defun core-tty-color-check ()
  ;; The parent drains both terminals while the editor writes to them.
  (let ((process-environment (copy-sequence process-environment))
        (host (make-process :name "color-peer" :command '("sleep" "40")
                            :connection-type 'pty :noquery t)))
    (unwind-protect
        (progn
          (unless (process-tty-name host) (error "No second PTY"))
          (set-process-window-size host 24 80)
          (setenv "EMACS_COLOR_PEER" (process-tty-name host))
          (setenv "COLORTERM" "24bit")
          (core-tty-run core-tty-color-source "core-tty-color-child"))
      (delete-process host))))

;;; tty-colors.el ends here
