;;; tty-damage-benchmark.el --- Measure terminal row updates -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(defconst core-tty-damage-source (expand-file-name load-file-name))
(load (expand-file-name "tty-layout.el" (file-name-directory load-file-name)) nil t)

(defun core-tty-damage-edit (kind from to)
  (subst-char-in-region 1 (point-max) from to t)
  (when (memq kind '(resize shift))
    (save-excursion
      (goto-char 1)
      (dotimes (_ 18)
        (end-of-line)
        (when (eq kind 'shift) (backward-char 16))
        (if (= to ?y) (insert "y") (delete-char -1))
        (forward-line 1)))))

(defun core-tty-damage-step (kind from to)
  (core-tty-damage-edit kind from to)
  (redisplay t))

(defun core-tty-damage-phases (kind)
  "Measure editing and redisplay separately for 100 frames."
  (garbage-collect)
  (let ((edit 0.0) (paint 0.0))
    (dotimes (i 100)
      (let ((start (current-time)))
        (if (zerop (% i 2))
            (core-tty-damage-edit kind ?x ?y)
          (core-tty-damage-edit kind ?y ?x))
        (let ((middle (current-time)))
          (redisplay t)
          (setq edit (+ edit (float-time (time-subtract middle start)))
                paint (+ paint (float-time (time-since middle)))))))
    (format "edit %.3f ms redisplay %.3f ms" (* 1000 edit) (* 1000 paint))))

(defun core-tty-damage-sample (kind)
  (erase-buffer)
  (let ((middle (pcase kind
                  ('composed (apply #'concat (make-list 68 (compose-string "e\u0301"))))
                  ('wide-composed (apply #'concat (make-list 34 (compose-string "界\u0301"))))
                  ('shift (make-string 52 ?a))
                  ('wide (make-string 34 ?界))
                  ('dense (make-string 68 ?x))
                  (_ (make-string 68 ?a)))))
    (dotimes (_ 18)
      (insert "x" middle (pcase kind
                           ('single "z\n")
                           ('shift "x0123456789abcdef\n")
                           (_ "x\n")))))
  (goto-char 1)
  (redraw-frame)
  (redisplay t)
  (let ((trace (make-temp-file "row-damage-")) bytes samples)
    (unwind-protect
        (progn
          (open-termscript trace)
          (unwind-protect
              (dotimes (_ 10)
                (core-tty-damage-step kind ?x ?y)
                (core-tty-damage-step kind ?y ?x))
            (open-termscript nil))
          (setq bytes (file-attribute-size (file-attributes trace)))
          (dotimes (_ 5)
            (garbage-collect)
            (let ((start (current-time)))
              (dotimes (_ 50)
                (core-tty-damage-step kind ?x ?y)
                (core-tty-damage-step kind ?y ?x))
              (push (* 1000 (float-time (time-since start))) samples)))
          (format "%s %d bytes/20 frames %.3f ms/100 frames, %s\n"
                  kind bytes (nth 2 (sort samples #'<))
                  (core-tty-damage-phases kind)))
      (delete-file trace))))

(defun core-tty-damage-child ()
  (let ((result
         (condition-case err
             (progn
               (switch-to-buffer (get-buffer-create "*tty-damage*"))
               (setq-local mode-line-format nil)
               (let ((report (mapconcat #'core-tty-damage-sample
                                           '(shift composed wide-composed resize sparse wide dense single) "")))
                 (with-temp-file (getenv "EMACS_TTY_REPORT") (insert report)))
               "ok")
           (error (error-message-string err)))))
    (with-temp-file (getenv "EMACS_TTY_OUTPUT") (insert result))
    (kill-emacs (if (equal result "ok") 0 1))))

(defun core-tty-damage-benchmark ()
  (let ((process-environment (copy-sequence process-environment))
        (report (make-temp-file "tty-damage-")))
    (unwind-protect
        (progn
          (setenv "EMACS_TTY_REPORT" report)
          (core-tty-run core-tty-damage-source "core-tty-damage-child")
          (with-temp-buffer
            (insert-file-contents report)
            (princ (buffer-string))))
      (delete-file report))))
