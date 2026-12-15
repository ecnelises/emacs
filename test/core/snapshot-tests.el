;;; snapshot-tests.el --- Native snapshots and stdin delivery -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'cf-emacs-refactoring)

(ert-deftest core-snapshot-gap ()
  (should (fboundp 'internal--buffer-snapshot-text))
  (with-temp-buffer
    (let ((text "abc\0\r\n\ufeff中😺e\u0301\U0010ffff"))
      (insert "X" (propertize text 'face 'bold) "Y")
      (dotimes (i (+ 3 (length text)))
        ;; Move the gap both within and outside the accessible span.
        (goto-char (1+ i))
        (insert "x")
        (delete-char -1)
        (save-restriction
          (narrow-to-region 2 (1- (point-max)))
          (let ((copy (internal--buffer-snapshot-text)))
            (should (equal copy text))
            (should-not (text-properties-at 0 copy))))))
    (erase-buffer)
    (should (equal (internal--buffer-snapshot-text) ""))
    (dolist (c '(#xd800 #xdfff #x110000 #x3fff80))
      (insert-char c)
      (should-not (internal--buffer-snapshot-text))
      (should-error (cf-emacs-buffer-snapshot) :type 'user-error)
      (erase-buffer))
    (set-buffer-multibyte nil)
    (should-not (internal--buffer-snapshot-text))))

(defun core-snapshot-child (&rest command)
  (make-process :name "snapshot-test" :command command
                :buffer (current-buffer) :coding 'no-conversion
                :connection-type 'pipe :noquery t :sentinel #'ignore))

(defun core-snapshot-wait (proc)
  (let ((deadline (+ (float-time) 5)))
    (while (and (process-live-p proc) (< (float-time) deadline))
      (accept-process-output proc 0.05 nil t))
    (should (eq (process-status proc) 'exit))
    (should (zerop (process-exit-status proc)))))

(ert-deftest core-snapshot-pipe ()
  (skip-unless (cf-emacs-capability-p 'async-snapshot-input))
  (dolist (text (list "" (copy-sequence "a\0\ufeff\r\n") (make-string 300000 ?😀)))
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (let ((proc (core-snapshot-child "cat"))
            (bytes (encode-coding-string text 'utf-8-unix)))
        (unwind-protect
            (progn
              (internal--process-send-snapshot proc text)
              (should-not (internal--process-snapshot-sent-p proc))
              (should-error (process-send-string proc "extra"))
              (should-error (process-send-eof proc))
              (should-error (internal--process-send-snapshot proc text))
              (when (string-prefix-p "a" text) (aset text 0 ?Z))
              (garbage-collect)
              (core-snapshot-wait proc)
              (should (internal--process-snapshot-sent-p proc))
              (should (equal (buffer-string) bytes)))
          (delete-process proc))))))

(ert-deftest core-snapshot-pipe-cancel ()
  (skip-unless (cf-emacs-capability-p 'async-snapshot-input))
  (with-temp-buffer
    (let ((text (make-string 200000 ?中)))
      (dotimes (_ 8)
        (let ((proc (core-snapshot-child "cat")))
          (internal--process-send-snapshot proc text)
          (delete-process proc)
          (should-not (internal--process-snapshot-sent-p proc)))
        ;; The next process may reuse both descriptors.
        (let ((proc (core-snapshot-child "cat")))
          (unwind-protect
              (progn
                (erase-buffer)
                (process-send-string proc "ok")
                (process-send-eof proc)
                (core-snapshot-wait proc)
                (should (equal (buffer-string) "ok")))
            (delete-process proc)))))))

(ert-deftest core-snapshot-pipe-broken ()
  (skip-unless (cf-emacs-capability-p 'async-snapshot-input))
  (with-temp-buffer
    ;; Leave stdout open after closing stdin.  Batch mode must survive
    ;; the resulting broken pipe without treating the reply as valid.
    (let ((proc (core-snapshot-child "sh" "-c" "exec 0<&-; echo ready; sleep 0.1")))
      (unwind-protect
          (progn
            (accept-process-output proc 1)
            (should (equal (buffer-string) "ready\n"))
            (internal--process-send-snapshot proc (make-string 100000 ?x))
            (core-snapshot-wait proc)
            (should-not (internal--process-snapshot-sent-p proc)))
        (delete-process proc)))))

(ert-deftest core-snapshot-edit-plan ()
  (should (fboundp 'internal--snapshot-prepare-edits))
  (let ((edits [[0 1 "中"] [1 1 "🙂"] [1 1 "x"] [1 3 ""] [4 4 "!"]]))
    (should (equal (internal--snapshot-prepare-edits edits 4)
                   (cf-emacs--prepare-edits-fallback edits 4)))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "<abcd>")
      (narrow-to-region 2 6)
      (should (= 5 (cf-emacs-apply-edits (cf-emacs-buffer-snapshot) edits)))
      (should (equal (buffer-string) "中🙂xd!"))
      (widen)
      (should (equal (buffer-string) "<中🙂xd!>"))
      (undo-only 1)
      (should (equal (buffer-string) "<abcd>")))))

(ert-deftest core-snapshot-single-notification ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "abcd")
    (let* (calls
           (before-change-functions
            (list (lambda (a b) (garbage-collect) (push (list a b) calls))))
           (after-change-functions
            (list (lambda (a b n)
                    (garbage-collect)
                    (put-text-property a b 'face 'italic)
                    (push (list a b n) calls)))))
      (cf-emacs-apply-edits (cf-emacs-buffer-snapshot) [[0 1 "X"] [2 4 "😀"]])
      (should (equal (reverse calls) '((3 5) (3 4 2) (1 2) (1 2 1))))
      (should (equal (buffer-string) "Xb😀"))
      (should (eq (get-text-property 3 'face) 'italic)))))

(ert-deftest core-snapshot-hook-rollback ()
  (dolist (hook '(before-change-functions after-change-functions))
    (dolist (action '(insert rewrite narrow error))
      (with-temp-buffer
        (buffer-enable-undo)
        (insert "<abcd>")
        (set-buffer-modified-p nil)
        (narrow-to-region 2 6)
        (let ((calls 0))
          (add-hook hook
                    (lambda (&rest _)
                      ;; Let the first edit complete before interfering.
                      (when (= 2 (cl-incf calls))
                        (pcase action
                          ('insert (goto-char (point-min)) (insert "!"))
                          ('rewrite (subst-char-in-region 3 4 ?b ?!))
                          ('narrow (narrow-to-region 3 4))
                          ('error (error "Interrupted")))))
                    nil t)
          (ert-info ((format "Hook %S action %S" hook action))
            (should-error (cf-emacs-apply-edits (cf-emacs-buffer-snapshot)
                                               [[0 1 "X"] [3 4 "YY"]])))
          (should (= calls 2))
          (should (equal (buffer-string) "abcd"))
          (should-not (buffer-modified-p))
          (widen)
          (should (equal (buffer-string) "<abcd>")))))))
