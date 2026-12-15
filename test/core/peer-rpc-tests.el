;;; peer-rpc-tests.el --- Local peer transport tests -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cf-emacs-refactoring)

(defconst cf-rpc-example
  (expand-file-name "../../tools/peer/clean_line.py" (file-name-directory load-file-name)))

(defun cf-rpc-test-run ()
  (unless (and (cf-emacs-capability-p 'peer-pipe) (executable-find "python3"))
    (message "Peer pipes and Python 3 required")
    (kill-emacs 77))
  (ert-run-tests-batch-and-exit))

(defun cf-rpc-command (body)
  (list "python3" "-I" "-c"
        (concat "import sys, time, json\n"
                "def ask(*args):\n"
                "    print(json.dumps(args), flush=True)\n"
                "    return json.loads(sys.stdin.buffer.readline())\n"
                body)))

(defun cf-rpc-test-call (body &optional during)
  (let* (results
         (proc (cf-emacs-peer-run (cf-rpc-command body)
                                  (lambda (result) (push result results)))))
    (unwind-protect
        (progn
          (when during (funcall during proc))
          (with-timeout (5 (ert-fail "Peer timed out"))
            (while (not results) (accept-process-output nil 0.02)))
          (should (= 1 (length results)))
          (should-not (process-live-p proc))
          (car results))
      (when (process-live-p proc) (delete-process proc)))))

(ert-deftest cf-rpc-example-review ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "hidden\n😀 \ne\u0301中  \r\nlast ")
    (narrow-to-region 8 (point-max))
    (goto-char 11)
    (let* ((command (list "python3" "-I" cf-rpc-example))
           (undo buffer-undo-list)
           first second
           (p (cf-emacs-peer-run command (lambda (r) (setq first r))))
           (q (progn (goto-char 8)
                     (cf-emacs-peer-run command (lambda (r) (setq second r))))))
      (unwind-protect
          (progn
            (with-timeout (5 (ert-fail "Peer examples timed out"))
              (while (not (and first second)) (accept-process-output nil 0.05)))
            (should (bufferp first))
            (should (bufferp second))
            (should (eq undo buffer-undo-list))
            (should (= 8 (point)))
            (with-current-buffer second
              (should (equal "😀\ne\u0301中  \r\nlast "
                             (cf-emacs-snapshot-text (cf-emacs-review-snapshot)))))
            (with-current-buffer first (should (= 1 (cf-emacs-review-apply))))
            (with-current-buffer second (should-error (cf-emacs-review-apply)))
            (widen)
            (should (equal (buffer-string) "hidden\n😀 \né中\r\nlast "))
            (undo-only 1)
            (should (equal (buffer-string) "hidden\n😀 \ne\u0301中  \r\nlast ")))
        (dolist (proc (list p q)) (when (process-live-p proc) (delete-process proc)))
        (dolist (review (list first second))
          (when (buffer-live-p review) (kill-buffer review)))))))

(ert-deftest cf-rpc-utf8-split ()
  (with-temp-buffer
    (insert "skip中\n😀")
    (narrow-to-region 5 (point-max))
    (let ((review
           (cf-rpc-test-call
            "assert ask(0,'hello',1) == [0,0,3,3,None]
assert ask(1,'move',0,0)[1:3] == [1,0]
assert ask(2,'line',1)[4] == [0,2]
assert ask(3,'read',1,0,3)[4] == '中\\n😀'
data = (json.dumps([4,'edit',1,[[0,1,'🌸']]],ensure_ascii=False)+'\\n').encode()
i = data.index('🌸'.encode()) + 1
sys.stdout.buffer.write(data[:i])
sys.stdout.buffer.flush()
time.sleep(.04)
sys.stdout.buffer.write(data[i:])
sys.stdout.buffer.flush()
assert json.loads(sys.stdin.buffer.readline())[1:3] == [2,1]
assert ask(5,'read',2,0,3)[4] == '🌸\\n😀'
ask(6,'submit',2)")))
      (should (bufferp review))
      (unwind-protect
          (with-current-buffer review
            (should (equal (cf-emacs-snapshot-text (cf-emacs-review-snapshot)) "🌸\n😀")))
        (kill-buffer review)))))

(ert-deftest cf-rpc-invalid ()
  (with-temp-buffer
    (insert "abc")
    (dolist (body
             '("ask(0,'hello',2)"
               "ask(0,'hello',1);ask(1,'move',0,1);ask(2,'edit',0,[])"
               "ask(0,'hello',1);ask(2,'line',0)"
               "ask(0,'hello',1);ask(1,'read',0,0,4)"
               "ask(0,'hello',1);ask(1,'edit',0,[[0,2,'a'],[1,2,'b']])"
               "ask(0,'hello',1);ask(1,'apply',0)"
               "ask(0,'hello',1);ask(1,'edit',0,[[0,2,'a']])"
               "ask(0,'hello',1);ask(1,'submit',0);sys.exit(1)"
               "ask(0,'hello',1);ask(1,'submit',0);print('extra')"
               "print('x'*65536)"
               "sys.stdout.buffer.write(b'\\xff\\n')"
               "print('[0,\\\"hello\\\",1]\\n[1,\\\"submit\\\",0]')"))
      (let ((result (cf-rpc-test-call body)))
        (should (consp result))
        (should (memq 'error (get (car result) 'error-conditions)))
        (should (equal (buffer-string) "abc"))))
    (should (equal 0 (cf-rpc-test-call "ask(0,'hello',1);ask(1,'submit',0)")))
    (should (equal '(error "Stale buffer snapshot")
                   (cf-rpc-test-call "ask(0,'hello',1);ask(1,'submit',0)"
                                     (lambda (_) (insert "new")))))))

(ert-deftest cf-rpc-slow-reader ()
  (with-temp-buffer
    (insert (make-string 8192 0))
    (let (timer fired)
      (unwind-protect
          (progn
            (should
             (equal 0
                    (cf-rpc-test-call
                     "ask(0,'hello',1)
print(json.dumps([1,'read',0,0,8192]),flush=True)
time.sleep(.15)
assert json.loads(sys.stdin.buffer.readline())[4] == chr(0)*8192
ask(2,'submit',0)"
                     (lambda (_)
                       (setq timer (run-at-time .04 nil (lambda () (setq fired t))))))))
            (should fired))
        (when timer (cancel-timer timer))))
    (let ((result (cf-rpc-test-call "time.sleep(10)" #'delete-process)))
      (should (eq 'error (car result))))))

(ert-deftest cf-rpc-frame-ownership ()
  (let* ((received "")
         (proc (make-process :name "frame-test" :command '("cat") :noquery t
                             :connection-type 'pipe :coding 'no-conversion
                             :filter (lambda (_ data) (setq received (concat received data)))))
         (data (make-string 65536 ?x)))
    (unwind-protect
        (progn
          (should-error (internal--process-send-frame proc ""))
          (should-error (internal--process-send-frame proc "😀"))
          (should-error (internal--process-send-frame proc (concat data "x")))
          (internal--process-send-frame proc data)
          (aset data 0 ?y)
          (should-error (internal--process-send-frame proc "next"))
          (garbage-collect)
          (with-timeout (5 (ert-fail "Frame not delivered"))
            (while (< (length received) 65536) (accept-process-output proc 0.05)))
          (should (equal received (make-string 65536 ?x)))
          (should (internal--process-snapshot-sent-p proc))
          (should-error (process-send-string proc "other"))
          (should-error (process-send-eof proc))
          (should-error (internal--process-send-snapshot proc "other"))
          (internal--process-send-frame proc "next")
          (with-timeout (5 (ert-fail "Second frame not delivered"))
            (while (< (length received) 65540) (accept-process-output proc 0.05)))
          (should (string-suffix-p "next" received)))
      (delete-process proc))))

;;; peer-rpc-tests.el ends here
