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

(defun cf-rpc-test-call (body &optional during buffers resources)
  (let* (results
         (callback (lambda (result) (push result results)))
         (proc (if buffers
                   (cf-emacs-peer-run-many (cf-rpc-command body) buffers callback resources)
                 (cf-emacs-peer-run (cf-rpc-command body) callback))))
    (unwind-protect
        (progn
          (when during (funcall during proc))
          (with-timeout (5 (ert-fail "Peer timed out"))
            (while (not results) (accept-process-output nil 0.02)))
          (should (= 1 (length results)))
          (should-not (process-live-p proc))
          (car results))
      (when (process-live-p proc) (delete-process proc)))))

(ert-deftest cf-rpc-multi-isolation ()
  (should (cf-emacs-capability-p 'peer-multiplex))
  (with-temp-buffer
    (insert "XabcY")
    (narrow-to-region 2 5)
    (goto-char 2)
    (let ((first (current-buffer)))
      (with-temp-buffer
        (buffer-enable-undo)
        (insert "😀中")
        (let ((results
               (cf-rpc-test-call
                "assert ask(0,'hello',2)==[0,[[0,0,0,3,None],[1,0,2,2,None],[2,0,2,2,None]]]
r=ask(1,'batch',[[1,'read',0,0,2],[0,'read',0,0,3],[2,'discard',0]])[1]
assert [x[4] for x in r]==['😀中','abc',None]
r=ask(2,'batch',[[0,'move',0,1],[1,'edit',0,[[1,2,'text']]],[2,'line',0]])[1]
assert r==[[0,1,1,3,None],[1,1,5,5,None],[2,None,None,None,['error','closed']]]
r=ask(3,'batch',[[0,'edit',0,[[1,2,'x']]],[1,'edit',1,[[0,6,'oops']]]])[1]
assert r==[[0,1,1,3,['error','stale']],[1,1,5,5,['error','invalid']]]
r=ask(4,'batch',[[1,'submit',1],[0,'edit',1,[[1,2,'x']]]])[1]
assert r==[[1,1,5,5,None],[0,2,2,3,None]]
assert ask(5,'batch',[[1,'read',1,0,1],[0,'read',2,0,3]])[1][1][4]=='axc'
ask(6,'batch',[[0,'submit',2]])"
                (lambda (_) (with-current-buffer first (insert "new")))
                (vector first (current-buffer) (current-buffer)))))
          (should (vectorp results))
          (unwind-protect
              (progn
                (should (equal (aref results 0) '(error "Stale buffer snapshot")))
                (should (eq (aref results 2) :discarded))
                (should (equal "😀中" (buffer-string)))
                (with-current-buffer (aref results 1) (cf-emacs-review-apply))
                (should (equal "😀text" (buffer-string)))
                (should (equal "newabc" (with-current-buffer first (buffer-string)))))
            (mapc (lambda (r) (when (buffer-live-p r) (kill-buffer r))) results)))))))

(ert-deftest cf-rpc-utf16-branch-coordinates ()
  (with-temp-buffer
    (insert "外😀中\r\nZ外")
    (narrow-to-region 2 (1- (point-max)))
    (let ((source (current-buffer)))
      (should
       (equal [:discarded :discarded]
              (cf-rpc-test-call
               "ask(0,'hello',2)
def batch(i,*ops): return [row[4] for row in ask(i,'batch',ops)[1]]
assert batch(1,[0,'utf16-position',0,1],[1,'utf16-at',0,0,2])==[[0,2],1]
assert batch(2,[0,'utf16-at',0,0,1],[1,'utf16-at',0,0,5])==[['error','invalid']]*2
assert batch(3,[0,'utf16-position',0,5],[1,'utf16-at',0,0,4])==[[1,1],3]
assert batch(4,[0,'edit',0,[[0,1,'a']]])==[None]
assert batch(5,[0,'utf16-position',1,1],[1,'utf16-position',0,1])==[[0,1],[0,2]]
assert batch(6,[0,'utf16-at',0,0,1],[1,'utf16-position',0,6])==[['error','stale'],['error','invalid']]
batch(7,[0,'discard',1],[1,'discard',0])"
               nil (vector source source))))
      (should (equal "😀中\r\nZ" (buffer-string)))
      (should (internal--buffer-view-deferred-p)))))

(ert-deftest cf-rpc-multi-limits ()
  (with-temp-buffer
    (insert (make-string 8192 0))
    (let ((buffers (make-vector 2 (current-buffer))))
      (should-error (cf-emacs-peer-run-many '("unused") []) :type 'user-error)
      (should-error (cf-emacs-peer-run-many '("unused") (make-vector 17 (current-buffer)))
                    :type 'user-error)
      (should
       (equal [0 :discarded]
              (cf-rpc-test-call
               "ask(0,'hello',2)
r=ask(1,'batch',[[0,'read',0,0,8192],[1,'read',0,0,1]])[1]
assert r[0][4]==chr(0)*8192 and r[1][4]==['error','invalid']
ask(2,'batch',[[0,'submit',0],[1,'discard',0]])" nil buffers)))
      (dolist (body '("ask(0,'hello',1)"
                      "ask(0,'hello',2);ask(1,'batch',[[2,'line',0]])"
                      "ask(0,'hello',2);ask(1,'batch',[[0,'submit',0],[0,'line',0]])"
                      "ask(0,'hello',2);ask(1,'batch',[[0,'submit',0]])"
                      "ask(0,'hello',2);ask(1,'batch',[[0,'submit',0],[1,'discard',0]]);sys.exit(2)"))
        (should (eq 'error (car (cf-rpc-test-call body nil buffers))))))))

(ert-deftest cf-rpc-inline-line-and-submit ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "a\n😀b\nrest")
    (goto-char 3)
    (let ((results
           (cf-rpc-test-call
            "ask(0,'hello',2)
r=ask(1,'batch',[[0,'line',0,1],[1,'line',0,4096]])[1]
assert r[0][4]==[2,5,'😀'] and r[1][4]==[2,5,'😀b'+chr(10)]
r=ask(2,'batch',[[0,'submit',1,[[2,3,'X']]],[1,'submit',0,[[2,99,'Y']]]])[1]
assert r[0][4]==['error','stale'] and r[1][4]==['error','invalid']
r=ask(3,'batch',[[0,'submit',0,[[2,3,'X']]],[1,'line',0,0]])[1]
assert r[0]==[0,1,3,9,None] and r[1][4]==['error','invalid']
r=ask(4,'batch',[[0,'read',1,0,1],[1,'line',0,8193]])[1]
assert r[0][4]==['error','closed'] and r[1][4]==['error','invalid']
ask(5,'batch',[[1,'discard',0]])"
            nil (make-vector 2 (current-buffer)))))
      (should (vectorp results))
      (unwind-protect
          (progn
            (should (eq :discarded (aref results 1)))
            (should (equal "a\n😀b\nrest" (buffer-string)))
            (with-current-buffer (aref results 0) (cf-emacs-review-apply))
            (should (equal "a\nXb\nrest" (buffer-string))))
        (when (buffer-live-p (aref results 0)) (kill-buffer (aref results 0)))))))

(ert-deftest cf-rpc-inline-budget ()
  (with-temp-buffer
    (insert (make-string 8192 0))
    (goto-char 1)
    (should
     (equal [0 0]
            (cf-rpc-test-call
             "ask(0,'hello',2)
r=ask(1,'batch',[[0,'line',0,8192],[1,'read',0,0,1]])[1]
assert r[0][4]==[0,8192,chr(0)*8192] and r[1][4]==['error','invalid']
r=ask(2,'batch',[[1,'read',0,0,8192],[0,'line',0,1]])[1]
assert r[0][4]==chr(0)*8192 and r[1][4]==['error','invalid']
ask(3,'batch',[[0,'submit',0],[1,'submit',0]])"
             nil (make-vector 2 (current-buffer)))))))

(defun cf-rpc-test-rounds (prefix &optional program delay)
  "Compare two proposals after PREFIX.  Return (ROUNDS MILLISECONDS).
PROGRAM defaults to the example.  DELAY simulates seconds per round
in the child, with half the delay on each side of the pipe exchange."
  (require 'cf-emacs-peer-rpc)
  (with-temp-buffer
    (buffer-enable-undo)
    (insert prefix "e\u0301😀  \r\n")
    (goto-char 1)
    (let ((request (symbol-function 'cf-emacs-rpc--request))
          (command
           (list "python3" "-I" "-c"
                 "import runpy,sys,time
compare=runpy.run_path(sys.argv[1])['compare']
exchange=compare.__globals__['exchange']
delay=float(sys.argv[2])/2
def delayed(frame):
    if delay: time.sleep(delay)
    r=exchange(frame)
    if delay: time.sleep(delay)
    return r
compare.__globals__['exchange']=delayed
compare()"
                 (or program cf-rpc-example) (number-to-string (or delay 0))))
          (rounds 0) (begin (float-time)) proc results)
      (unwind-protect
          (cl-letf (((symbol-function 'cf-emacs-rpc--request)
                     (lambda (channel frame)
                       (cl-incf rounds)
                       (funcall request channel frame))))
            (setq proc (cf-emacs-peer-run-many command (make-vector 2 (current-buffer))
                                               (lambda (r) (setq results r))))
            (with-timeout (10 (ert-fail "Comparison timed out"))
              (while (not results) (accept-process-output nil 0.01)))
            (let ((elapsed (* 1000 (- (float-time) begin))))
              (should (vectorp results))
              (should (equal (buffer-string) (concat prefix "e\u0301😀  \r\n")))
              (should (equal (mapcar (lambda (review)
                                       (with-current-buffer review
                                         (cf-emacs-snapshot-text (cf-emacs-review-snapshot))))
                                     results)
                             (list (concat prefix "e\u0301😀\r\n") (concat prefix "é😀\r\n"))))
              (list rounds elapsed)))
        (when (and proc (process-live-p proc)) (delete-process proc))
        (when (vectorp results)
          (seq-doseq (review results)
            (when (buffer-live-p review) (kill-buffer review))))))))

(ert-deftest cf-rpc-multi-rounds ()
  (should (= 3 (car (cf-rpc-test-rounds ""))))
  ;; A combining sequence straddles the first read boundary.
  (should (= 4 (car (cf-rpc-test-rounds (make-string 4095 ?x)))))
  ;; The combined submission exceeds 64 KiB.  The separate frames fit.
  (should (= 20 (car (cf-rpc-test-rounds (make-string 65450 ?x))))))

(ert-deftest cf-rpc-multi-compare ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (buffer-enable-undo)
      (insert "e\u0301😀  \r\n")
      (goto-char 1)
      (let* ((source (current-buffer))
             (proc (cf-emacs-peer-run-many (list "python3" "-I" cf-rpc-example "--compare")
                                           (vector source source)))
             summary reviews)
        (unwind-protect
            (progn
              ;; Exit status can become visible before the sentinel has
              ;; delivered the reviews.  Wait for the observable UI result.
              (with-timeout (5 (ert-fail "No summary"))
                (while (not (setq summary (get-buffer "*Peer proposals*")))
                  (accept-process-output nil 0.02)))
              (should-not (process-live-p proc))
              (should (eq (current-buffer) source))
              (should (buffer-live-p summary))
              (switch-to-buffer summary)
              (let* ((first (next-button (point-min)))
                     (second (next-button (button-end first))))
                (setq reviews (list (button-get first 'review) (button-get second 'review)))
                (should (equal (mapcar (lambda (r)
                                         (with-current-buffer r
                                           (cf-emacs-snapshot-text (cf-emacs-review-snapshot))))
                                       reviews)
                               '("e\u0301😀\r\n" "é😀\r\n")))
                (goto-char (button-start second))
                (execute-kbd-macro (kbd "RET"))
                (should (eq (current-buffer) (cadr reviews)))
                (cf-emacs-review-apply)
                (with-current-buffer (car reviews) (should-error (cf-emacs-review-apply)))
                (should (equal "é😀\r\n" (with-current-buffer source (buffer-string))))))
          (when (process-live-p proc) (delete-process proc))
          (dolist (buffer (cons summary reviews))
            (when (buffer-live-p buffer) (kill-buffer buffer))))))))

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
               "ask(0,'hello',1);ask(1,'line',0,1)"
               "ask(0,'hello',1);ask(1,'submit',0,[[0,1,'X']])"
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

(ert-deftest cf-rpc-navigation-commit ()
  (require 'cf-emacs-peer)
  (save-window-excursion
    (with-temp-buffer
      (let* ((win (selected-window))
             (grant (cf-emacs-peer-resources :window win :navigate t))
             (read-only (cf-emacs-peer-resources :window win))
             (script "ask(0,'hello',2)
def batch(i,*rows):
    return [row[4] for row in ask(i,'batch',rows)[1]]
bad=['error','invalid']
assert batch(1,[0,'navigate',0,3,1],[1,'navigate',0,3])==[bad,bad]
assert batch(2,[0,'line-at',0,2],[1,'copy-range',0,'file',0,1,0])==[[1,2,2,4],bad]
assert batch(3,[0,'navigate',0,2,2],[1,'copy-range',0,'buffer',0,1,4])==[None,None]
assert batch(4,[0,'line',0],[1,'read',1,0,5])==[['error','closed'],'中\\n😀a中']
assert batch(5,[1,'discard',1])==[None]
"))
        (insert "中\n😀a")
        (set-window-buffer win (current-buffer))
        (goto-char 1)
        (set-window-start win 1 t)
        (dolist (fail '(t nil))
          (let ((reply (cf-rpc-test-call
                        (concat script (if fail "sys.exit(7)" "")) nil
                        (make-vector 2 (current-buffer)) (vector grant read-only))))
            (if fail
                (progn
                  (should (eq 'error (car reply)))
                  (should (= (point) 1))
                  (should (= (window-start win) 1)))
              (should (equal [:navigated :discarded] reply))
              (should (= (point) 3))
              (should (= (window-start win) 3)))
            (should (equal "中\n😀a" (buffer-string)))))))))

;;; peer-rpc-tests.el ends here
