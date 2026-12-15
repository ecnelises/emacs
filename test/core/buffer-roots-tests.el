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

(ert-deftest core-buffer-swap-tick ()
  (with-temp-buffer
    (insert "abc")
    (let ((first (current-buffer)))
      (with-temp-buffer
        ;; Splitting the insert used to make this buffer's old tick
        ;; equal to the incoming tick plus one.
        (insert "x")
        (insert "yz")
        (dotimes (_ 3)
          (let ((before (max (buffer-modified-tick first)
                             (buffer-modified-tick))))
            (buffer-swap-text first)
            (dolist (buf (list first (current-buffer)))
              (should (> (buffer-chars-modified-tick buf) before))
              (should (= (buffer-modified-tick buf)
                         (buffer-chars-modified-tick buf)))))
          (put-text-property 1 2 'test (buffer-modified-tick)))))))

(ert-deftest core-buffer-multibyte-version-and-undo ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "abc")
    (let ((tick (buffer-chars-modified-tick))
          (history buffer-undo-list))
      (save-restriction
        (narrow-to-region 1 3)
        (should-error (set-buffer-multibyte nil))
        (should (eq history buffer-undo-list))
        (should (= tick (buffer-chars-modified-tick))))
      (set-buffer-multibyte t)
      (should (= tick (buffer-chars-modified-tick)))
      (set-buffer-modified-p nil)
      (undo-boundary)
      (set-buffer-multibyte nil)
      (should-not (buffer-modified-p))
      (should (> (buffer-chars-modified-tick) tick))
      (setq tick (buffer-chars-modified-tick))
      (undo-boundary)
      (undo-only 1)
      (should enable-multibyte-characters)
      (should (> (buffer-chars-modified-tick) tick))
      (should-not (buffer-modified-p))
      (should (equal (buffer-string) "abc")))))
