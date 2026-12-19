;;; chez-worker-tests.el --- Resident Chez integration -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'cf-emacs-chez)

(defconst cf-worker-test-example
  (expand-file-name "../../tools/chez/editor.ss" (file-name-directory load-file-name)))
(defconst cf-worker-test-fixture
  (expand-file-name "chez-worker.ss" (file-name-directory load-file-name)))

(defmacro cf-worker-test-wait (condition)
  `(with-timeout (5 (ert-fail "Chez worker timed out"))
     (while (not ,condition) (accept-process-output nil 0.01))))

(defun cf-worker-test-start (script)
  (let* (results
         (proc (cf-emacs-chez-start script
                                    (lambda (p value) (push (cons p value) results)))))
    (unwind-protect
        (progn
          (cf-worker-test-wait results)
          (should (= 1 (length results)))
          (should (eq proc (caar results)))
          (should (vectorp (cdar results)))
          (should (equal (cdar results) (cf-emacs-chez-commands proc)))
          (prog1 proc (setq proc nil)))
      (when (and proc (process-live-p proc)) (cf-emacs-chez-stop proc)))))

(defmacro cf-worker-test-with (process script &rest body)
  (declare (indent 2))
  `(let ((,process (cf-worker-test-start ,script)))
     (unwind-protect (progn ,@body)
       (when (process-live-p ,process) (cf-emacs-chez-stop ,process)))))

(defun cf-worker-test-call (proc name &optional buffers grants during)
  (let (results)
    (should (eq proc (cf-emacs-chez-call proc name buffers
                                        (lambda (value) (push value results)) grants)))
    (when during (funcall during))
    (cf-worker-test-wait results)
    (should (= 1 (length results)))
    (car results)))

(defun cf-worker-test-preview (reply)
  (let ((review (aref reply 0)))
    (unwind-protect
        (with-current-buffer review
          (cf-emacs-snapshot-text (cf-emacs-review-snapshot)))
      (when (buffer-live-p review) (kill-buffer review)))))

(ert-deftest cf-chez-worker-reuse-review-undo ()
  (should (cf-emacs-capability-p 'chez-worker))
  (cf-worker-test-with proc cf-worker-test-example
    (let ((names (cf-emacs-chez-commands proc)))
      (should (equal names ["trim-line" "duplicate-line"]))
      (aset (aref names 0) 0 ?x)
      (should-error (cf-emacs-chez-call proc "xrim-line") :type 'user-error))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "前😀 \t\r\n尾後")
      (narrow-to-region 2 (1- (point-max)))
      (goto-char 2)
      (let* ((original (buffer-string))
             (review (aref (cf-worker-test-call proc "trim-line") 0)))
        (unwind-protect
            (progn
              (should (equal (buffer-string) original))
              (with-current-buffer review (should (= 1 (cf-emacs-review-apply))))
              (should (equal (buffer-string) "😀\r\n尾"))
              (goto-char (point-min))
              (should (equal "😀\r\n😀\r\n尾"
                             (cf-worker-test-preview (cf-worker-test-call proc "duplicate-line"))))
              (goto-char (point-max))
              (should (equal "😀\r\n尾\n尾"
                             (cf-worker-test-preview (cf-worker-test-call proc "duplicate-line"))))
              (undo-only 1)
              (should (equal original (buffer-string))))
          (when (buffer-live-p review) (kill-buffer review)))))))

(ert-deftest cf-chez-worker-stale-slots-and-busy ()
  (cf-worker-test-with proc cf-worker-test-example
    (with-temp-buffer
      (insert "a  ")
      (let ((a (current-buffer)))
        (with-temp-buffer
          (insert "中  ")
          (let* ((reply
                  (cf-worker-test-call
                   proc "trim-line" (vector (current-buffer) a) nil
                   (lambda ()
                     (should-error (cf-emacs-chez-call proc "trim-line") :type 'user-error)
                     (with-current-buffer a (insert "b")))))
                 (review (aref reply 0)))
            (should (equal (aref reply 1) '(error "Stale buffer snapshot")))
            (cf-emacs-chez-stop proc)
            (should-not (process-live-p proc))
            (should (buffer-live-p review))
            (should (equal "中" (cf-worker-test-preview reply)))
            (should (equal (buffer-string) "中  "))))))))

(ert-deftest cf-chez-worker-exception-and-expired-views ()
  (cf-worker-test-with proc cf-worker-test-fixture
    (with-temp-buffer
      (insert "原")
      (should (equal "1原" (cf-worker-test-preview (cf-worker-test-call proc "count"))))
      (should (equal [:discarded] (cf-worker-test-call proc "remember")))
      (should (string-match-p "expired" (error-message-string
                                         (cf-worker-test-call proc "expired"))))
      (let ((before (buffer-list)))
        (should (string-match-p "failed after submission"
                                (error-message-string (cf-worker-test-call proc "fail"))))
        (should-not (seq-difference (buffer-list) before)))
      (should (equal "3原" (cf-worker-test-preview (cf-worker-test-call proc "count"))))
      (should (equal "原" (buffer-string))))))

(ert-deftest cf-chez-worker-large-frames-and-recovery ()
  (cf-worker-test-with proc cf-worker-test-example
    (with-temp-buffer
      (let ((text (make-string 8192 ?😀)))
        (insert text)
        (should (equal (concat text "\n" text)
                       (cf-worker-test-preview (cf-worker-test-call proc "duplicate-line"))))
        (insert "x")
        (let ((failure (cf-worker-test-call proc "duplicate-line")))
          (should (eq 'error (car failure)))
          (should (string-match-p "8192" (error-message-string failure))))
        (insert (make-string 17000 ?\s))
        (should (equal (concat text "x")
                       (cf-worker-test-preview (cf-worker-test-call proc "trim-line"))))))))

(ert-deftest cf-chez-worker-independent-sessions ()
  (cf-worker-test-with a cf-worker-test-fixture
    (cf-worker-test-with b cf-worker-test-fixture
      (with-temp-buffer
        (let (failure)
          (cf-emacs-chez-call a "hang" nil (lambda (err) (setq failure err)))
          (should (equal "1" (cf-worker-test-preview (cf-worker-test-call b "count"))))
          (cf-emacs-chez-stop a)
          (should (equal '(error "Chez worker cancelled") failure))
          (should (equal "2" (cf-worker-test-preview (cf-worker-test-call b "count")))))))))

(ert-deftest cf-chez-worker-grants-per-call ()
  (cf-worker-test-with proc cf-worker-test-fixture
    (save-window-excursion
      (with-temp-buffer
        (set-window-buffer (selected-window) (current-buffer))
        (let ((grants (vector (cf-emacs-peer-resources :window (selected-window)))))
          (should (equal [0] (cf-worker-test-call proc "services" nil grants)))
          (should (equal [:discarded] (cf-worker-test-call proc "services")))
          (should-error (cf-emacs-chez-call proc "services" nil nil [nil nil])
                        :type 'user-error)
          (should (equal [0] (cf-worker-test-call proc "services" nil grants))))))))

(ert-deftest cf-chez-worker-callback-reentry ()
  (with-temp-buffer
    (insert "no changes")
    (let* ((source (vector (current-buffer))) results
           (finish (lambda (reply) (push reply results)))
           (proc (cf-emacs-chez-start
                  cf-worker-test-example
                  (lambda (p _names)
                    (cf-emacs-chez-call
                     p "trim-line" source
                     (lambda (reply)
                       (funcall finish reply)
                       (cf-emacs-chez-call p "trim-line" source finish)))))))
      (unwind-protect
          (progn
            (cf-worker-test-wait (= (length results) 2))
            (should (equal results '([0] [0]))))
        (when (process-live-p proc) (cf-emacs-chez-stop proc))))))

(ert-deftest cf-chez-worker-incremental-gc ()
  ;; Requeue from a callback while the VM and process filters expose
  ;; different live roots.  A reply must never retain the prior call.
  (with-temp-buffer
    (insert "中😀\n")
    (goto-char 1)
    (cf-worker-test-with proc cf-worker-test-example
      (let ((gc-incremental-enabled t) (gc-cons-threshold 100000)
            (gc-cons-percentage 0.05) (source (vector (current-buffer)))
            (before gcs-done) (calls 0) done)
        (cl-labels ((receive (result)
                      (cond ((not (equal [0] result)) (setq done result))
                            ((= (cl-incf calls) 1000) (setq done t))
                            (t (cf-emacs-chez-call proc "trim-line" source #'receive)))))
          (cf-emacs-chez-call proc "trim-line" source #'receive)
          (with-timeout (5 (ert-fail "Repeated Chez calls timed out"))
            (while (not done) (accept-process-output proc 0.01)))
          (should (eq done t))
          (should (> gcs-done before))
          (should (equal (buffer-string) "中😀\n")))))))

(ert-deftest cf-chez-worker-stop-timeout-and-failure ()
  (dolist (mode '("stop" "timeout" "crash" "replay" "incomplete"))
    (cf-worker-test-with proc cf-worker-test-fixture
      (with-temp-buffer
        (insert "preserve")
        (let* ((cf-emacs-chez-timeout (if (equal mode "timeout") 0.2 4))
               (command (if (member mode '("stop" "timeout")) "hang" mode))
               (worker (cf-emacs-chez--worker proc))
               (before (buffer-list))
               results)
          (cf-emacs-chez-call proc command nil (lambda (reply) (push reply results)))
          (let ((channel (cf-emacs-chez--worker-channel worker)))
            (when (equal mode "stop")
              (cf-worker-test-wait (cf-emacs-rpc--channel-submitted channel))
              (cf-emacs-chez-stop proc))
            (cf-worker-test-wait results)
            (accept-process-output nil 0.01)
            (should (= (length results) 1))
            (should (eq (caar results) 'error))
            (should (string-match-p
                     (pcase mode ("stop" "cancelled") ("timeout" "timed out")
                            ("crash" "exited") ("replay" "sequence") (_ "Incomplete"))
                     (error-message-string (car results))))
            (should-not (cf-emacs-chez--worker-timer worker))
            (should-not (cf-emacs-chez--worker-channel worker))
            (should-not (cf-emacs-peer--state (aref (cf-emacs-rpc--channel-peers channel) 0)))
            (should-not (process-live-p proc))
            (should-not (seq-difference (buffer-list) before))
            (should (equal "preserve" (buffer-string)))))))))

(ert-deftest cf-chez-worker-startup-failure ()
  (dolist (mode '(version duplicate invalid syntax cancel timeout))
    (let ((script (make-temp-file "worker-start" nil ".ss"))
          (cf-emacs-chez-timeout (if (eq mode 'timeout) 0.15 4))
          proc results)
      (unwind-protect
          (progn
            (with-temp-file script
              (insert "(import (chezscheme))\n")
              (pcase mode
                ('syntax (insert "(error 'test \"failed at startup\")\n"))
                ((or 'timeout 'cancel))
                (_ (insert (format "(display %S) (newline) (flush-output-port)\n"
                                   (pcase mode
                                     ('version "[0,\"ready\",9,[\"ok\"]]")
                                     ('duplicate "[0,\"ready\",1,[\"x\",\"x\"]]")
                                     ('invalid "[0,\"ready\",1,[\"\"]]"))))))
              (insert "(sleep (make-time 'time-duration 0 10))\n"))
            (setq proc (cf-emacs-chez-start script (lambda (_ value) (push value results))))
            (when (eq mode 'cancel) (cf-emacs-chez-stop proc))
            (cf-worker-test-wait results)
            (should (= (length results) 1))
            (should (eq (caar results) 'error))
            (should-not (process-live-p proc)))
        (when (and proc (process-live-p proc)) (cf-emacs-chez-stop proc))
        (delete-file script)))))

;;; chez-worker-tests.el ends here
