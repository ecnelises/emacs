;;; file-async-tests.el --- Local file worker integration -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'cf-emacs-refactoring)

(defmacro core-with-read-file (bytes &rest body)
  (declare (indent 1))
  `(let ((path (make-temp-file "cf 中 文-" nil ".txt")))
     (unwind-protect
         (progn
           (let ((coding-system-for-write 'no-conversion))
             (write-region ,bytes nil path nil 'silent))
           (with-temp-buffer
             (buffer-enable-undo)
             ,@body))
       (delete-file path))))

(defun core-read-result (path &optional during)
  "Launch a read, run DURING before yielding, and check single delivery."
  (let* (answers
         (process (cf-emacs-insert-file-async path (lambda (r) (push r answers)))))
    (unwind-protect
        (progn
          (should-not answers)
          (when during (funcall during process))
          (with-timeout (8 (ert-fail "File read timed out"))
            (while (not answers) (accept-process-output process 0.05)))
          (should (= 1 (length answers)))
          (should-not (process-live-p process))
          (car answers))
      (when (process-live-p process) (delete-process process)))))

(ert-deftest core-file-async-insert ()
  (should (cf-emacs-capability-p 'async-file-insert))
  (let ((text (concat "\ufeff" (make-string 65532 ?a) "😀中\0\r\n\r\ne\u0301")))
    (core-with-read-file (encode-coding-string text 'utf-8-unix)
      (insert "<ab>")
      (narrow-to-region 2 4)
      (goto-char 3)
      (should (= (length text)
                 (core-read-result path (lambda (_)
                                          (goto-char (point-min))
                                          (garbage-collect)))))
      (should (= (point) (point-min)))
      (widen)
      (should (equal (buffer-string) (concat "<a" text "b>")))
      (undo-only 1)
      (should (equal (buffer-string) "<ab>")))))

(ert-deftest core-file-async-empty ()
  (core-with-read-file ""
    (insert "same")
    (let ((tick (buffer-chars-modified-tick)))
      (should (equal 0 (core-read-result path)))
      (should (= tick (buffer-chars-modified-tick))))))

(ert-deftest core-file-async-errors ()
  (dolist (bad (list (unibyte-string #xc0 #x80) (unibyte-string #xed #xa0 #x80)
                     (concat (make-string 65535 ?x) (unibyte-string #xf0 #x90))))
    (core-with-read-file bad
      (insert "same")
      (should (string-match-p "invalid UTF-8" (error-message-string (core-read-result path))))
      (should (equal "same" (buffer-string)))))
  (core-with-read-file "x"
    (should-error (cf-emacs-insert-file-async (concat path ".gz")) :type 'user-error)
    (should (string-match-p "regular file" (error-message-string
                                            (core-read-result temporary-file-directory))))
    (delete-file path)
    (should (string-match-p "Cannot open" (error-message-string (core-read-result path))))
    (should (zerop (buffer-size)))))

(ert-deftest core-file-async-stale ()
  (dolist (action '(edit narrow rename readonly kill))
    (core-with-read-file "incoming"
      (insert "original")
      (let ((answer (core-read-result
                     path (lambda (_)
                            (pcase action
                              ('edit (insert "!"))
                              ('narrow (narrow-to-region 1 4))
                              ('rename (setq buffer-file-name (concat path ".other")))
                              ('readonly (setq buffer-read-only t))
                              ('kill (kill-buffer (current-buffer))))))))
        (should (consp answer))
        (unless (eq action 'kill)
          (widen)
          (should (equal (buffer-string) (if (eq action 'edit) "original!" "original"))))))))

(ert-deftest core-file-async-protection ()
  (core-with-read-file "incoming"
    (let ((buffer-read-only t))
      (should-error (cf-emacs-insert-file-async path) :type 'buffer-read-only))
    (buffer-disable-undo)
    (should-error (cf-emacs-insert-file-async path) :type 'user-error)))

(ert-deftest core-file-async-rollback ()
  (core-with-read-file "incoming"
    (insert "keep")
    (add-hook 'after-change-functions (lambda (&rest _) (error "Reject edit")) nil t)
    (should (string-match-p "Reject edit" (error-message-string (core-read-result path))))
    (should (equal "keep" (buffer-string)))))

(ert-deftest core-file-async-cancel ()
  (core-with-read-file (make-string 4000000 ?x)
    (insert "keep")
    (let ((answer (core-read-result path #'delete-process)))
      (should (string-match-p "cancelled" (error-message-string answer)))
      (should (equal (buffer-string) "keep")))))

(ert-deftest core-file-async-replaced ()
  ;; The unread pipe holds the worker before its final identity check.
  (core-with-read-file (make-string 4000000 ?x)
    (let* (replaced
           (answer
            (core-read-result
             path (lambda (proc)
                    (let ((filter (process-filter proc)))
                      (set-process-filter
                       proc (lambda (p chunk)
                              (unless replaced
                                (setq replaced t)
                                (let ((other (make-temp-file "cf-other-" nil nil "other")))
                                  (rename-file other path t)))
                              (funcall filter p chunk))))))))
      (should replaced)
      (should (string-match-p "changed while reading" (error-message-string answer)))
      (should (zerop (buffer-size))))))

(ert-deftest core-file-async-event-loop ()
  (core-with-read-file (make-string 4000000 ?x)
    (let* (fired
           (answer (core-read-result
                    path (lambda (p)
                           (run-at-time 0 nil
                                        (lambda () (setq fired (process-live-p p))))))))
      (should fired)
      (should (equal 4000000 answer))
      (should (= 4000000 (buffer-size))))))

;;; file-async-tests.el ends here
