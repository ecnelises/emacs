;;; file-save-tests.el --- Asynchronous save transactions -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'ert-x)
(require 'cf-emacs-refactoring)

(defmacro core-with-save-file (&rest body)
  (declare (indent 0))
  `(ert-with-temp-directory dir
     (let* ((path (expand-file-name "用户 文本.txt" dir))
            (make-backup-files nil)
            (create-lockfiles nil)
            (require-final-newline nil)
            (buffer (progn
                      (write-region "old\n" nil path nil 'silent)
                      (find-file-noselect path))))
       (unwind-protect
           (with-current-buffer buffer
             (setq buffer-file-coding-system 'utf-8-unix)
             ,@body)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer (set-buffer-modified-p nil))
           (kill-buffer buffer)))
       (should-not (directory-files dir nil "\\`\\.cf-save-")))))

(defun core-saved-bytes (path)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally path)
    (buffer-string)))

(defun core-save-result (&optional during)
  (let* (answers
         (p (cf-emacs-save-buffer-async (lambda (result) (push result answers)))))
    (unwind-protect
        (progn
          (should-not answers)
          (when during (funcall during p))
          (with-timeout (8 (ert-fail "Save timed out"))
            (while (not answers) (accept-process-output p 0.05)))
          (should (= 1 (length answers)))
          (car answers))
      (when (process-live-p p) (delete-process p)))))

(ert-deftest core-save-async-roundtrip ()
  (should (cf-emacs-capability-p 'async-file-save))
  (core-with-save-file
    (set-file-modes path #o750)
    (revert-buffer t t)
    (let ((original buffer-file-number)
          (text "\ufeff中😀\r\n\0")
          (make-backup-files t)
          (backup-inhibited nil)
          (backup-directory-alist nil)
          (version-control 'never)
          events)
      (insert text)
      (narrow-to-region 2 4)
      (let ((before-save-hook (list (lambda ()
                                      (push 'before events)
                                      (should-not (buffer-narrowed-p))
                                      (goto-char (point-max))
                                      (insert "!"))))
            (after-save-hook (list (lambda ()
                                     (should-not (buffer-modified-p))
                                     (push 'after events)))))
        (should (eq t (core-save-result))))
      (should (equal events '(after before)))
      (should (buffer-narrowed-p))
      (widen)
      (should (equal (core-saved-bytes (concat path "~")) "old\n"))
      (should (equal (core-saved-bytes path)
                     (encode-coding-string (concat text "old\n!") 'utf-8-unix)))
      (should (= #o750 (file-modes path)))
      (should-not (equal original buffer-file-number))
      (should (equal (file-attribute-file-identifier (file-attributes path))
                     buffer-file-number))
      (should-not (buffer-modified-p))
      (should (verify-visited-file-modtime buffer))
      (erase-buffer)
      (should (eq t (core-save-result)))
      (should (equal "" (core-saved-bytes path)))
      (should-not cf-emacs--saving))))

(ert-deftest core-save-async-event-loop ()
  (core-with-save-file
    (let ((text (make-string 1200000 ?中)) fired)
      (insert text)
      (should (eq t (core-save-result
                     (lambda (p)
                       (should-error (cf-emacs-save-buffer-async) :type 'user-error)
                       (run-at-time 0 nil (lambda () (setq fired (process-live-p p))))
                       (garbage-collect)))))
      (should fired)
      (should (equal (core-saved-bytes path)
                     (encode-coding-string (concat text "old\n") 'utf-8-unix))))))

(ert-deftest core-save-async-abort ()
  (dolist (action '(edit cancel rename kill readonly coding))
    (core-with-save-file
      (insert (make-string 400000 ?x))
      (let ((result
             (core-save-result
              (lambda (p)
                (pcase action
                  ('edit (insert "keep"))
                  ('cancel (delete-process p))
                  ('rename (setq buffer-file-name (concat path ".other")))
                  ('kill (set-buffer-modified-p nil) (kill-buffer buffer))
                  ('readonly (setq buffer-read-only t))
                  ('coding (setq buffer-file-coding-system 'utf-8-dos)))))))
        (should (consp result))
        (should (equal (core-saved-bytes path) "old\n"))
        (when (buffer-live-p buffer)
          (should (buffer-modified-p))
          (should-not cf-emacs--saving)
          (when (eq action 'edit)
            (should (equal "keep" (buffer-substring (- (point) 4) (point))))))))))

(ert-deftest core-save-async-conflict ()
  (dolist (action '(replace rewrite stage))
    (core-with-save-file
      (insert "new")
      (let* ((time (visited-file-modtime))
             (result
              (core-save-result
               (lambda (p)
                 (let ((sentinel (process-sentinel p)))
                   (set-process-sentinel
                    p (lambda (process event)
                        (pcase action
                          ('replace
                           (let ((other (expand-file-name "other" dir)))
                             (write-region "ext\n" nil other nil 'silent)
                             (set-file-times other time)
                             (rename-file other path t)))
                          ('rewrite
                           (write-region "ext\n" nil path nil 'silent)
                           (set-file-times path time))
                          ('stage
                           (write-region "badold\n" nil
                                         (expand-file-name "data" (nth 2 (process-command p)))
                                         nil 'silent)))
                        (funcall sentinel process event))))))))
        (should (consp result))
        (should (equal (core-saved-bytes path) (if (eq action 'stage) "old\n" "ext\n")))
        (should (buffer-modified-p))
        (should (equal (buffer-string) "newold\n"))))))

(ert-deftest core-save-async-version-history ()
  (core-with-save-file
    (let ((mtime (visited-file-modtime)))
      (insert "draft")
      (write-region "ext\n" nil path nil 'silent)
      (set-file-times path mtime)
      (should-error (cf-emacs-save-buffer-async) :type 'user-error)
      (should (equal "ext\n" (core-saved-bytes path)))
      (revert-buffer t t)
      (goto-char (point-min))
      (insert "sync ")
      (save-buffer)
      (goto-char (point-min))
      (insert "async ")
      (should (eq t (core-save-result)))
      (should (equal "async sync ext\n" (core-saved-bytes path)))
      (goto-char (point-min))
      (insert "sync ")
      (save-buffer)
      (should-not (buffer-modified-p))
      (should (equal "sync async sync ext\n" (core-saved-bytes path))))))

(ert-deftest core-save-async-visit ()
  (core-with-save-file
    (kill-buffer buffer)
    (let* (opened
           (p (cf-emacs-find-file-async path (lambda (r) (setq opened r)))))
      (with-timeout (8 (ert-fail "Visit timed out"))
        (while (not opened) (accept-process-output p 0.05)))
      (should (bufferp opened))
      (setq buffer opened)
      (with-current-buffer buffer
        (goto-char (point-max))
        (insert "new")
        (let ((require-final-newline t)
              (after-save-hook (list (lambda () (insert "post-save")))))
          (should (eq t (core-save-result))))
        (should (buffer-modified-p))
        (should (equal (core-saved-bytes path) "old\nnew\n"))
        (should (string-match-p "post-save" (buffer-string)))))))

(ert-deftest core-save-async-guards ()
  (core-with-save-file
    (should-error (cf-emacs-save-buffer-async) :type 'user-error)
    (insert "new")
    (let ((write-contents-functions '(ignore)))
      (should-error (cf-emacs-save-buffer-async) :type 'user-error))
    (let ((before-save-hook (list (lambda () (error "Stop save")))))
      (should-error (cf-emacs-save-buffer-async)))
    (should-not cf-emacs--saving)
    (add-name-to-file path (expand-file-name "alias" dir))
    (should-error (cf-emacs-save-buffer-async) :type 'user-error)
    (should (equal (core-saved-bytes path) "old\n"))))

;;; file-save-tests.el ends here
