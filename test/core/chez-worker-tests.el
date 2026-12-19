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
      (should (equal names ["trim-line" "duplicate-line" "trim-buffers" "rotate-lines"
                             "page-forward" "page-backward"
                             "insert-file" "insert-output"]))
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
        (should (equal (concat text "x\n" text "x")
                       (cf-worker-test-preview (cf-worker-test-call proc "duplicate-line"))))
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

(ert-deftest cf-chez-worker-window-pages ()
  (cf-worker-test-with proc cf-worker-test-example
    (save-window-excursion
      (with-temp-buffer
        (let* ((win (selected-window))
               (grants (vector (cf-emacs-peer-resources :window win :navigate t)))
               (step (max 1 (- (window-body-height win) 2))))
          (insert "前")
          (dotimes (_ (* 4 step)) (insert "😀中\r\n"))
          (narrow-to-region 2 (point-max))
          (set-window-buffer win (current-buffer))
          (goto-char (point-min))
          (set-window-start win (point-min) t)
          (let ((tick (buffer-chars-modified-tick)))
            (should (eq 'error (car (cf-worker-test-call proc "page-forward"))))
            (should (eq 'error (car (cf-worker-test-call
                                     proc "page-forward" nil
                                     (vector (cf-emacs-peer-resources :window win))))))
            (should (= (point-min) (point)))
            (should-error (cf-emacs-chez-call proc "page-forward"
                                              (make-vector 2 (current-buffer)) nil
                                              (make-vector 2 (aref grants 0)))
                          :type 'user-error)
            (should (equal [:navigated] (cf-worker-test-call proc "page-forward" nil grants)))
            (should (= (point) (+ (point-min) (* 4 step))))
            (should (= (point) (window-start win)))
            (should (equal [:navigated] (cf-worker-test-call proc "page-backward" nil grants)))
            (should (= (point-min) (point)))
            (should (= tick (buffer-chars-modified-tick)))
            (should (equal [(error "Stale peer window")]
                           (cf-worker-test-call proc "page-forward" nil grants
                                                (lambda () (forward-char 1)))))
            (should (= (1+ (point-min)) (point)))
            (should (equal [(error "Stale buffer snapshot")]
                           (cf-worker-test-call proc "page-forward" nil grants
                                                (lambda () (insert "x")))))))))))

(ert-deftest cf-chez-worker-navigation-completion ()
  (cf-worker-test-with proc cf-worker-test-fixture
    (save-window-excursion
      (with-temp-buffer
        (insert "one\ntwo")
        (let* ((win (split-window-below))
               (grants (vector (cf-emacs-peer-resources :window win :navigate t)))
               (selected (selected-window))
               failure)
          (set-window-buffer win (current-buffer))
          (set-window-point win 1)
          (should (equal [:navigated] (cf-worker-test-call proc "navigate" nil grants)))
          (should (= 5 (window-point win)))
          (should (eq selected (selected-window)))
          (should (= (point-max) (point)))
          (set-window-point win 1)
          (should (eq 'error (car (cf-worker-test-call proc "navigate-fail" nil grants))))
          (should (= 1 (window-point win)))
          (cf-emacs-chez-call proc "navigate-hang" nil (lambda (r) (setq failure r)) grants)
          (let ((channel (cf-emacs-chez--worker-channel (cf-emacs-chez--worker proc))))
            (cf-worker-test-wait (cf-emacs-rpc--channel-submitted channel)))
          (should (= 1 (window-point win)))
          (cf-emacs-chez-stop proc)
          (should (equal '(error "Chez worker cancelled") failure))
          (should (= 1 (window-point win))))))))

(ert-deftest cf-chez-worker-resource-insert ()
  (cf-worker-test-with proc cf-worker-test-example
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "ab")
      (goto-char 2)
      (let* ((path (make-temp-file "chez-input-"))
             (text (concat (make-string 200000 ?中) "😀\n"))
             (log (generate-new-buffer " *chez-output*"))
             (job (make-process :name "chez-log" :buffer log :command '("printf" "ok")
                                :connection-type 'pipe :noquery t :sentinel #'ignore))
             file review)
        (unwind-protect
            (progn
              (let ((coding-system-for-write 'utf-8-with-signature-dos))
                (write-region text nil path nil 'silent))
              (cf-emacs-file-snapshot-async path (lambda (result) (setq file result)))
              (cf-worker-test-wait (and file (not (process-live-p job))))
              (should (cf-emacs--snapshot-p file))
              (write-region "changed" nil path nil 'silent)
              (should (eq 'error (car (cf-worker-test-call proc "insert-file"))))
              (setq review (aref (cf-worker-test-call
                                  proc "insert-file" nil
                                  (vector (cf-emacs-peer-resources :file file))) 0))
              (should (equal "ab" (buffer-string)))
              (with-current-buffer review
                (should (= (length text)
                           (internal--snapshot-length (aref (aref cf-emacs-review--edits 0) 2))))
                (should (= 1 (cf-emacs-review-apply))))
              (should (equal (concat "a" text "b") (buffer-string)))
              (undo-only 1)
              (should (equal "ab" (buffer-string)))
              (goto-char 2)
              (let (answer)
                (cf-emacs-chez-call-with-resource proc "insert-output" job
                                                  (lambda (r) (setq answer r)))
                (kill-buffer log)
                (cf-worker-test-wait answer)
                (should (equal "aokb" (cf-worker-test-preview answer))))
              (should (eq 'error (car (cf-worker-test-call proc "insert-output")))))
          (when (process-live-p job) (delete-process job))
          (when (buffer-live-p log) (kill-buffer log))
          (when (buffer-live-p review) (kill-buffer review))
          (delete-file path))))))

(ert-deftest cf-chez-worker-file-lifecycle ()
  (cf-worker-test-with proc cf-worker-test-example
    (with-temp-buffer
      (let* ((worker (cf-emacs-chez--worker proc))
             (file (make-temp-file "chez-local-" nil nil "中😀"))
             results
             (callback (lambda (value) (push value results))))
        (unwind-protect
            (progn
              (insert "ab")
              (goto-char 2)
              (cf-emacs-chez-call-with-resource proc "insert-file" file callback)
              (should-error (cf-emacs-chez-call proc "trim-line") :type 'user-error)
              (insert "x")
              (cf-worker-test-wait results)
              (should (equal results '((error "Stale buffer snapshot"))))
              (should (= 1 (cf-emacs-chez--worker-sequence worker)))
              (setq results nil)
              (goto-char 2)
              (cf-emacs-chez-call-with-resource proc "insert-file" file callback)
              (goto-char (point-max))
              (cf-worker-test-wait results)
              (should (equal "a中😀xb" (cf-worker-test-preview (car results))))
              (should-not (cf-emacs-chez--worker-reader worker))
              (setq results nil)
              (cf-emacs-chez-call-with-resource proc "insert-file" file callback)
              (cf-emacs-cancel-file-read (cf-emacs-chez--worker-reader worker))
              (cf-worker-test-wait results)
              (should (equal results '((error "File read cancelled"))))
              (should (equal [0] (cf-worker-test-call proc "trim-line")))
              (setq results nil)
              (cf-emacs-chez-call-with-resource proc "insert-file" file callback)
              (let ((reader (cf-emacs-chez--worker-reader worker)))
                (cf-emacs-chez-stop proc)
                (accept-process-output nil 0.02)
                (should (equal results '((error "Chez worker cancelled"))))
                (should-not (process-live-p reader))
                (should-not (cf-emacs-chez--worker-channel worker))
                (should-not (cf-emacs-chez--worker-reader worker))))
          (delete-file file))))))

(ert-deftest cf-chez-worker-million-character-line ()
  (cf-worker-test-with proc cf-worker-test-example
    (with-temp-buffer
      (buffer-enable-undo)
      (insert (make-string 1000000 ?漢) "\r\n")
      (goto-char 1)
      (let ((send (symbol-function 'internal--process-send-frame))
            (filter (process-filter proc))
            (out 0) (in 0) review)
        (unwind-protect
            (progn
              (set-process-filter proc (lambda (p bytes)
                                         (cl-incf in (string-bytes bytes))
                                         (funcall filter p bytes)))
              (cl-letf (((symbol-function 'internal--process-send-frame)
                         (lambda (p bytes)
                           (when (eq p proc) (cl-incf out (string-bytes bytes)))
                           (funcall send p bytes))))
                (setq review (aref (cf-worker-test-call proc "duplicate-line") 0)))
              (message "Duplicate line transport: %d bytes to Chez, %d back" out in)
              (should (< 0 out 1024))
              (should (< 0 in 1024))
              (should (= (buffer-size) 1000002))
              (with-current-buffer review
                (should (= 1 (cf-emacs-review-apply))))
              (should (= (buffer-size) 2000004))
              (should (equal "漢\r\n漢" (buffer-substring 1000000 1000004)))
              (undo-only 1)
              (should (= (buffer-size) 1000002)))
          (when (process-live-p proc) (set-process-filter proc filter))
          (when (buffer-live-p review) (kill-buffer review)))))))

(defun cf-worker-test-transaction (proc name buffers &optional direct during)
  (let (results)
    (should (eq proc (cf-emacs-chez-transaction
                      proc name buffers (lambda (value) (push value results)) direct)))
    (when during (funcall during))
    (cf-worker-test-wait results)
    (should (= (length results) 1))
    (car results)))

(ert-deftest cf-chez-transaction-rotate-review ()
  (cf-worker-test-with proc cf-worker-test-example
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "a\r\nx")
      (goto-char 1)
      (let ((a (current-buffer)))
        (with-temp-buffer
          (buffer-enable-undo)
          (insert "b😀\ny")
          (goto-char 2)
          (let ((b (current-buffer)))
            (with-temp-buffer
              (buffer-enable-undo)
              (insert "尾")
              (let* ((buffers (vector a b (current-buffer)))
                     (summary (cf-worker-test-transaction proc "rotate-lines" buffers))
                     detail)
                (unwind-protect
                    (progn
                      (should (equal "尾" (buffer-string)))
                      (with-current-buffer summary
                        (should (derived-mode-p 'cf-emacs-workspace-mode))
                        (cl-letf (((symbol-function 'pop-to-buffer-same-window)
                                   (lambda (x &rest _) (setq detail x))))
                          (cf-emacs-workspace-inspect))
                        (with-current-buffer detail
                          (should-error (cf-emacs-review-toggle) :type 'user-error)
                          (should-error (cf-emacs-review-apply) :type 'user-error))
                        (should (= 3 (cf-emacs-workspace-apply))))
                      (should (equal "b😀" (buffer-string)))
                      (should (equal "尾\r\nx" (with-current-buffer a (buffer-string))))
                      (should (equal "a\ny" (with-current-buffer b (buffer-string))))
                      (with-current-buffer b (should (= 3 (cf-emacs-workspace-undo))))
                      (should (equal "尾" (buffer-string)))
                      (should (equal "a\r\nx" (with-current-buffer a (buffer-string))))
                      (should (equal "b😀\ny" (with-current-buffer b (buffer-string)))))
                  (when (buffer-live-p summary) (kill-buffer summary))
                  (when (buffer-live-p detail) (kill-buffer detail)))))))))))

(ert-deftest cf-chez-transaction-rotate-large ()
  (cf-worker-test-with proc cf-worker-test-example
    (with-temp-buffer
      (buffer-enable-undo)
      (insert-char ?漢 1000000)
      (let ((a (current-buffer)))
        (with-temp-buffer
          (buffer-enable-undo)
          (insert "z")
          (let ((send (symbol-function 'internal--process-send-frame)) (bytes 0))
            (cl-letf (((symbol-function 'internal--process-send-frame)
                       (lambda (p data)
                         (when (eq p proc) (cl-incf bytes (string-bytes data)))
                         (funcall send p data))))
              (should (= 2 (cf-worker-test-transaction
                            proc "rotate-lines" (vector a (current-buffer)) t))))
            (message "Rotate million-character line: %d bytes to Chez" bytes)
            (should (< 0 bytes 1024)))
          (should (= (buffer-size) 1000000))
          (should (= ?漢 (char-after 1)))
          (should (equal "z" (with-current-buffer a (buffer-string))))
          (should (= 2 (cf-emacs-workspace-undo)))
          (should (equal "z" (buffer-string)))
          (should (= 1000000 (buffer-size a))))))))

(ert-deftest cf-chez-transaction-trim-buffers ()
  (cf-worker-test-with proc cf-worker-test-example
    (with-temp-buffer
      (buffer-enable-undo)
      (insert-char ?中 8191)
      (insert "  \t\r\n" (apply #'concat (make-list 1100 "z \n")))
      (let ((a (current-buffer)) (original (buffer-string)))
        (with-temp-buffer
          (buffer-enable-undo)
          (insert "前\t\r尾 ")
          (let ((buffers (vector a (current-buffer))))
            (should (= 2 (cf-worker-test-transaction proc "trim-buffers" buffers t)))
            (should (equal "前\r尾" (buffer-string)))
            (should (equal (with-current-buffer a (buffer-string))
                           (concat (make-string 8191 ?中) "\r\n"
                                   (apply #'concat (make-list 1100 "z\n")))))
            (should (zerop (cf-worker-test-transaction proc "trim-buffers" buffers t)))
            (should (= 2 (cf-emacs-workspace-undo)))
            (should (equal "前\t\r尾 " (buffer-string)))
            (should (equal original (with-current-buffer a (buffer-string))))))))))

(ert-deftest cf-chez-transaction-all-versions ()
  (cf-worker-test-with proc cf-worker-test-example
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "edit ")
      (let ((a (current-buffer)))
        (with-temp-buffer
          (insert "dependency")
          (let ((buffers (vector a (current-buffer))))
            (should-error (cf-emacs-chez-transaction proc "trim-line" (vector a a))
                          :type 'user-error)
            (should (eq 'user-error (car (cf-worker-test-transaction
                                         proc "trim-line" buffers t (lambda () (insert "!"))))))
            (let ((review (cf-worker-test-transaction proc "trim-line" buffers)))
              (insert "!")
              (unwind-protect
                  (with-current-buffer review
                    (should-error (cf-emacs-workspace-apply) :type 'user-error))
                (kill-buffer review)))
            (should (equal "edit " (with-current-buffer a (buffer-string))))
            (should (= 1 (cf-worker-test-transaction proc "trim-line" buffers t)))
            (should (equal "edit" (with-current-buffer a (buffer-string))))))))))

(ert-deftest cf-chez-transaction-rejected-even-if-submitted ()
  (cf-worker-test-with proc cf-worker-test-fixture
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "original")
      (let ((buffers (vector (current-buffer))))
        (dolist (name '("remember" "reject-submit" "fail"))
          (should (eq 'error (car (cf-worker-test-transaction proc name buffers t))))
          (should (equal "original" (buffer-string))))
        (should (= 1 (cf-worker-test-transaction proc "count" buffers t)))
        (should (= 1 (cf-emacs-workspace-undo)))
        (should (equal "original" (buffer-string)))))))

(ert-deftest cf-chez-load-interactive-commands ()
  (let (workers result summary)
    (cl-labels ((start ()
                  (setq result nil)
                  (push (cf-emacs-chez-load cf-worker-test-example
                                            (lambda (_ reply) (setq result reply)))
                        workers)
                  (cf-worker-test-wait result)
                  result))
      (unwind-protect
          (progn
            (should (equal (start) [chez-trim-line chez-duplicate-line
                                    chez-trim-buffers chez-rotate-lines]))
            (should (commandp 'chez-duplicate-line))
            (should-not (fboundp 'chez-page-forward))
            (with-temp-buffer
              (buffer-enable-undo)
              (insert "a  ")
              (call-interactively 'chez-trim-line)
              (cf-worker-test-wait cf-emacs-workspace--history)
              (should (equal "a" (buffer-string)))
              (let ((current-prefix-arg '(4)))
                (cl-letf (((symbol-function 'display-buffer)
                           (lambda (buf &rest _) (setq summary buf))))
                  (call-interactively 'chez-duplicate-line)
                  (cf-worker-test-wait summary)))
              (should (equal "a" (buffer-string)))
              (with-current-buffer summary (should (= 1 (cf-emacs-workspace-apply))))
              (should (equal "a\na" (buffer-string)))
              (let ((a (current-buffer)))
                (with-temp-buffer
                  (buffer-enable-undo)
                  (insert "b")
                  (let ((answers (list (buffer-name a) "")))
                    (cl-letf (((symbol-function 'read-buffer) (lambda (&rest _) (pop answers))))
                      (call-interactively 'chez-rotate-lines)))
                  (cf-worker-test-wait cf-emacs-workspace--history)
                  (should (equal "a" (buffer-string)))
                  (should (= 2 (cf-emacs-workspace-undo))))))
            (should (vectorp (start)))
            (should-not (process-live-p (cadr workers)))
            (cl-letf (((symbol-function 'chez-trim-line) #'ignore))
              (should (eq 'user-error (car (start))))
              (should (process-live-p (cadr workers)))
              (should (eq #'ignore (symbol-function 'chez-trim-line)))
              (should (commandp 'chez-rotate-lines))))
        (dolist (p workers) (when (process-live-p p) (cf-emacs-chez-stop p)))
        (when (buffer-live-p summary) (kill-buffer summary)))
      (should-not (fboundp 'chez-trim-line))
      (should-not (fboundp 'chez-rotate-lines)))))

;;; chez-worker-tests.el ends here
