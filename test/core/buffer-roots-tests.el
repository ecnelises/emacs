;;; buffer-roots-tests.el --- Buffer root lifetimes -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)

(ert-deftest core-kill-buffer-query-reentry ()
  (let ((target (generate-new-buffer " *recursive kill*"))
        (original (current-buffer))
        (calls 0))
    (unwind-protect
        (progn
          (with-current-buffer target
            (add-hook 'kill-buffer-query-functions
                      (lambda ()
                        (let ((kill-buffer-query-functions nil))
                          (garbage-collect)
                          (kill-buffer target)))
                      nil t)
            (add-hook 'kill-buffer-hook (lambda () (setq calls (1+ calls))) nil t))
          (should (kill-buffer target))
          (should (= calls 1))
          (should-not (buffer-live-p target))
          (should (eq original (current-buffer))))
      (when (buffer-live-p target)
        (with-current-buffer target
          (setq-local kill-buffer-query-functions nil))
        (kill-buffer target)))))

(ert-deftest core-kill-buffer-indirect-unwind ()
  (let* ((base (generate-new-buffer " *root base*"))
         (child (make-indirect-buffer base (generate-new-buffer-name " *root child*")))
         (answer 'throw))
    (unwind-protect
        (progn
          (with-current-buffer child
            (add-hook 'kill-buffer-query-functions
                      (lambda ()
                        (garbage-collect)
                        (if (eq answer 'throw) (throw 'exit 'caught) answer))
                      nil t))
          (should (eq 'caught (catch 'exit (kill-buffer base))))
          (garbage-collect)
          (setq answer nil)
          (should-error (kill-buffer base))
          (should (buffer-live-p base))
          (should (buffer-live-p child))
          (setq answer t)
          (should (kill-buffer base))
          (garbage-collect)
          (should-not (buffer-live-p child))
          (should-not (buffer-live-p base)))
      (setq answer t)
      (when (buffer-live-p base) (kill-buffer base)))))
