;;; services-tests.el --- Fork services -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cf-emacs-refactoring)

(ert-deftest core-jank-display-outcomes ()
  (let* ((events (append
                  (cl-loop for id from 1 to 7 collect
                           (vector id 0 0 'metal-offer 100 0 0 id))
                  '([8 0 0 metal-skipped 100 100 100 2]
                    [9 0 0 metal-present 100 11000000 0 1]
                    [10 0 0 metal-display 100 8000000 0 1]
                    [11 0 0 metal-coalesced 100 0 0 3]
                    [12 0 0 metal-failed 100 0 0 4]
                    [13 0 0 metal-abandoned 100 0 0 5]
                    [14 0 0 metal-present 100 0 0 6]
                    [15 0 0 metal-present 100 0 0 5]
                    [16 0 0 metal-present 100 0 0 99])))
         (report (jank-profiler-display-summary events)))
    (should (= 7 (plist-get report :offers)))
    (should (= 2 (plist-get report :presented)))
    (dolist (key '(:skipped :coalesced :failed :abandoned :unresolved
                   :duplicates :orphaned :untimed-presented))
      (should (= 1 (plist-get report key))))
    (should (= 8 (plist-get (plist-get report :display-ms) :p50)))
    (should (= 3 (plist-get (plist-get report :callback-delay-ms) :p95)))
    (should-not (plist-get (jank-profiler-display-summary (cdr events)) :display-ms))))

(ert-deftest core-jank-gpu-display ()
  ;; Completion notifications can arrive after presentation.  Ignore
  ;; missing GPU work, skipped frames and incompatible clock samples.
  (let* ((events
          (append
           (cl-loop for id from 1 to 5 append
                    (list (vector id 0 0 'metal-offer 100 0 0 id)
                          (vector (+ id 5) 0 0 'metal-display 100 8000000 0 id)
                          (vector (+ id 10) 0 0
                                  (if (= id 3) 'metal-skipped 'metal-present)
                                  100 9000000 0 id)))
           '([16 0 0 metal-gpu 1000100 2000000 0 1]
             [17 0 0 metal-gpu 0 2000000 0 2]
             [18 0 0 metal-gpu 100 7000000 0 3]
             [19 0 0 metal-gpu 100 8100000 0 4])))
         (dist (plist-get (jank-profiler-display-summary events) :gpu-display-ms)))
    (should (= 1 (plist-get dist :count)))
    (should (= 5 (plist-get dist :p95)))
    (should-not (plist-get (jank-profiler-display-summary (cdr events))
                           :gpu-display-ms))))

(defconst cf-test-script
  (expand-file-name "../../tools/chez/trim.ss" (file-name-directory load-file-name)))

(defun cf-test-run-chez ()
  "Run the optional integration suite with a real Chez executable."
  (let ((cf-emacs-chez-program (getenv "EMACS_TEST_CHEZ")))
    (unless (cf-emacs-capability-p 'chez-snapshot)
      (when cf-emacs-chez-program (error "Invalid EMACS_TEST_CHEZ"))
      (message "No Chez executable on PATH")
      (kill-emacs 77))
    (ert-run-tests-batch-and-exit "^cf-chez-")))

(defun cf-test-slow ()
  (interactive)
  (sleep-for 0.003))

(ert-deftest cf-jank-breakdown ()
  (let* ((events '([3 2 0 glyph 10 1000000 1000000 0]
                   [4 2 0 glyph 1000010 2000000 2000000 0]
                   [5 0 0 metal-gpu 10 9000000 9000000 8]
                   [2 1 0 frame-update 5 5000000 2000000 0]
                   [6 1 0 benchmark 5000010 500000 500000 0]
                   [1 0 0 benchmark 0 6000000 500000 0]
                   [7 0 0 benchmark 7000000 1000000 1000000 0]))
         (original (copy-tree events t))
         (calls (jank-profiler-breakdown 'benchmark events)))
    (should (equal events original))
    (should (equal calls '((:id 1 :total-ms 6.0 :missing-ms 0.0
                            :self-ms ((glyph . 3.0) (frame-update . 2.0) (benchmark . 1.0)))
                           (:id 7 :total-ms 1.0 :missing-ms 0.0
                            :self-ms ((benchmark . 1.0))))))
    (should (= 1.0 (plist-get (car (jank-profiler-breakdown 'benchmark (cdr events)))
                              :missing-ms)))
    (should-not (jank-profiler-breakdown 'metal-gpu events)))
  (let ((jank-profiler-enabled t))
    (jank-profiler-reset)
    (should-error (jank-profiler-call 'benchmark #'jank-profiler-call 'eglot #'error "x"))
    (let ((call (car (jank-profiler-breakdown 'benchmark))))
      (should (zerop (plist-get call :missing-ms)))
      (should (assq 'eglot (plist-get call :self-ms))))))

(ert-deftest cf-jank-frame ()
  (let ((events '([1 0 1 keyboard 0 0 0 0]
                  [3 2 1 layout 0 8000000 8000000 0]
                  [2 0 1 redisplay 0 9000000 1000000 0]
                  [5 0 1 jsonrpc-reply 1000000 9000000 0 0]
                  [6 0 5 command 10000000 3000000 3000000 0]
                  [7 0 1 metal-submit 11000000 500000 500000 4]
                  [8 0 1 metal-present 9000000 7000000 7000000 4])))
    (should (equal (jank-profiler-frame nil events)
                   '(:frame 4 :input 1 :latency-ms 16.0 :submit-ms 0.5
                            :presentation-ms 7.0 :self-ms ((layout . 8.0)
                                                           (redisplay . 1.0)))))
    (should-not (jank-profiler-frame 4 (cdr events)))
    (let ((batch (append events
                         '([9 0 1 metal-gpu 11500000 500000 500000 4]
                           [10 0 1 metal-display 9000000 6500000 6500000 4]
                           [11 0 1 metal-queue 12000000 2000000 2000000 5]))))
      (should (equal (plist-get (jank-profiler-frame 4 batch) :metal-ms)
                     '((metal-gpu . 0.5) (metal-display . 6.5)))))))

(ert-deftest cf-jank-first-display ()
  ;; Two callbacks arrive out of order.  The timer ran after the first
  ;; display but before its callback.  Later frames share that input ID.
  (let* ((events '([1 0 1 keyboard 2000000 0 0 0]
                   [2 0 1 command 3000000 5000000 5000000 0]
                   [4 0 1 timer 12000000 4000000 4000000 0]
                   [6 0 1 metal-display 11000000 9000000 9000000 5]
                   [7 0 1 metal-present 11000000 10000000 10000000 5]
                   [8 0 1 metal-display 9000000 1000000 1000000 3]
                   [9 0 1 metal-present 9000000 14000000 14000000 3]
                   [10 0 10 keyboard 24000000 0 0 0]
                   [12 0 10 metal-skipped 25000000 1000000 1000000 11]
                   [13 0 13 keyboard 30000000 0 0 0]
                   [15 0 13 metal-coalesced 31000000 3000000 3000000 14]
                   [16 0 16 keyboard 40000000 0 0 0]
                   [18 0 16 metal-present 42000000 1000000 1000000 17]))
         (summary (jank-profiler-input-summary events))
         (frame (jank-profiler-frame 3 events)))
    (should (equal summary
                   '(:inputs 4 :unmatched 3 :slowest-frame 3
                     :display-ms (:count 1 :p50 8.0 :p95 8.0 :p99 8.0
                                  :ge8 1 :ge16 0 :ge33 0 :ge100 0))))
    (should (= (plist-get frame :display-latency-ms) 8.0))
    (should (= (plist-get frame :latency-ms) 21.0))
    (should (equal (plist-get frame :self-ms) '((command . 5.0))))
    (should-not (plist-get (jank-profiler-frame 17 events) :display-latency-ms))
    (should-not (plist-get (jank-profiler-input-summary (cdr events)) :display-ms))
    (with-temp-buffer
      (cl-letf (((symbol-function 'jank-profiler-events) (lambda () events)))
        (cf-emacs--refresh-jank))
      (should (search-forward "1 matched, 3 unmatched" nil t))
      (should (search-forward "frame 3    8.00 ms" nil t))
      (should (search-forward "command" nil t)))))

(ert-deftest cf-jank-native-queue ()
  ;; The second key takes longer after dispatch.  The first key had
  ;; more time waiting before dispatch.  The third has no display.
  (let* ((events '([1 0 1 keyboard 51000000 0 0 0]
                   [2 0 1 input-queue 1000000 50000000 0 0]
                   [3 0 1 command 51000000 1000000 1000000 0]
                   [5 0 1 metal-display 52000000 2000000 2000000 4]
                   [6 0 1 metal-present 52000000 4000000 4000000 4]
                   [7 0 7 keyboard 61000000 0 0 0]
                   [8 0 7 input-queue 60000000 1000000 0 0]
                   [10 0 7 metal-display 62000000 5000000 5000000 9]
                   [11 0 7 metal-present 62000000 6000000 6000000 9]
                   [12 0 12 keyboard 82000000 0 0 0]
                   [13 0 12 input-queue 80000000 2000000 0 0]))
         (summary (jank-profiler-input-summary events))
         (frame (jank-profiler-frame 4 events)))
    (should (= (plist-get summary :slowest-frame) 9))
    (should (= (plist-get summary :slowest-native-frame) 4))
    (should (= (plist-get (plist-get summary :queue-ms) :count) 3))
    (should (= (plist-get (plist-get summary :native-display-ms) :count) 2))
    (should (= (plist-get (plist-get summary :native-display-ms) :p95) 53.0))
    (should (= (plist-get frame :display-latency-ms) 3.0))
    (should (= (plist-get frame :native-display-ms) 53.0))
    (should (= (plist-get frame :queue-ms) 50.0))
    (should (equal (plist-get frame :self-ms) '((command . 1.0))))
    (should (= (plist-get (plist-get (jank-profiler-input-summary (cdr events))
                                     :queue-ms) :count) 2))
    (with-temp-buffer
      (cl-letf (((symbol-function 'jank-profiler-events) (lambda () events)))
        (cf-emacs--refresh-jank))
      (should (search-forward "50.00 ms queued + 3.00 ms after dispatch" nil t)))))

(ert-deftest cf-jank-phases ()
  (should (cf-emacs-capability-p 'jank-profiler))
  (let ((jank-profiler-enabled t)
        (command-jank-threshold 0)
        (overriding-terminal-local-map (make-sparse-keymap)))
    (define-key overriding-terminal-local-map "x" #'cf-test-slow)
    (jank-profiler-reset)
    (execute-kbd-macro "x")
    (let* ((events (jank-profiler-events))
           (find (lambda (kind) (seq-find (lambda (e) (eq (aref e 3) kind)) events)))
           (command (funcall find 'command))
           (key (funcall find 'keyboard)))
      (should (= (aref key 0) (aref command 2)))
      (should (>= (aref command 5) 3000000))
      (dolist (phase '(pre-command post-command))
        (should (= (aref command 0) (aref (funcall find phase) 1)))))))

(ert-deftest cf-jank-service-unwind ()
  (let ((jank-profiler-enabled t)
        (gc-cons-threshold most-positive-fixnum))
    (jank-profiler-reset)
    (should-error (jank-profiler-call 'eglot #'jank-profiler-call
                                      'lsp #'error "sensitive-data"))
    (should-error (jank-profiler-call 'sensitive-data #'ignore))
    (dolist (phase '(frame-flush cocoa-prepare cocoa-repair cocoa-repair-scroll metal-handoff))
      (should-error (jank-profiler-call phase #'ignore)))
    (jank-profiler-call 'remote-rpc #'identity "sensitive-data")
    (let* ((events (jank-profiler-events))
           (child (car events)) (parent (cadr events))
           (json (jank-profiler-export)))
      (should (equal (mapcar (lambda (e) (aref e 3)) events) '(lsp eglot remote-rpc)))
      (should (= (aref child 1) (aref parent 0)))
      (should (= (aref parent 6) (- (aref parent 5) (aref child 5))))
      (should (zerop (aref (nth 2 events) 1)))
      (should-not (string-match-p "sensitive-data" json))
      (should (equal (mapcar (lambda (s) (gethash "kind" (json-parse-string s)))
                             (split-string json "\n" t))
                     '("lsp" "eglot" "remote-rpc"))))
    (jank-profiler-call 'magit #'jank-profiler-reset)
    (let ((jank-profiler-enabled nil))
      (jank-profiler-call 'lsp #'ignore))
    (should-not (jank-profiler-events))))

(ert-deftest cf-jank-private-obarray ()
  (let ((jank-profiler-enabled t)
        (gc-cons-threshold most-positive-fixnum)
        (private (obarray-make)))
    (jank-profiler-reset)
    (let ((obarray private))
      (jank-profiler-call 'remote-rpc #'ignore)
      (let ((pending (make-vector 7 nil)))
        (internal--jank-request-start pending)
        (internal--jank-request-end pending 'jsonrpc-reply))
      (garbage-collect)
      (let ((kinds (mapcar (lambda (e) (aref e 3)) (jank-profiler-events))))
        (should (memq 'remote-rpc kinds))
        (should (memq 'jsonrpc-reply kinds))
        (should (memq 'gc-mark kinds))))
    (dolist (name '("remote-rpc" "jsonrpc-reply" "gc-mark" "jank-profiler-enabled"))
      (should-not (intern-soft name private)))))

(ert-deftest cf-jank-gc-phases ()
  (let ((jank-profiler-enabled t)
        (gc-cons-threshold most-positive-fixnum))
    (jank-profiler-reset)
    (garbage-collect)
    (let* ((events (jank-profiler-events))
           (rows (plist-get (jank-profiler-session) :by-kind)))
      (with-temp-buffer
        (cf-emacs--insert-jank-session (jank-profiler-session))
        (should (string-match-p "GC pauses +1 " (buffer-string))))
      (dolist (group '((gc-pause gc-mark gc-sweep)
                       (gc-mark gc-mark-static gc-mark-threads gc-mark-undo gc-mark-weak)
                       (gc-sweep gc-sweep-conses gc-sweep-floats gc-sweep-vectors)))
        (let* ((parent (seq-find (lambda (e) (eq (aref e 3) (car group))) events))
               (children (seq-filter (lambda (e) (= (aref e 1) (aref parent 0))) events)))
          (should (equal (seq-filter (lambda (kind) (memq kind (cdr group)))
                                     (mapcar (lambda (e) (aref e 3)) children))
                         (cdr group)))
          (should (= (aref parent 5)
                     (+ (aref parent 6)
                        (cl-loop for e in children sum (aref e 5)))))
          (dolist (kind group)
            (should (= 1 (plist-get (cdr (assq kind rows)) :count)))
            (should-error (jank-profiler-call kind #'ignore))))))))

(ert-deftest cf-jank-jsonrpc ()
  (require 'jsonrpc)
  (let ((conn (make-instance 'jsonrpc-connection :name "cf-jank-async"
                             :events-buffer-config '(:size 0)))
        (jank-profiler-enabled t)
        results)
    (unwind-protect
        (cl-letf (((symbol-function 'jsonrpc-connection-send) #'ignore))
          (cl-labels
              ((send ()
                 (car (jsonrpc-async-request
                       conn :private-method '(:secret "private-text")
                       :success-fn (lambda (value) (push value results))
                       :error-fn (lambda (value) (push value results))
                       :timeout nil)))
               (outcomes ()
                 (seq-filter (lambda (e) (memq (aref e 3)
                                               '(jsonrpc-reply jsonrpc-error
                                                 jsonrpc-timeout jsonrpc-cancel
                                                 jsonrpc-disconnect)))
                             (jank-profiler-events))))
            (jank-profiler-reset)
            (let* ((first (send)) (second (send)) (third (send)))
              (jsonrpc-connection-receive conn (list :id second :result "private-result"))
              (jsonrpc-connection-receive conn (list :id first :error '(:code 3)))
              (jsonrpc-forget-pending-continuations conn)
              (jsonrpc-connection-receive conn (list :id third :result 0)))
            (should (equal results '((:code 3) "private-result")))
            (let ((events (outcomes)))
              (should (equal (mapcar (lambda (e) (aref e 3)) events)
                             '(jsonrpc-reply jsonrpc-error jsonrpc-cancel)))
              (should (>= (aref (car events) 4) (aref (cadr events) 4)))
              (dolist (event events)
                (should (zerop (aref event 6)))
                (should (zerop (aref event 1)))))
            (should (assq 'jsonrpc-dispatch (jank-profiler-summary)))
            (should-not (string-match-p "private-" (jank-profiler-export)))
            (let ((old (send)))
              (jank-profiler-reset)
              (jsonrpc-connection-receive conn (list :id old :result t)))
            (let ((disabled (let ((jank-profiler-enabled nil)) (send))))
              (jsonrpc-connection-receive conn (list :id disabled :result t)))
            (should-not (outcomes))
            (let ((id (send)))
              (jsonrpc--finish-request (gethash id (jsonrpc--continuations conn))
                                       'jsonrpc-disconnect)
              (jsonrpc-forget-pending-continuations conn))
            (let (expired)
              (jsonrpc-async-request conn :test nil :timeout 0.01
                                     :timeout-fn (lambda () (setq expired t)))
              (with-timeout (2 (ert-fail "Timeout callback did not run"))
                (while (not expired) (accept-process-output nil 0.01))))
            (should (equal (mapcar (lambda (e) (aref e 3)) (outcomes))
                           '(jsonrpc-disconnect jsonrpc-timeout)))))
      (when (buffer-live-p (jsonrpc--events-buffer conn))
        (kill-buffer (jsonrpc--events-buffer conn))))))

(ert-deftest cf-jsonrpc-async-reply-events ()
  (require 'jsonrpc)
  (let* ((conn (make-instance 'jsonrpc-connection :name "cf-async-events"
                              :events-buffer-config '(:size 0)))
         (buffer (jsonrpc-events-buffer conn))
         seen)
    (unwind-protect
        (cl-letf (((symbol-function 'jsonrpc-connection-send) #'ignore))
          (with-current-buffer buffer
            (add-hook 'jsonrpc-event-hook
                      (lambda (connection origin &rest event)
                        (push (list (eq connection conn) origin
                                    (plist-get event :kind)
                                    (plist-get (plist-get event :message) :method)
                                    (plist-get event :json)) seen)
                        nil)
                      nil t))
          (let ((id (car (jsonrpc-async-request
                          conn :lookup nil :timeout nil
                          :success-fn (lambda (result) (push result seen))))))
            (jsonrpc-connection-receive
             conn (list :id id :result 7 :jsonrpc-json "raw")))
          (should (equal seen '(7 (t server reply "lookup" "raw"))))
          (should (zerop (buffer-size buffer)))
          (should (zerop (jsonrpc-continuation-count conn))))
      (kill-buffer buffer))))

(ert-deftest cf-jank-jsonrpc-report ()
  (let* ((events '([10 0 2 jsonrpc-reply 0 120000000 0 0]
                   [11 9 8 lsp 120000000 3000000 3000000 0]
                   [9 0 8 jsonrpc-dispatch 119000000 5000000 2000000 0]
                   [12 0 8 jsonrpc-timeout 130000000 16000000 0 0]))
         (original (copy-tree events t)))
    (with-temp-buffer
      (cl-letf (((symbol-function 'jank-profiler-events) (lambda () events)))
        (cf-emacs--refresh-jank))
      (should (re-search-forward "jsonrpc-reply +1 +120\\.00 +120\\.00 +120\\.00 +1 +1 +1 +1" nil t))
      (should (re-search-forward "jsonrpc-timeout +1 +16\\.00 +16\\.00 +16\\.00 +1 +1 +0 +0" nil t))
      (should (search-forward "Slowest outer dispatch    5.000 ms    event 9    input 8" nil t))
      (should (re-search-forward "lsp +3\\.000 ms self" nil t))
      (should (re-search-forward "jsonrpc-dispatch +2\\.000 ms self" nil t))
      (should-not (search-forward "120.000 ms self" nil t)))
    (should (equal events original))
    (with-temp-buffer
      (cf-emacs--insert-rpc-latency (last events 2))
      (should (string-match-p "3.000 ms missing from history" (buffer-string))))
    (with-temp-buffer
      (cf-emacs--insert-rpc-latency (last events))
      (should-not (string-match-p "Slowest outer dispatch" (buffer-string))))))

(ert-deftest cf-jank-jsonrpc-input-and-unwind ()
  (require 'jsonrpc)
  (let ((conn (make-instance 'jsonrpc-connection :name "cf-jank-input"
                             :events-buffer-config '(:size 0)))
        (jank-profiler-enabled t)
        (overriding-terminal-local-map (make-sparse-keymap)))
    (define-key overriding-terminal-local-map "x" #'ignore)
    (cl-letf (((symbol-function 'jsonrpc-connection-send) #'ignore))
      (jank-profiler-reset)
      (execute-kbd-macro "x")
      (let* ((id (car (jsonrpc-async-request
                       conn :test nil :timeout nil
                       :success-fn (lambda (_)
                                     (jank-profiler-call 'lsp #'error "callback")))))
             (cont (gethash id (jsonrpc--continuations conn))))
        (execute-kbd-macro "x")
        (should-error (jsonrpc-connection-receive conn (list :id id :result t)))
        (should-not (aref cont 5))
        (should-not (aref cont 6))
        (jsonrpc--finish-request cont 'jsonrpc-cancel)
        (jank-profiler-call 'remote-rpc #'ignore)
        (let* ((events (jank-profiler-events))
               (keys (seq-filter (lambda (e) (eq (aref e 3) 'keyboard)) events))
               (find (lambda (kind) (seq-find (lambda (e) (eq (aref e 3) kind)) events)))
               (reply (funcall find 'jsonrpc-reply))
               (dispatch (funcall find 'jsonrpc-dispatch))
               (callback (funcall find 'lsp)))
          (should (= 2 (length keys)))
          (should (= (aref reply 2) (aref (car keys) 0)))
          (should (= (+ (aref reply 4) (aref reply 5)) (aref dispatch 4)))
          (should (= (aref dispatch 2) (aref callback 2) (aref (cadr keys) 0)))
          (should (= (aref callback 1) (aref dispatch 0)))
          (should (zerop (aref (funcall find 'remote-rpc) 1)))
          (should-not (funcall find 'jsonrpc-cancel)))))))

(ert-deftest cf-jank-jsonrpc-pending-lifecycle ()
  (require 'jsonrpc)
  (let ((jank-profiler-enabled t)
        (table (make-hash-table :test #'eql)))
    (jank-profiler-reset)
    (dolist (sync '(nil t))
      (let ((call (jsonrpc--new-pending 1 :test #'ignore #'error sync)))
        (should (equal (seq-take call 5) [1 :test ignore error nil]))
        (should (eq (null (aref call 5)) sync))
        (puthash 1 call table)
        (should (eq call (internal--jsonrpc-take 1 table 'jsonrpc-cancel)))
        (should-not (internal--jsonrpc-take 1 table 'jsonrpc-cancel))
        (should-not (aref call 5))
        (should-not (aref call 6))))
    (should (equal (mapcar (lambda (e) (aref e 3)) (jank-profiler-events))
                   '(jsonrpc-cancel)))))

(ert-deftest cf-jank-jsonrpc-ticket-validation ()
  (let ((jank-profiler-enabled t))
    (jank-profiler-reset)
    (dolist (bad '(nil [0] [0 0 0 0 0 0 0 0]))
      (should-error (internal--jank-request-start bad))
      (should-error (internal--jank-request-end bad 'jsonrpc-reply)))
    (let ((call (make-vector 7 nil)))
      (internal--jank-request-start call)
      (dolist (bad (list -1 (ash 1 64) "text"))
        (dolist (slot '(5 6))
          (let ((invalid (copy-sequence call)))
            (aset invalid slot bad)
            (should-error (internal--jank-request-end invalid 'jsonrpc-reply))
            (should-not (aref invalid 5)))))
      (internal--jank-request-end (vector nil nil nil nil nil (1- (ash 1 64)) 0)
                                  'jsonrpc-reply)
      (aset call 6 (1- (ash 1 64)))
      (internal--jank-request-end call 'jsonrpc-reply)
      (should-not (assq 'jsonrpc-reply (jank-profiler-summary))))))

(ert-deftest cf-jank-jsonrpc-pending ()
  (require 'jsonrpc)
  (let ((conn (make-instance 'jsonrpc-connection :name "pending"
                             :events-buffer-config '(:size 0)))
        (jank-profiler-enabled t)
        (received 0) ids expired)
    (cl-letf (((symbol-function 'jsonrpc-connection-send) #'ignore))
      (jank-profiler-reset)
      (dotimes (n 512)
        (let ((expected n))
          (push (car (jsonrpc-async-request
                      conn :test nil :timeout nil
                      :success-fn (lambda (value)
                                    (should (= value expected))
                                    (cl-incf received))))
                ids)))
      (should (= (jsonrpc-continuation-count conn) 512))
      (garbage-collect)
      (cl-loop for id in (nreverse ids) for i from 0
               do (jsonrpc-connection-receive conn (list :id id :result i)))
      (should (= 512 received))
      (should (zerop (jsonrpc-continuation-count conn)))
      (let* ((request (jsonrpc-async-request
                       conn :test nil :timeout 0.01
                       :timeout-fn (lambda () (setq expired t))))
             (id (car request)))
        (jsonrpc-forget-pending-continuations conn)
        (should-not (memq (cadr request) timer-list))
        (jsonrpc-connection-receive conn (list :id id :result nil))
        (sit-for 0.03)
        (should-not expired)
        (should (zerop (jsonrpc-continuation-count conn))))
      (cl-letf (((symbol-function 'jsonrpc-connection-send)
                 (lambda (&rest _) (error "send failed"))))
        (should-error (jsonrpc-async-request conn :test nil :timeout 1))
        (should (zerop (jsonrpc-continuation-count conn)))))))

(ert-deftest cf-jank-jsonrpc-forget-during-sync ()
  (require 'jsonrpc)
  (let ((conn (make-instance 'jsonrpc-connection :name "waiting"
                             :events-buffer-config '(:size 0))))
    (cl-letf (((symbol-function 'jsonrpc-connection-send)
               (lambda (connection &rest args)
                 (let ((id (plist-get args :id)))
                   (run-at-time 0 nil
                                (lambda ()
                                  (jsonrpc-forget-pending-continuations connection)
                                  (jsonrpc-connection-receive
                                   connection (list :id id :result 42))))))))
      (with-timeout (2 (ert-fail "Synchronous caller lost its continuation"))
        (should (= 42 (jsonrpc-request conn :test nil :timeout 1))))
      (should (zerop (jsonrpc-continuation-count conn))))))

(ert-deftest cf-jank-completion-cursor ()
  (let ((jank-profiler-enabled t)
        (gc-cons-threshold most-positive-fixnum)
        middle)
    (jank-profiler-reset)
    (let ((start (aref (jank-profiler-read) 0)))
      (jank-profiler-call 'eglot
                          (lambda ()
                            (jank-profiler-call 'lsp #'ignore)
                            (setq middle (jank-profiler-read start))))
      (let* ((end (jank-profiler-read (aref middle 0)))
             (parent (car (aref end 2))))
        (should (eq (aref parent 3) 'eglot))
        (should (= (aref parent 0) (aref (car (aref middle 2)) 1)))
        (should (equal (aref (jank-profiler-read start) 2) (jank-profiler-events)))
        (should-not (aref (jank-profiler-read (aref end 0)) 2))
        (dotimes (_ 4100) (jank-profiler-call 'lsp #'ignore))
        (let ((wrapped (jank-profiler-read (aref end 0))))
          (should (= (aref wrapped 1) 4))
          (should (= (length (aref wrapped 2)) 4096)))
        (jank-profiler-reset)
        (let ((reset (jank-profiler-read start)))
          (should (= (aref reset 1) 4102))
          (should-not (aref reset 2))
          (should-error (jank-profiler-read (1+ (aref reset 0))))
          (should-error (jank-profiler-read -1)))))))

(ert-deftest cf-jank-flat-reader ()
  (let ((jank-profiler-enabled t)
        (gc-cons-threshold most-positive-fixnum)
        (ring (make-vector 32768 nil))
        (data (make-vector 26 'guard))
        middle)
    (jank-profiler-reset)
    (let ((start (aref (jank-profiler-read) 0)))
      (jank-profiler-call 'eglot
                          (lambda ()
                            (jank-profiler-call 'lsp #'ignore)
                            (setq middle (jank-profiler-read-into start data 1))))
      (should (equal middle (vector (1+ start) 0 1)))
      (let ((end (jank-profiler-read-into (aref middle 0) data 2)))
        (should (equal end (vector (+ start 2) 0 1)))
        (should (equal (seq-subseq data 8 24) (apply #'vconcat (jank-profiler-events))))
        (should (eq (aref data 7) 'guard))
        (should (eq (aref data 24) 'guard))
        (should (equal (jank-profiler-read-into (aref end 0) data 3)
                       (vector (+ start 2) 0 0)))
        (let ((saved (copy-sequence data)) (jank-profiler-enabled nil))
          (dolist (offset '(-1 2 4 1.5))
            (should-error (jank-profiler-read-into start data offset)))
          (should-error (jank-profiler-read-into nil nil))
          (should-error (jank-profiler-read-into nil (make-vector 15 nil)))
          (should-error (jank-profiler-read-into (+ start 3) data))
          (should (equal data saved)))
        (dotimes (_ 4100) (jank-profiler-call 'lsp #'ignore))
        (let ((jank-profiler-enabled nil))
          (should (equal (jank-profiler-read-into start ring)
                         (vector (+ start 4102) 6 4096)))
          (should (equal (jank-profiler-read-into nil ring)
                         (vector (+ start 4102) 0 4096)))
          (cl-loop for e in (jank-profiler-events) for i from 0 by 8
                   do (unless (equal e (seq-subseq ring i (+ i 8)))
                        (ert-fail (list i e)))))
        (jank-profiler-reset)
        (should (equal (jank-profiler-read-into start [])
                       (vector (+ start 4102) 4102 0)))))))

(ert-deftest cf-jank-treesit-session ()
  (let* ((session '(:by-kind ((treesit-submit :count 11 :main-self-ms 0.25)
                              (treesit-used :count 4) (treesit-late :count 2)
                              (treesit-abandoned :count 1) (treesit-failed :count 1)
                              (treesit-stale :count 2)
                              (treesit-worker :count 8 :p95-upper 12.0)
                              (treesit-dispose :count 8 :main-self-ms 0.75)
                              (treesit-sync :count 5 :main-self-ms 8.0))))
         (stats (jank-profiler-treesit-session session)))
    (should (= 40.0 (plist-get stats :used-percent)))
    (should (= 1 (plist-get stats :unresolved)))
    (should (= 9.0 (plist-get stats :main-ms)))
    (should (= 12.0 (plist-get stats :worker-p95-upper)))
    (should-not (plist-get (jank-profiler-treesit-session '(:by-kind nil))
                           :used-percent))
    (dolist (kind '(treesit-worker treesit-used treesit-late treesit-stale
                    treesit-failed treesit-abandoned))
      (should-not (jank-profiler-breakdown kind (list (vector 1 0 0 kind 0 200 0 0)))))))

(ert-deftest cf-jank-session ()
  (let ((jank-profiler-enabled t)
        (gc-cons-threshold most-positive-fixnum))
    (jank-profiler-reset)
    (jank-profiler-call 'eglot #'jank-profiler-call 'lsp #'ignore)
    (let* ((initial (jank-profiler-events))
           (row (alist-get 'eglot (plist-get (jank-profiler-session) :by-kind))))
      (should (= (plist-get row :main-self-ms) (/ (aref (cadr initial) 6) 1e6)))
      (should (= (plist-get row :peak-ms) (/ (aref (cadr initial) 5) 1e6)))
      (should (= (plist-get row :peak-id) (aref (cadr initial) 0)))
      (should (= (plist-get row :ge8330us) (if (>= (aref (cadr initial) 5) 8330000) 1 0)))
      (should (= (plist-get row :ge16670us) (if (>= (aref (cadr initial) 5) 16670000) 1 0)))
      (should (equal initial (jank-profiler-events)))
      (dotimes (_ 5000) (jank-profiler-call 'benchmark #'ignore))
      (let* ((before (jank-profiler-read))
             (session (jank-profiler-session))
             (stats (plist-get session :by-kind)))
        (should (= 5002 (plist-get session :completed)))
        (should (= 4096 (plist-get session :retained)))
        (should (= 906 (plist-get session :evicted)))
        (should (zerop (plist-get session :depth-drops)))
        (should (= 5000 (plist-get (alist-get 'benchmark stats) :count)))
        (should (equal row (alist-get 'eglot stats)))
        (should (equal session (jank-profiler-session)))
        (should (equal before (jank-profiler-read)))
        (with-temp-buffer
          (cf-emacs--refresh-jank)
          (should (search-forward "5002 events    906 evicted" nil t))))
      (jank-profiler-reset)
      (should (equal (jank-profiler-session)
                     '(:completed 0 :retained 0 :evicted 0 :depth-drops 0 :by-kind nil)))
      (should (= (plist-get row :count) 1)))))

(ert-deftest cf-jank-raw-views ()
  (let ((jank-profiler-enabled t))
    (jank-profiler-reset)
    (dolist (text '("a中" "🙂中"))
      (with-temp-buffer
        (insert text)
        (should (internal--buffer-view-deferred-p))
        (save-restriction
          (narrow-to-region 1 2)
          (internal--materialize-buffer-view)
          ;; An already populated view costs no additional copy.
          (internal--materialize-buffer-view))))
    (let ((jank-profiler-enabled nil))
      (with-temp-buffer
        (insert "ignored")
        (internal--materialize-buffer-view)))
    (dotimes (_ 4100) (jank-profiler-call 'benchmark #'ignore))
    (let* ((session (jank-profiler-session))
           (row (alist-get 'rope-materialize (plist-get session :by-kind))))
      (should (= 2 (plist-get row :count)))
      (should (equal '((explicit 2 11 7)) (plist-get row :copies)))
      (with-temp-buffer
        (cf-emacs--insert-jank-session session)
        (should (string-match-p "explicit +2 copies +11 bytes +largest 7 bytes"
                                (buffer-string)))))
    (jank-profiler-reset)
    (with-temp-buffer
      (insert "a")
      (internal--materialize-buffer-view))
    (should (equal '((explicit 1 1 1))
                   (plist-get (alist-get 'rope-materialize
                                         (plist-get (jank-profiler-session) :by-kind))
                              :copies)))))

(ert-deftest cf-jank-input-session ()
  (let ((jank-profiler-enabled t)
        (overriding-terminal-local-map (make-sparse-keymap)))
    (define-key overriding-terminal-local-map "x" #'ignore)
    (jank-profiler-reset)
    (execute-kbd-macro "x" 3)
    (dotimes (_ 4100) (jank-profiler-call 'benchmark #'ignore))
    (let ((before (jank-profiler-read))
          (stats (jank-profiler-input-session)))
      (should (= (plist-get stats :inputs) 3 (plist-get stats :no-offer)))
      (should-not (plist-get stats :display-ms))
      (should (equal before (jank-profiler-read))))
    (jank-profiler-reset)
    (should (zerop (plist-get (jank-profiler-input-session) :inputs))))
  (cl-letf (((symbol-function 'internal--jank-input-session)
             (lambda () [9 8 1 1 2 1 1
                         [2 33000000 15 10 8000000 33000000 33000000 2 1 1 1 1 0]
                         [1 35000000 15 10 35000000 35000000 35000000 1 1 1 1 1 0]])))
    (let* ((stats (jank-profiler-input-session))
           (row (plist-get stats :display-ms)))
      (should (= 33.0 (plist-get row :p95-upper)))
      (should (= 15 (plist-get row :peak-frame)))
      (should (= 1 (plist-get row :ge8330us)))
      (with-temp-buffer
        (cf-emacs--insert-input-session stats)
        (goto-char (point-min))
        (should (search-forward "2 coalesced only    1 skipped only" nil t))
        (should (search-forward "P95 ≤33.00" nil t))
        (should (search-forward "peak 35.000 ms (frame 15)" nil t))))))

(ert-deftest cf-jank-metal-session-report ()
  (let ((session (list :completed 10000 :evicted 5904 :depth-drops 0
                       :by-kind '((metal-offer :count 24 :main-self-ms 0)
                                 (metal-skipped :count 4 :main-self-ms 0)))))
    (with-temp-buffer
      (cf-emacs--insert-jank-session session)
      (goto-char (point-min))
      (should (search-forward "No timed draw-to-display samples." nil t)))
    (push '(metal-draw-display :count 20 :main-self-ms 0 :p95-upper 8.388
                               :ge8330us 1 :ge16670us 0)
          (plist-get session :by-kind))
    (with-temp-buffer
      (cf-emacs--insert-jank-session session)
      (goto-char (point-min))
      (should (search-forward "24 offers    4 skipped" nil t))
      (should (re-search-forward "metal-draw-display +20 +8[.]388 +1 +0" nil t)))))

(ert-deftest cf-jank-session-report ()
  (with-temp-buffer
    (cf-emacs--insert-jank-session
     '(:completed 10000 :evicted 5904 :depth-drops 3
       :by-kind ((command :count 9999 :main-self-ms 112.25 :p95-upper 0.0002
                          :p99-upper 1.203 :peak-ms 102 :ge8 4 :ge16 3 :ge33 2 :ge100 1)
                 (metal-display :count 1 :main-self-ms 0))))
    (let ((text (buffer-string)))
      (should (string-match-p "3 depth drops" text))
      (should (string-match-p "<0\\.001" text))
      (should (string-match-p "≥8 ms 4    ≥16 ms 3    ≥33 ms 2    ≥100 ms 1" text))
      (should-not (string-match-p "metal-display" text)))))

(ert-deftest cf-jank-buckets ()
  (let ((samples (mapcar (lambda (ms) (vector 0 0 0 'command 0 (* ms 1000000)))
                         '(7 8 16 33 100))))
    (should (equal (jank-profiler-summary samples)
                   '((command :count 5 :p50 16.0 :p95 100.0 :p99 100.0
                              :ge8 4 :ge16 3 :ge33 2 :ge100 1))))))

(ert-deftest cf-command-jank ()
  (should (cf-emacs-capability-p 'command-jank))
  (should-not (cf-emacs-capability-p 'unknown))
  (command-jank-samples t)
  (let ((command-jank-threshold 1)
        (overriding-terminal-local-map (make-sparse-keymap)))
    (define-key overriding-terminal-local-map "x" #'cf-test-slow)
    (execute-kbd-macro "x" 66)
    (garbage-collect)
    (let ((events (command-jank-samples t)))
      (should (= 64 (length events)))
      (should (eq 'cf-test-slow (caar events)))
      (should (>= (cdar events) 1)))
    (let ((command-jank-threshold 0))
      (execute-kbd-macro "x"))
    (should-not (command-jank-samples))))

(ert-deftest cf-edit-validation ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "abcdef")
    (let ((snapshot (cf-emacs-buffer-snapshot)))
      (dolist (bad '(nil [[0 1 "ok"] [0 2 "overlap"]] [[0 7 "outside"]]
                     [[-1 0 ""]] [[1 1 1]] [[0 1.5 ""]] [[0 1 "x" 2]]))
        (should-error (cf-emacs-apply-edits snapshot bad)))
      (narrow-to-region 2 7)
      (should-error (cf-emacs-apply-edits snapshot []))
      (widen)
      (put-text-property 1 2 'read-only t)
      (should-error (cf-emacs-apply-edits snapshot [[0 1 "x"] [4 5 "y"]])
                    :type 'text-read-only)
      (should (equal (buffer-string) "abcdef")))))

(ert-deftest cf-edit-offsets-and-undo ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "A😀中B")
    (narrow-to-region 2 4)
    (cf-emacs-apply-edits (cf-emacs-buffer-snapshot) [[0 1 "hi"] [2 2 "!"]])
    (widen)
    (should (equal (buffer-string) "Ahi中!B"))
    (undo-only 1)
    (should (equal (buffer-string) "A😀中B"))))

(defun cf-test-wait-check (proc)
  (with-timeout (5 (ert-fail "Check timed out"))
    (while cf-emacs-review--process (accept-process-output proc 0.05)))
  (cf-emacs-review-check-status))

(defun cf-test-run-peer-script (script buffers &optional during resources)
  (let* (answers
         (job (cf-emacs-chez-peer script buffers (lambda (r) (push r answers)) resources)))
    (unwind-protect
        (progn
          (when during (funcall during))
          (with-timeout (5 (ert-fail "Chez peer timed out"))
            (while (not answers) (accept-process-output nil 0.01)))
          (should (= 1 (length answers)))
          (should-not (process-live-p job))
          (should (vectorp (car answers)))
          (car answers))
      (when (process-live-p job) (delete-process job)))))

(ert-deftest cf-chez-peer-cursor-lines ()
  (should (cf-emacs-capability-p 'chez-peer))
  (let ((script (expand-file-name "trim-cursor.ss" (file-name-directory cf-test-script))))
    (with-temp-buffer
      (insert "前" "😀" (make-string 17000 ?\s) "\t\r\n残  \n後")
      (narrow-to-region 2 (1- (point-max)))
      (goto-char 2)
      (buffer-enable-undo)
      (let ((first (current-buffer)) (original (buffer-string)))
        (with-temp-buffer
          (insert "abc\n")
          (let ((replies (cf-test-run-peer-script script (vector first (current-buffer)))))
            (unwind-protect
                (progn
                  (should (equal 0 (aref replies 1)))
                  (should (equal "abc\n" (buffer-string)))
                  (should (equal original (with-current-buffer first (buffer-string))))
                  (with-current-buffer (aref replies 0)
                    (should (equal "😀\r\n残  \n"
                                   (cf-emacs-snapshot-text (cf-emacs-review-snapshot))))
                    (should (= 1 (cf-emacs-review-apply)))))
              (when (buffer-live-p (aref replies 0)) (kill-buffer (aref replies 0))))))
        (should (equal "😀\r\n残  \n" (buffer-string)))
        (undo-only 1)
        (should (equal original (buffer-string)))
        (widen)
        (should (equal (concat "前" original "後") (buffer-string)))
        (should (internal--buffer-view-deferred-p))))
    (with-temp-buffer
      (insert "漢  ")
      (buffer-enable-undo)
      (let ((reply (cf-test-run-peer-script script nil (lambda () (insert "新")))))
        (should (equal reply [(error "Stale buffer snapshot")]))
        (should (equal "漢  新" (buffer-string)))))))

(ert-deftest cf-chez-peer-reply-framing ()
  (let ((script (expand-file-name "trim-cursor.ss" (file-name-directory cf-test-script)))
        (coding-system-for-write 'no-conversion)
        (coding-system-for-read 'no-conversion))
    (dolist (bytes (list "[1,[]]\n" "[0,[]]" (concat (make-string 65536 ?x) "\n")
                         "[0,[[0,0,0,0,\"\\ud800\"]]]\n"
                         (concat "[0,[[0,0,0,0,\"" (unibyte-string 255) "\"]]]\n")))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (should-not (zerop (call-process-region bytes nil (cf-emacs--chez)
                                                nil '(t nil) nil "--script" script)))
        ;; No batch may be sent after rejecting the handshake.
        (should (equal "[0,\"hello\",2]\n" (buffer-string)))))))

(ert-deftest cf-chez-peer-resources ()
  (require 'cf-emacs-peer)
  (let* ((script (make-temp-file "chez-resources-" nil ".ss"))
         (log (generate-new-buffer " *peer-log*"))
         (job (make-process :name "peer-result" :command '("sh" "-c" "printf ok; exit 7")
                            :buffer log :connection-type 'pipe :noquery t :sentinel #'ignore)))
    (unwind-protect
        (save-window-excursion
          (with-timeout (5 (ert-fail "Missing job output"))
            (while (process-live-p job) (accept-process-output job 0.01)))
          (with-temp-file script
            (insert "(import (chezscheme))\n"
                    (format "(library-directories (list %S))\n" (file-name-directory cf-test-script))
                    "(import (cf peer))\n"
                    "(define (one view op . args)
                       (vector-ref (peer-round (apply vector view op args)) 0))
                     (define views (peer-connect))
                     (define a (vector-ref views 0))
                     (define b (vector-ref views 1))
                     (assert (equal? (peer-value (one a 'services)) '#(\"window\" \"process\" \"file\")))
                     (assert (equal? (peer-value (one b 'services)) '#()))
                     (assert (equal? (peer-error (one b 'window)) \"invalid\"))
                     (assert (equal? (peer-error (one b 'file-read 0 1)) \"invalid\"))
                     (assert (equal? (peer-error (one b 'process-read 0 1)) \"invalid\"))
                     (assert (= (vector-ref (peer-value (one a 'window)) 1) 1))
                     (assert (equal? (peer-value (one a 'process)) '#(\"exit\" 7 2)))
                     (assert (equal? (peer-value (one a 'file)) '#(8193 2)))
                     (define batch (peer-round (vector a 'file-read 0 8192) (vector b 'read 0 1)))
                     (assert (= 8192 (string-length (peer-value (vector-ref batch 0)))))
                     (assert (equal? (peer-error (vector-ref batch 1)) \"invalid\"))
                     (assert (equal? (peer-error (one a 'file-read 0 8193)) \"invalid\"))
                     (define text (string-append (peer-value (one a 'process-read 0 2))
                                                 (peer-value (one a 'file-read 8192 8193))))
                     (peer-round (vector a 'submit (vector (vector 0 1 text)))
                                 (vector b 'discard))\n"))
          (with-temp-buffer
            (set-window-buffer (selected-window) (current-buffer))
            (insert "A")
            (buffer-enable-undo)
            (let* ((file (cf-emacs-snapshot-branch
                          (cf-emacs-buffer-snapshot)
                          (vector (vector 0 1 (concat (make-string 8191 ?x) "\n中")))))
                   (grant (cf-emacs-peer-resources :window (selected-window) :file file :process job))
                   (result (cf-test-run-peer-script
                            script (make-vector 2 (current-buffer))
                            (lambda () (kill-buffer log)) (vector grant nil)))
                   (review (aref result 0)))
              (unwind-protect
                  (progn
                    (should (eq :discarded (aref result 1)))
                    (should (equal "A" (buffer-string)))
                    (with-current-buffer review (should (= 1 (cf-emacs-review-apply))))
                    (should (equal "ok中" (buffer-string)))
                    (undo-only 1)
                    (should (equal "A" (buffer-string))))
                (when (buffer-live-p review) (kill-buffer review))))))
      (when (process-live-p job) (delete-process job))
      (when (buffer-live-p log) (kill-buffer log))
      (delete-file script))))

(ert-deftest cf-chez-peer-versioned-rounds ()
  (let ((script (make-temp-file "chez-rounds-" nil ".ss")))
    (unwind-protect
        (progn
          (with-temp-file script
            (insert "(import (chezscheme))\n"
                    (format "(library-directories (list %S))\n" (file-name-directory cf-test-script))
                    "(import (cf peer))\n"
                    "(define (one view op . args)
                       (vector-ref (peer-round (apply vector view op args)) 0))
                     (define views (peer-connect))
                     (define orig (vector-ref views 0))
                     (define moved (one orig 'move 1))
                     (assert (= (peer-cursor moved) (peer-revision moved) 1))
                     (assert (equal? (peer-error (one orig 'edit '#(#(0 1 \"bad\")))) \"stale\"))
                     (assert (equal? (peer-error (one moved 'read 0 999)) \"invalid\"))
                     (assert (equal? (peer-value (one moved 'utf16-position 2)) '#(0 3)))
                     (assert (= (peer-value (one moved 'utf16-at 0 3)) 2))
                     (assert (equal? (peer-error (one moved 'utf16-at 0 2)) \"invalid\"))
                     (assert (= (peer-value (one moved 'utf16-at 1 0)) 4))
                     (define text (peer-value (one moved 'read 0 (peer-size moved))))
                     (assert (equal? text (string #\\xFEFF #\\x20000 #\\tab #\\newline
                                                  #\\x0 #\\x22 #\\x5c #\\x1f)))
                     (define edited (one moved 'edit (vector (vector 0 1 text))))
                     (assert (= (peer-revision edited) 2))
                     (assert (equal? (peer-value (one edited 'utf16-position 8)) '#(1 4)))
                     (assert (= (peer-value (one edited 'utf16-at 1 6)) 9))
                     (define replies (peer-round (vector (vector-ref views 1) 'discard)
                                                 (vector edited 'submit)))
                     (assert (= (peer-slot (vector-ref replies 0)) 1))
                     (assert (not (peer-error (vector-ref replies 1))))\n"))
          (with-temp-buffer
            (insert "\ufeff𠀀\t\n\0\"\\\x1f")
            (let* ((text (buffer-string))
                   (replies (cf-test-run-peer-script script (make-vector 2 (current-buffer)))))
              (unwind-protect
                  (progn
                    (should (eq :discarded (aref replies 1)))
                    (should (equal text (buffer-string)))
                    (with-current-buffer (aref replies 0)
                      (should (equal (concat text (substring text 1))
                                     (cf-emacs-snapshot-text (cf-emacs-review-snapshot))))))
                (when (buffer-live-p (aref replies 0)) (kill-buffer (aref replies 0)))))))
      (delete-file script))))

(ert-deftest cf-chez-peer-concurrency ()
  (skip-unless (cf-emacs-capability-p 'chez-lines))
  (require 'cf-emacs-peer)
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "😀  \n中\t\n")
    (goto-char 1)
    (let ((one (cf-emacs-peer-open "one"))
          (two (cf-emacs-peer-open "two"))
          first second late cancelled)
      (unwind-protect
          (progn
            (cf-emacs-peer-move two 0 4)
            (cf-emacs-peer-chez one 0 cf-test-script (lambda (r) (setq first r)) t)
            (cf-emacs-peer-chez two 1 cf-test-script (lambda (r) (setq second r)) t)
            (with-timeout (5 (ert-fail "Peer scripts timed out"))
              (while (not (and first second)) (accept-process-output nil 0.05)))
            (should (equal first 1))
            (should (equal second 2))
            (should (equal "😀\n中\t\n" (cf-emacs-snapshot-text (cf-emacs-peer-snapshot one))))
            (should (equal "😀  \n中\n" (cf-emacs-snapshot-text (cf-emacs-peer-snapshot two))))
            (cf-emacs-peer-chez one 1 cf-test-script (lambda (r) (setq late r)))
            (cf-emacs-peer-move one 1 2)
            (with-timeout (5 (ert-fail "Late script timed out"))
              (while (not late) (accept-process-output nil 0.05)))
            (should (equal late '(user-error "Stale peer revision")))
            (should (= 2 (cf-emacs-peer-revision one)))
            (should (equal "😀\n中\t\n" (cf-emacs-snapshot-text (cf-emacs-peer-snapshot one))))
            (let ((proc (cf-emacs-peer-chez two 2 cf-test-script
                                            (lambda (r) (push r cancelled)))))
              (should-error (cf-emacs-chez-cancel proc) :type 'user-error)
              (cf-emacs-peer-close two)
              (should-not (process-live-p proc))
              (should (= 1 (length cancelled)))
              (should (eq 'error (caar cancelled))))
            (should (= 1 (point)))
            (should (equal "😀  \n中\t\n" (buffer-string))))
        (cf-emacs-peer-close one)
        (cf-emacs-peer-close two)))))

(ert-deftest cf-chez-review-check ()
  (skip-unless (and (cf-emacs-capability-p 'snapshot-check)
                    (cf-emacs-capability-p 'chez-snapshot)))
  (require 'cf-emacs-review)
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "😀 \r\n中\t\n")
    (let* ((source (current-buffer))
           (command (list (cf-emacs--chez) "--script"
                          (expand-file-name "check-whitespace.ss"
                                            (file-name-directory cf-test-script))))
           (review (cf-emacs-review-edits (cf-emacs-buffer-snapshot)
                                          [[1 2 ""] [5 6 ""]])))
      (unwind-protect
          (progn
            (with-current-buffer review
              (should-error (cf-emacs-review-apply t) :type 'user-error)
              (cf-emacs-review-next)
              (cf-emacs-review-toggle)
              (should (eq 'failed (cf-test-wait-check (cf-emacs-review-check command))))
              (should (equal 1 (plist-get cf-emacs-review--result :exit)))
              (should (string-match-p "Line 2 has trailing whitespace"
                                      (plist-get cf-emacs-review--result :output)))
              (save-window-excursion
                (cf-emacs-review-check-output)
                (with-current-buffer "*Snapshot Check*"
                  (should (string-match-p "Line 2 has trailing whitespace" (buffer-string)))
                  (kill-buffer (current-buffer))))
              (should-error (cf-emacs-review-apply t) :type 'user-error)
              (cf-emacs-review-toggle)
              (should (eq 'unchecked (cf-emacs-review-check-status)))
              (should (eq 'passed (cf-test-wait-check (cf-emacs-review-check command))))
              (should (equal "No trailing whitespace.\n"
                             (plist-get cf-emacs-review--result :output)))
              (cf-emacs-review-toggle)
              (cf-emacs-review-toggle)
              (should-error (cf-emacs-review-apply t) :type 'user-error)
              (should (eq 'passed (cf-test-wait-check (cf-emacs-review-check command))))
              (should (equal (with-current-buffer source (buffer-string)) "😀 \r\n中\t\n"))
              (should (= 2 (cf-emacs-review-apply t))))
            (should (equal (buffer-string) "😀\r\n中\n"))
            (undo-only 1)
            (should (equal (buffer-string) "😀 \r\n中\t\n")))
        (when (buffer-live-p review) (kill-buffer review))))))

(ert-deftest cf-review-check-cancellation ()
  (skip-unless (cf-emacs-capability-p 'snapshot-check))
  (require 'cf-emacs-review)
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "abc")
    (let ((source (current-buffer))
          (review (cf-emacs-review-edits (cf-emacs-buffer-snapshot) [[0 1 "x"]])))
      (unwind-protect
          (with-current-buffer review
            (dolist (action '(toggle cancel replace))
              (let ((slow (cf-emacs-review-check '("sleep" "20"))))
                (should (eq 'running (cf-emacs-review-check-status)))
                (should-error (cf-emacs-review-apply t) :type 'user-error)
                (pcase action
                  ('toggle (cf-emacs-review-toggle))
                  ('cancel (cf-emacs-review-cancel-check))
                  ('replace
                   (should (eq 'passed (cf-test-wait-check (cf-emacs-review-check '("cat")))))
                   (should (equal (plist-get cf-emacs-review--result :output) "abc"))))
                (should-not (process-live-p slow))
                (unless (eq action 'replace)
                  (should (eq 'unchecked (cf-emacs-review-check-status))))))
            (let ((proc (cf-emacs-review-check '("cat"))))
              (with-current-buffer source (insert "updated"))
              (should (eq 'stale (cf-test-wait-check proc)))
              (should-error (cf-emacs-review-apply t) :type 'user-error)
              (should-error (cf-emacs-review-check '("cat")) :type 'user-error)))
        (when (buffer-live-p review) (kill-buffer review))))
    (let* ((review (cf-emacs-review-edits (cf-emacs-buffer-snapshot) [[0 1 "y"]]))
           (proc (with-current-buffer review (cf-emacs-review-check '("sleep" "20")))))
      (kill-buffer review)
      (should-not (process-live-p proc)))))

(ert-deftest cf-process-exit-with-readable-stderr ()
  (skip-unless (executable-find "sh"))
  (with-temp-buffer
    (let* (calls
           (err (make-pipe-process :name "cf-stderr" :noquery t
                                   :filter #'ignore :sentinel #'ignore))
           (proc (make-process
                  :name "cf-writer" :command '("sh" "-c" "printf out; printf err >&2")
                  :buffer (current-buffer) :connection-type 'pipe :stderr err :noquery t
                  :sentinel (lambda (p _msg)
                              (push (list (process-status p)
                                          (with-current-buffer (process-buffer p)
                                            (buffer-string)))
                                    calls)))))
      (unwind-protect
          (progn
            ;; Let SIGCHLD arrive without draining either pipe first.
            (let ((deadline (+ 2 (float-time))))
              (while (and (eq (process-status proc) 'run)
                          (< (float-time) deadline))))
            (should (eq (process-status proc) 'exit))
            (should-not calls)
            (dotimes (_ 3) (accept-process-output proc 0.01))
            (should (equal calls '((exit "out")))))
        (delete-process proc)
        (delete-process err)))))

(ert-deftest cf-snapshot-check-pipe ()
  (skip-unless (cf-emacs-capability-p 'snapshot-check))
  (require 'cf-emacs-check)
  (let* ((base (with-temp-buffer
                 (insert (make-string 1000000 ?😀))
                 (cf-emacs-buffer-snapshot)))
         (candidate (cf-emacs-snapshot-branch base [[0 1 "中\0\r\n"]])))
    (dolist (cmd '(("cat") ("true")))
      (let* (results
             (before (nth 4 (memory-use-counts)))
             (proc (cf-emacs-snapshot-check
                    candidate cmd (lambda (p r) (push (cons p r) results)))))
        (unwind-protect
            (progn
              (should (< (- (nth 4 (memory-use-counts)) before) 1000000))
              (garbage-collect)
              (with-timeout (5 (ert-fail "No result"))
                (while (not results) (accept-process-output proc 0.05)))
              (should (= 1 (length results)))
              (should (eq proc (caar results)))
              (let ((result (cdar results)))
                (if (equal (car cmd) "true")
                    (should (eq 'incomplete (plist-get result :status)))
                  (should (eq 'passed (plist-get result :status)))
                  (should (plist-get result :truncated))
                  (should (equal (cf-emacs-snapshot-text candidate 0 8192)
                                 (plist-get result :output))))))
          (when (process-live-p proc) (delete-process proc)))))
    (should-error (cf-emacs-snapshot-check candidate nil #'ignore) :type 'user-error)
    (let ((default-directory "/ssh:example.invalid:/"))
      (should-error (cf-emacs-snapshot-check candidate '("cat") #'ignore)
                    :type 'user-error))))

(ert-deftest cf-review-frozen-preview ()
  (require 'cf-emacs-review)
  (save-window-excursion
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "abc\n")
      (undo-boundary)
      (let* ((source (current-buffer))
             (undo buffer-undo-list)
             (review (cf-emacs-review-edits
                      (cf-emacs-buffer-snapshot) [[0 1 "中😀"] [2 3 "Z"]]))
             preview)
        (unwind-protect
            (progn
              (switch-to-buffer review)
              (execute-kbd-macro (kbd "n v"))
              (setq preview (current-buffer))
              (should (derived-mode-p 'cf-emacs-preview-mode))
              (should buffer-read-only)
              (should-not buffer-file-name)
              (should (equal (buffer-string) "中😀bZ\n"))
              (should (= (point) 4))
              (with-current-buffer review
                (cf-emacs-review-toggle)
                (should (equal (cf-emacs-snapshot-text (cf-emacs-review-snapshot))
                               "中😀bc\n")))
              (should (equal (buffer-string) "中😀bZ\n"))
              (execute-kbd-macro "q")
              (should-not (buffer-live-p preview))
              (should (eq (current-buffer) review))
              (with-current-buffer source
                (should (eq undo buffer-undo-list))
                (insert "new"))
              (should (equal (cf-emacs-snapshot-text (cf-emacs-review-snapshot))
                             "中😀bc\n"))
              (should-error (cf-emacs-review-apply))
              (should (equal (with-current-buffer source (buffer-string)) "abc\nnew")))
          (when (and (buffer-live-p preview) (not (eq preview source))) (kill-buffer preview))
          (when (buffer-live-p review) (kill-buffer review)))))))

(ert-deftest cf-review-shared-fragments ()
  (require 'cf-emacs-review)
  (with-temp-buffer
    (insert "abc")
    (buffer-enable-undo)
    (let* ((part (with-temp-buffer
                   (insert (make-string 100000 ?漢))
                   (cf-emacs-snapshot-fragment (cf-emacs-buffer-snapshot))))
           (review (cf-emacs-review-edits
                    (cf-emacs-buffer-snapshot)
                    (vector (vector 0 1 part) [1 2 "!"] (vector 2 3 part))))
           preview)
      (unwind-protect
          (progn
            (with-current-buffer review
              (should (< (buffer-size) 1200))
              (should (search-forward "chars omitted"))
              (cf-emacs-review-next)
              (cl-letf (((symbol-function 'pop-to-buffer-same-window) #'identity))
                (setq preview (cf-emacs-review-preview)))
              (with-current-buffer preview
                (should (= (point) 100001))
                (should (= (char-after) ?!)))
              (cf-emacs-review-toggle)
              (should (= 2 (cf-emacs-review-apply))))
            (should (= (buffer-size) 200001))
            (should (= (char-after 100001) ?b))
            (undo-only 1)
            (should (equal (buffer-string) "abc")))
        (when (buffer-live-p review) (kill-buffer review))
        (when (buffer-live-p preview) (kill-buffer preview))))))

(ert-deftest cf-review-independent-selections ()
  (require 'cf-emacs-review)
  (should (cf-emacs-capability-p 'edit-review))
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "X😀中\nZ")
    (narrow-to-region 2 5)
    (let* ((snapshot (cf-emacs-buffer-snapshot))
           (text (copy-sequence "ok"))
           (edits (vector (vector 0 1 text) [1 2 "NO"] [3 3 "!"] [3 3 "?"]))
           (review (cf-emacs-review-edits snapshot edits)))
      (unwind-protect
          (progn
            (aset text 0 ?z)
            (aset edits 1 nil)
            (should (equal 0 (cf-emacs-review-edits snapshot [])))
            (should-error (cf-emacs-review-edits snapshot [[0 2 ""] [1 1 ""]]))
            (with-current-buffer review
              (should buffer-read-only)
              (should (search-forward "😀中\\n" nil t))
              (cf-emacs-review-next)
              (cf-emacs-review-toggle)
              (should (looking-at-p (regexp-quote "[ ] Line 1")))
              (cf-emacs-review-previous)
              (should (= 1 (point)))
              (should (= 3 (cf-emacs-review-apply))))
            (should-not (buffer-live-p review))
            (widen)
            (should (equal "Xok中\n!?Z" (buffer-string)))
            (undo-only 1)
            (should (equal "X😀中\nZ" (buffer-string))))
        (when (buffer-live-p review) (kill-buffer review))))))

(ert-deftest cf-review-long-fields ()
  (require 'cf-emacs-review)
  (save-window-excursion
    (with-temp-buffer
      (buffer-enable-undo)
      (let* ((source (current-buffer))
             (left (make-string 128 ?中))
             (right (make-string 128 ?😀))
             (old (concat left "old" right))
             (new (concat left "new\n" right))
             (base (concat left "base!" right))
             review detail)
        (insert "<" old ">")
        (setq review (cf-emacs-review-edits
                      (cf-emacs-buffer-snapshot)
                      (vector (vector 1 (1+ (length old)) new)) (vector base)))
        (unwind-protect
            (progn
              (switch-to-buffer review)
              (should (looking-at-p (regexp-quote "[ ] Line")))
              (save-excursion
                (dolist (n '(5 3 4))
                  (should (search-forward (format "[%d chars omitted" n) nil t)))
                (should (search-forward (concat right ">\"") nil t)))
              (should-not (string-match-p "old\\|new\\|base!" (buffer-string)))
              (let ((tick (buffer-chars-modified-tick)))
                (execute-kbd-macro "d")
                (setq detail (current-buffer))
                (should (derived-mode-p 'cf-emacs-preview-mode))
                (should buffer-read-only)
                (should (search-forward (cf-emacs-review--quote base) nil t))
                (should (search-forward (cf-emacs-review--quote (concat "<" old ">")) nil t))
                (should (search-forward (cf-emacs-review--quote (concat "<" new ">")) nil t))
                (execute-kbd-macro "q")
                (should (eq review (current-buffer)))
                (should-not (buffer-live-p detail))
                (should (= tick (buffer-chars-modified-tick))))
              (should-error (cf-emacs-review-apply) :type 'user-error)
              (cf-emacs-review-toggle)
              (should (= 1 (cf-emacs-review-apply))))
          (when (buffer-live-p detail) (kill-buffer detail))
          (when (buffer-live-p review) (kill-buffer review)))
        (with-current-buffer source
          (should (equal (buffer-string) (concat "<" new ">")))
          (undo-only 1)
          (should (equal (buffer-string) (concat "<" old ">"))))))))

(ert-deftest cf-review-pages ()
  (require 'cf-emacs-review)
  (with-temp-buffer
    (buffer-enable-undo)
    (insert (make-string 203 ?a))
    (let* ((edits (make-vector 203 nil))
           (conflicts (make-vector 203 nil))
           (label (copy-sequence "old"))
           review)
      (dotimes (i 203) (aset edits i (vector i (1+ i) "中")))
      (aset conflicts 202 label)
      (setq review (cf-emacs-review-edits (cf-emacs-buffer-snapshot) edits conflicts))
      (unwind-protect
          (progn
            (aset label 0 ?X)
            (aset conflicts 202 nil)
            (with-current-buffer review
              (should (string-match-p "1-100/203.*202 across" (cf-emacs-review--page-label)))
              (should-not (search-forward "Conflict" nil t))
              (should (equal (cf-emacs-snapshot-text (cf-emacs-review-snapshot))
                             (concat (make-string 202 ?中) "a")))
              (should-error (cf-emacs-review-previous-page) :type 'user-error)
              (should-error (cf-emacs-review-jump 204) :type 'user-error)
              (cf-emacs-review-jump 100)
              (cf-emacs-review-toggle)
              (cf-emacs-review-next)
              (should (= 100 (cf-emacs-review--index)))
              (cf-emacs-review-previous)
              (should (looking-at-p (regexp-quote "[ ] Line")))
              (cf-emacs-review-next-conflict)
              (should (= 202 (cf-emacs-review--index)))
              (should (looking-at-p (regexp-quote "[ ] Line")))
              (should (search-forward "Original text  \"old\"" nil t))
              (cf-emacs-review-toggle)
              (should-error (cf-emacs-review-next-page) :type 'user-error)
              (cf-emacs-review-previous-page)
              (cf-emacs-review-next-page)
              (should (= 3 (length cf-emacs-review--positions)))
              (cf-emacs-review-next-conflict)
              (should (looking-at-p (regexp-quote "[x] Line")))
              (cf-emacs-review-jump 1)
              (should (= 202 (cf-emacs-review-apply))))
            (should (equal (buffer-string) (concat (make-string 99 ?中) "a"
                                                   (make-string 103 ?中))))
            (undo-only 1)
            (should (equal (buffer-string) (make-string 203 ?a))))
        (when (buffer-live-p review) (kill-buffer review))))))

(ert-deftest cf-review-pages-check ()
  (require 'cf-emacs-review)
  (skip-unless (cf-emacs-capability-p 'snapshot-check))
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "text")
    (let ((review (cf-emacs-review-edits (cf-emacs-buffer-snapshot)
                                         (make-vector 101 [0 0 "x"]))))
      (unwind-protect
          (with-current-buffer review
            (let ((job (cf-emacs-review-check '("cat"))))
              (cf-emacs-review-next-page)
              (should (eq 'passed (cf-test-wait-check job)))
              (should (equal (concat (make-string 101 ?x) "text")
                             (plist-get cf-emacs-review--result :output)))
              (cf-emacs-review-previous-page)
              (should (eq 'passed (cf-emacs-review-check-status)))
              (cf-emacs-review-toggle)
              (should (eq 'unchecked (cf-emacs-review-check-status)))
              (let ((inhibit-read-only t)) (insert "tampered"))
              (should-error (cf-emacs-review-next-page) :type 'user-error)
              (should-error (cf-emacs-review-jump 101) :type 'user-error)))
        (kill-buffer review)))))

(ert-deftest cf-review-reject-modified-or-protected ()
  (require 'cf-emacs-review)
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "one")
    (let ((review (cf-emacs-review-edits (cf-emacs-buffer-snapshot) [[0 3 "two"]])))
      (unwind-protect
          (progn
            (setq buffer-read-only t)
            (with-current-buffer review
              (should-error (cf-emacs-review-apply) :type 'buffer-read-only))
            (setq buffer-read-only nil)
            (with-current-buffer review
              (cf-emacs-review-toggle)
              (should-error (cf-emacs-review-apply) :type 'user-error)
              (cf-emacs-review-toggle)
              (let ((inhibit-read-only t)) (insert "forged"))
              (should-error (cf-emacs-review-apply) :type 'user-error))
            (should (equal (buffer-string) "one")))
        (kill-buffer review)))))

(ert-deftest cf-chez-review-display ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (buffer-enable-undo)
      (insert "hi \nthere\t")
      (let* ((source (current-buffer))
             (window (selected-window))
             (proc (cf-emacs-chez-review cf-test-script))
             review)
        (unwind-protect
            (progn
              (with-timeout (5 (ert-fail "No review window"))
                (while (not (setq review
                                  (cl-find-if
                                   (lambda (buf)
                                     (and (eq (buffer-local-value 'major-mode buf)
                                              'cf-emacs-review-mode)
                                          (get-buffer-window buf)))
                                   (buffer-list))))
                  (accept-process-output proc 0.05)))
              (should (eq window (selected-window)))
              (should (eq source (window-buffer window)))
              (should (string-match-p "trim\\.ss" (buffer-name review)))
              (select-window (get-buffer-window review))
              (execute-kbd-macro (kbd "n SPC v"))
              (should (derived-mode-p 'cf-emacs-preview-mode))
              (should (equal (buffer-string) "hi\nthere\t"))
              (should (equal (with-current-buffer source (buffer-string)) "hi \nthere\t"))
              (execute-kbd-macro (kbd "q"))
              (if (cf-emacs-capability-p 'snapshot-check)
                  (progn
                    (should (eq 'passed (cf-test-wait-check (cf-emacs-review-check '("cat")))))
                    (execute-kbd-macro (kbd "C-u a")))
                (execute-kbd-macro "a"))
              (should-not (buffer-live-p review))
              (should (equal (with-current-buffer source (buffer-string)) "hi\nthere\t")))
          (when (process-live-p proc) (delete-process proc))
          (when (buffer-live-p review) (kill-buffer review)))))))

(ert-deftest cf-chez-review-concurrent ()
  (skip-unless (cf-emacs-capability-p 'chez-lines))
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "😀  \n中\t\nend ")
    (goto-char 5)
    (let* (full line
           (before buffer-undo-list)
           (one (cf-emacs-chez-review cf-test-script nil (lambda (r) (setq full r))))
           (two (cf-emacs-chez-review cf-test-script t (lambda (r) (setq line r)))))
      (unwind-protect
          (progn
            (with-timeout (5 (ert-fail "No review results"))
              (while (not (and full line)) (accept-process-output nil 0.05)))
            (should (bufferp full))
            (should (bufferp line))
            (should-not (eq full line))
            (should (eq before buffer-undo-list))
            (should (equal (buffer-string) "😀  \n中\t\nend "))
            (with-current-buffer line
              (should (looking-at-p (regexp-quote "[x] Line 2  [5, 6)")))
              (should (= 1 (cf-emacs-review-apply))))
            (with-current-buffer full
              (should (equal (should-error (cf-emacs-review-apply))
                             '(error "Stale buffer snapshot"))))
            (should (equal (buffer-string) "😀  \n中\nend "))
            (undo-only 1)
            (should (equal (buffer-string) "😀  \n中\t\nend ")))
        (dolist (proc (list one two))
          (when (process-live-p proc) (delete-process proc)))
        (dolist (buffer (list line full))
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

(ert-deftest cf-chez-round-trip ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (dolist (stale '(nil t))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "😀中  \n#.(error)\t\nlast ")
      (let* ((before (buffer-string))
             result
             (proc (cf-emacs-chez-edit cf-test-script (lambda (r) (setq result r)))))
        (when stale (insert "new"))
        (with-timeout (5 (ert-fail "Timed out"))
          (while (not result) (accept-process-output proc 0.05)))
        (if stale
            (progn
              (should (equal result '(error "Stale buffer snapshot")))
              (should (equal (buffer-string) (concat before "new"))))
          (should (equal result 3))
          (should (equal (buffer-string) "😀中\n#.(error)\nlast"))
          (undo-only 1)
          (should (equal (buffer-string) before)))))))

(ert-deftest cf-chez-narrowed-transaction ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (dolist (mode '(elisp chez stale))
    (with-temp-buffer
      (buffer-enable-undo)
      (let ((prefix (make-string 100000 ?中))
            (suffix (make-string 100000 ?😀))
            (body "😀  \n字\t"))
        (insert prefix body suffix)
        (cf-emacs-buffer-snapshot)
        (save-restriction
          (narrow-to-region (1+ (length prefix)) (+ 1 (length prefix) (length body)))
          (let ((answer
                 (if (eq mode 'elisp)
                     (cf-emacs-apply-edits (cf-emacs-buffer-snapshot)
                                           [[1 3 ""] [5 6 ""]])
                   (let* (reply
                          (proc (cf-emacs-chez-edit cf-test-script
                                                   (lambda (r) (setq reply r)))))
                     (when (eq mode 'stale)
                       (goto-char (point-max))
                       (insert "!"))
                     (with-timeout (5 (ert-fail "Chez edit timed out"))
                       (while (not reply) (accept-process-output proc 0.05)))
                     reply))))
            (if (eq mode 'stale)
                (should (equal answer '(error "Stale buffer snapshot")))
              (should (equal answer 2)))))
        (let ((expected (concat prefix (if (eq mode 'stale) (concat body "!") "😀\n字")
                                suffix)))
          (should (equal (buffer-string) expected))
          (unless (eq mode 'stale)
            (let ((root (internal--snapshot-root)))
              (should (eq root (cf-emacs--snapshot-storage (cf-emacs-buffer-snapshot))))
              (should (equal expected (internal--snapshot-copy-text root))))
            (undo-only 1)
            (should (equal (buffer-string) (concat prefix body suffix)))))))))

(ert-deftest cf-chez-indirect-transaction ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (dolist (mode '(apply stale killed))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "left  \n中😀  \nright  ")
      (let ((view (make-indirect-buffer (current-buffer) " *chez-view*"))
            (original (cf-emacs-buffer-snapshot))
            reply proc)
        (unwind-protect
            (progn
              (with-current-buffer view
                (narrow-to-region 8 13)
                (setq proc (cf-emacs-chez-edit cf-test-script
                                               (lambda (r) (setq reply r)))))
              (pcase mode
                ('stale (insert "!"))
                ('killed (kill-buffer view)))
              (garbage-collect)
              (with-timeout (5 (ert-fail "Chez view timed out"))
                (while (not reply) (accept-process-output proc 0.05)))
              (if (eq mode 'apply)
                  (progn
                    (should (equal reply 1))
                    (should (equal (buffer-string) "left  \n中😀\nright  "))
                    (undo-only 1)
                    (should (equal (buffer-string) (cf-emacs-snapshot-text original))))
                (should (consp reply))
                (should (equal (buffer-string)
                               (concat (cf-emacs-snapshot-text original)
                                       (if (eq mode 'stale) "!" ""))))))
          (when (buffer-live-p view) (kill-buffer view)))))))

(ert-deftest cf-chez-swap-during-request ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "x")
    (insert "y ")
    (let* ((source (current-buffer))
           result
           (proc (cf-emacs-chez-edit cf-test-script (lambda (r) (setq result r)))))
      (with-temp-buffer
        (buffer-enable-undo)
        (insert "abc")
        (buffer-swap-text source)
        (with-timeout (5 (ert-fail "Timed out"))
          (while (not result) (accept-process-output proc 0.05)))
        (should (equal result '(error "Stale buffer snapshot")))
        (should (equal (with-current-buffer source (buffer-string)) "abc"))))))

(ert-deftest cf-kqueue-watch-lifetime ()
  (skip-unless (featurep 'kqueue))
  (let* ((file (make-temp-file "emacs-kqueue-"))
         (first nil)
         (second nil))
    (unwind-protect
        (progn
          (setq first (kqueue-add-watch file '(write) #'ignore))
          (kqueue-rm-watch first)
          (setq second (kqueue-add-watch file '(write) #'ignore))
          (should-not (equal first second))
          (should-not (kqueue-valid-p first))
          (should-error (kqueue-rm-watch first) :type 'file-notify-error)
          (should (kqueue-valid-p second))
          ;; Bad flags signal after opening the fd.  Keep the other watch.
          (should-error (kqueue-add-watch file '(write . 1) #'ignore)
                        :type 'wrong-type-argument)
          (should (kqueue-valid-p second)))
      (dolist (id (list first second))
        (when (kqueue-valid-p id) (kqueue-rm-watch id)))
      (delete-file file))))

(ert-deftest cf-kqueue-error-cleanup ()
  (skip-unless (and (featurep 'kqueue) (eq system-type 'darwin)))
  (let ((file (make-temp-file "emacs-kqueue-")))
    (unwind-protect
        (let ((before (length (directory-files "/dev/fd"))))
          (dotimes (_ 8)
            (should-error (kqueue-add-watch file '(write . 1) #'ignore)
                          :type 'wrong-type-argument))
          (should (= before (length (directory-files "/dev/fd")))))
      (delete-file file))))

(ert-deftest cf-snapshot-unicode ()
  (dolist (c '(0 #xd7ff #xe000 #x10ffff))
    (should (equal (cf-emacs--unicode-text (string c)) (string c))))
  (dolist (c '(#xd800 #xdfff #x110000 #x3fff80))
    (should-error (cf-emacs--unicode-text (string c)) :type 'user-error)))

(ert-deftest cf-chez-literal-text ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (dolist (sample '(("" "" 0)
                    ("\ufeffX \r\n\0 \rZ " "\ufeffX\r\n\0\rZ" 3)
                    ("\ufeff\ufeff😀e\u0301\t" "\ufeff\ufeff😀e\u0301" 1)))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert (car sample))
      (let* (result
             (proc (cf-emacs-chez-edit cf-test-script (lambda (r) (setq result r)))))
        (with-timeout (5 (ert-fail "Timed out"))
          (while (not result) (accept-process-output proc 0.05)))
        (should (equal result (nth 2 sample)))
        (should (equal (buffer-string) (nth 1 sample)))))))

(ert-deftest cf-command-jank-phases ()
  (command-jank-samples t)
  (let ((command-jank-threshold 1)
        (cf-emacs--jank-buffer nil)
        (pre-command-hook (list (lambda () (sleep-for 0.004))))
        (post-command-hook (list (lambda () (garbage-collect) (sleep-for 0.004))))
        (overriding-terminal-local-map (make-sparse-keymap)))
    (define-key overriding-terminal-local-map "x" #'cf-test-slow)
    (execute-kbd-macro "x")
    (pcase-let ((`([,name ,total ,pre ,body ,post ,gcs])
                 (command-jank-samples nil t)))
      (should (eq name 'cf-test-slow))
      (should (equal (command-jank-samples) (list (cons name total))))
      (should (< (abs (- total pre body post)) 0.001))
      (should (and (> pre 0) (> body 0) (> post 0) (> gcs 0))))
    (save-window-excursion
      (unwind-protect
          (progn
            (cf-emacs-jank-report)
            (should (search-forward "cf-test-slow" nil t))
            (command-jank-samples t)
            (revert-buffer nil t)
            (should (search-forward "No samples recorded" nil t)))
        (when (buffer-live-p cf-emacs--jank-buffer)
          (kill-buffer cf-emacs--jank-buffer))))))

(ert-deftest cf-snapshot-isolation ()
  (should (cf-emacs-capability-p 'buffer-snapshot))
  (let (snapshot)
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "X" (propertize "A中😀" 'face 'bold) "Y")
      (narrow-to-region 2 5)
      (let ((buffer-read-only t))
        (setq snapshot (cf-emacs-buffer-snapshot))
        (should-error (cf-emacs-apply-edits snapshot [[0 0 "x"]])
                      :type 'buffer-read-only))
      (let ((copy (cf-emacs-snapshot-text snapshot)))
        (should-not (text-properties-at 0 copy))
        (aset copy 0 ?Z))
      (should (equal "A中😀" (cf-emacs-snapshot-text snapshot)))
      (put-text-property 2 3 'face 'italic)
      (should (cf-emacs-snapshot-current-p snapshot))
      (with-temp-buffer
        (let ((here (current-buffer)))
          (should (= 2 (cf-emacs-apply-edits snapshot [[0 1 "a"] [3 3 "!"]])))
          (should (eq here (current-buffer)))
          (should (zerop (buffer-size)))))
      (should (equal (buffer-string) "a中😀!"))
      (should-not (cf-emacs-snapshot-current-p snapshot))
      (should-error (cf-emacs-apply-edits snapshot []))
      (widen)
      (undo-only 1)
      (should (equal (buffer-string) "XA中😀Y"))
      (should-not (cf-emacs-snapshot-current-p snapshot)))
    (should-not (cf-emacs-snapshot-current-p snapshot))
    (should-error (cf-emacs-apply-edits snapshot []))
    (should (equal "A中😀" (cf-emacs-snapshot-text snapshot)))))

(ert-deftest cf-snapshot-validated-copy ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "ab")
    (let* ((snapshot (cf-emacs-buffer-snapshot))
           (text (propertize "OK" 'read-only t))
           (edits (vector (vector 0 1 text) (vector 2 2 "!")))
           (before-change-functions
            (list (lambda (&rest _)
                    (aset text 0 ?X)
                    (aset (aref edits 0) 1 2)))))
      (dolist (bad (list (string #xd800) (unibyte-string #xff)
                         (string #x110000)))
        (should-error (cf-emacs-apply-edits snapshot (vector (vector 0 1 bad)))
                      :type 'user-error)
        (should (cf-emacs-snapshot-current-p snapshot)))
      (should (= 2 (cf-emacs-apply-edits snapshot edits)))
      (should (equal (buffer-string) "OKb!"))
      (should-not (get-text-property 1 'read-only)))))

(defun cf-test-run-script (script)
  (let* (result
         (calls 0)
         (proc (cf-emacs-chez-edit script (lambda (r) (cl-incf calls) (setq result r)))))
    (with-timeout (5 (ert-fail "Chez timeout"))
      (while (not result) (accept-process-output proc 0.05)))
    (should (= calls 1))
    (should-not (buffer-live-p (process-buffer proc)))
    result))

(defun cf-test-chez-lines (script first limit &optional during)
  (let* (answers
         (proc (cf-emacs-chez-edit-lines script first limit
                                        (lambda (r) (push r answers)))))
    (when during (funcall during))
    (garbage-collect)
    (with-timeout (5 (ert-fail "Chez lines timeout"))
      (while (not answers) (accept-process-output proc 0.05)))
    (should (= 1 (length answers)))
    (should-not (buffer-live-p (process-buffer proc)))
    (car answers)))

(ert-deftest cf-chez-lines ()
  (skip-unless (cf-emacs-capability-p 'chez-lines))
  (dolist (mode '(explicit point forward backward stale))
    (with-temp-buffer
      (buffer-enable-undo)
      (let ((prefix "中😀  \n") (body "\ufeff😀  \n文\t\n") (suffix "end  "))
        (insert "<" prefix body suffix ">")
        (narrow-to-region 2 (1- (point-max)))
        (goto-char (+ (point-min) (length prefix) 1))
        (when (memq mode '(forward backward))
          (set-mark (+ (point-min) (length prefix) (length body)))
          (setq mark-active t)
          (when (eq mode 'backward) (exchange-point-and-mark)))
        (let* ((transient-mark-mode t)
               (result
                (pcase mode
                  ('explicit (cf-test-chez-lines cf-test-script 1 3))
                  ('stale (cf-test-chez-lines cf-test-script 1 3
                                              (lambda () (goto-char (point-max))
                                                (insert "new"))))
                  (_ (cf-test-chez-lines cf-test-script nil nil)))))
          (if (eq mode 'stale)
              (progn
                (should (equal result '(error "Stale buffer snapshot")))
                (should (equal (buffer-string) (concat prefix body suffix "new"))))
            (should (= result (if (eq mode 'point) 1 2)))
            (should (equal (buffer-string)
                           (concat prefix "\ufeff😀\n文" (if (eq mode 'point) "\t" "")
                                   "\n" suffix)))
            (widen)
            (undo-only 1)
            (should (equal (buffer-string) (concat "<" prefix body suffix ">")))))))))

(ert-deftest cf-chez-lines-bounds ()
  (skip-unless (cf-emacs-capability-p 'chez-lines))
  (let ((script (make-temp-file "cf-lines-" nil ".ss")))
    (unwind-protect
        (with-temp-buffer
          (buffer-enable-undo)
          (insert "outside\nA\nmore\n")
          (dolist (span '((-1 1) (0 0) (1 0) (1 nil) (nil 1) (0 5)))
            (should-error (apply #'cf-emacs-chez-edit-lines script span)
                          :type 'user-error))
          ;; The first edit is legal.  The second would hit the next
          ;; line if checked against the full document instead of stdin.
          (with-temp-file script
            (insert "(import (chezscheme))\n(get-bytevector-all (standard-input-port))\n"
                    "(display \"[[0,1,\\\"x\\\"],[2,3,\\\"y\\\"]]\")"))
          (should (equal (cf-test-chez-lines script 1 2)
                         '(error "Overlapping or out-of-range edits")))
          (should (equal (buffer-string) "outside\nA\nmore\n"))
          (with-temp-file script
            (insert "(import (chezscheme))\n"
                    "(unless (eof-object? (get-bytevector-all (standard-input-port))) (exit 1))\n"
                    "(display \"[[0,0,\\\"EOF\\\"]]\")"))
          (should (= 1 (cf-test-chez-lines script 3 4)))
          (should (equal (buffer-string) "outside\nA\nmore\nEOF")))
      (delete-file script))))

(ert-deftest cf-chez-stream-input ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  ;; Existing scripts may still need the complete string.  Exercise the
  ;; library directly so malformed input reaches its decoder.
  (let ((script (make-temp-file "cf-stream-input-" nil ".ss"))
        (coding-system-for-write 'no-conversion)
        (coding-system-for-read 'no-conversion))
    (unwind-protect
        (progn
          (with-temp-file script
            (insert "(import (chezscheme))\n"
                    (format "(library-directories (cons %S (library-directories)))\n"
                            (file-name-directory cf-test-script))
                    "(import (cf snapshot))\n"
                    "(put-bytevector (standard-output-port) (string->utf8 (read-snapshot)))\n"))
          (dolist (text '("" "\ufeff" "\ufeff\ufeff😀\0中\r\nx\ry"))
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (let ((bytes (encode-coding-string text 'utf-8-unix)))
                (should (zerop (call-process-region bytes nil (cf-emacs--chez)
                                                   nil t nil "--script" script)))
                (should (equal bytes (buffer-string))))))
          (dolist (bytes (list (unibyte-string #xc0 #x80)
                               (unibyte-string #xed #xa0 #x80)
                               (unibyte-string #xf0 #x90)))
            (should-not (zerop (call-process-region bytes nil (cf-emacs--chez)
                                                    nil nil nil "--script" script)))))
      (delete-file script))))

(ert-deftest cf-chez-stream-lines ()
  (skip-unless (cf-emacs-capability-p 'chez-lines))
  (let ((script (make-temp-file "cf-stream-" nil ".ss")))
    (unwind-protect
        (progn
          (with-temp-file script
            (insert "(import (chezscheme))\n"
                    (format "(library-directories (cons %S (library-directories)))\n"
                            (file-name-directory cf-test-script))
                    "(import (cf snapshot))\n"
                    "(define (mark edits line start text)\n"
                    "  (cons (vector start start\n"
                    "          (format \"[~a:~a]\" line (string-length text))) edits))\n"
                    "(write-edits (reverse (fold-snapshot-lines mark '())))\n"))
          (dolist (text (list "" "\n\n" "\ufeff\ufeff中\0\r\nx\ry\n😀"
                              (concat (make-string 16383 ?a) "\n"
                                      (make-string 49153 ?😀) "e\u0301\r\n\n")))
            (with-temp-buffer
              (buffer-enable-undo)
              (insert "<" text ">")
              (narrow-to-region 2 (1- (point-max)))
              (let* ((snapshot (cf-emacs-buffer-snapshot))
                     (lines (cf-emacs-snapshot-line-count snapshot))
                     (expected
                      (mapconcat
                       (lambda (i)
                         (let ((line (cf-emacs-snapshot-line-text snapshot i)))
                           (concat (format "[%d:%d]" i (length line)) line)))
                       (number-sequence 0 (1- lines)) "")))
                (should (equal lines (cf-test-run-script script)))
                (should (equal expected (buffer-string)))))))
      (delete-file script))))

(ert-deftest cf-chez-stream-boundaries ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (with-temp-buffer
    (buffer-enable-undo)
    (let* ((prefix (concat "\ufeff\ufeff" (make-string 16380 ?😀)))
           (spaces (make-string 32769 ?\s))
           (original (concat prefix spaces "\r\nx\t\ry  \n" spaces)))
      (insert original)
      (should (equal 4 (cf-test-run-script cf-test-script)))
      (should (equal (buffer-string) (concat prefix "\r\nx\ry\n")))
      (undo-only 1)
      (should (equal (buffer-string) original))))
  (with-temp-buffer
    (buffer-enable-undo)
    (let ((prefix (make-string 16383 ?中)))
      (insert prefix "e\u0301\rA\u030a\n")
      (should (equal 2 (cf-test-run-script
                        (expand-file-name "normalize.ss" (file-name-directory cf-test-script)))))
      (should (equal (buffer-string) (concat prefix "é\rÅ\n"))))))

(ert-deftest cf-chez-normalize ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (let ((script (expand-file-name "normalize.ss" (file-name-directory cf-test-script)))
        (prefix "\ufeff\ufeff😀中\t\"\\\0")
        (before "e\u0301\r\nA\u030a\r\n原样\n")
        (after "é\r\nÅ\r\n原样\n"))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "begin" prefix before "end")
      (narrow-to-region 6 (- (point-max) 3))
      (should (equal 2 (cf-test-run-script script)))
      (should (equal (buffer-string) (concat prefix after)))
      (should (equal 0 (cf-test-run-script script)))
      (widen)
      (undo-only 1)
      (should (equal (buffer-string) (concat "begin" prefix before "end"))))))

(ert-deftest cf-chez-protocol ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (let ((script (make-temp-file "cf-chez-" nil ".ss")))
    (unwind-protect
        (dolist (item
                 '(("(display \"diagnostic\" (current-error-port))
                     (display \"[[0,1,\\\"OK\\\"]]\")" . 1)
                   ("(display \"[[0,1,\\\"bad\\\"]]\") (exit 7)" . error)
                   ("(display \"[] []\")" . json-error)
                   ("(put-bytevector (standard-output-port)
                                     #vu8(91 91 48 44 49 44 34 192 128 34 93 93))"
                    . json-error)
                   ("(display \"[[0,1,\\\"\\\\ud800\\\"]]\")" . json-error)))
          (with-temp-file script
            (insert "(import (chezscheme))\n(get-bytevector-all (standard-input-port))\n"
                    (car item) "\n"))
          (with-temp-buffer
            (buffer-enable-undo)
            (insert "A")
            (let ((result (cf-test-run-script script)))
              (if (integerp (cdr item))
                  (progn (should (equal result (cdr item)))
                         (should (equal (buffer-string) "OK")))
                (should (memq (cdr item) (get (car result) 'error-conditions)))
                (should (equal (buffer-string) "A"))))))
      (delete-file script))))

(ert-deftest cf-chez-response-buffer ()
  (with-temp-buffer
    (set-buffer-multibyte nil)
    ;; Split the actual gap inside the UTF-8 sequence.
    (insert (encode-coding-string "[[0,0,\"😀\"]] \t\r\n" 'utf-8-unix))
    (goto-char 10)
    (insert "x")
    (delete-char -1)
    (should (equal (cf-emacs--chez-response (current-buffer)) [[0 0 "😀"]]))
    (dolist (junk '("[]" "\0" "\f" "false"))
      (save-restriction
        (goto-char (point-max))
        (insert junk)
        (narrow-to-region (point-min) (- (point-max) (length junk)))
        (should-error (cf-emacs--chez-response (current-buffer))
                      :type 'json-trailing-content))))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert "[]" (make-string 1000000 ?\s))
    (let ((before (nth 4 (memory-use-counts))))
      (should (equal (cf-emacs--chez-response (current-buffer)) []))
      (should (< (- (nth 4 (memory-use-counts)) before) 100000)))))

(ert-deftest cf-chez-stream-output ()
  (skip-unless (and (cf-emacs-capability-p 'chez-snapshot)
                    (cf-emacs-capability-p 'async-snapshot-input)))
  (let ((script (make-temp-file "cf-emit-" nil ".ss")))
    (unwind-protect
        (dolist (mode '(success invalid cancel))
          (with-temp-file script
            (insert "(import (chezscheme))\n"
                    (format "(library-directories (cons %S (library-directories)))\n"
                            (file-name-directory cf-test-script))
                    "(import (cf snapshot))\n"
                    "(call-with-edit-writer\n"
                    " (lambda (emit)\n"
                    "   (emit 0 0 \"A\") (emit 0 0 \"B\")\n"
                    "   (emit 0 1 (make-string 200000 #\\x))\n"
                    (pcase mode
                      ('success "   (read-snapshot) (emit 1 2 \"!\")")
                      ('invalid "   (read-snapshot) (emit 0 1 \"overlap\")")
                      ('cancel "   (sleep (make-time 'time-duration 0 10))"))
                    "))\n"))
          (with-temp-buffer
            (buffer-enable-undo)
            (insert "ab" (make-string 300000 ?中))
            (let* ((original (buffer-string))
                   (tick (buffer-chars-modified-tick))
                   answers
                   (proc (cf-emacs-chez-edit script (lambda (r) (push r answers)))))
              (unwind-protect
                  (progn
                    (when (eq mode 'cancel)
                      (with-timeout (5 (ert-fail "No partial reply"))
                        (while (< (buffer-size (process-buffer proc)) 100000)
                          (accept-process-output proc 0.02)))
                      (should-not answers)
                      (cf-emacs-chez-cancel proc))
                    (with-timeout
                        (5 (ert-fail
                            (list "Streaming reply timed out" mode (process-status proc)
                                  :sent (internal--process-snapshot-sent-p proc)
                                  :received (and (buffer-live-p (process-buffer proc))
                                                 (buffer-size (process-buffer proc))))))
                      (while (not answers) (accept-process-output proc 0.02)))
                    (should (= 1 (length answers)))
                    (should-not (buffer-live-p (process-buffer proc)))
                    (if (eq mode 'success)
                        (progn
                          (should (equal answers '(4)))
                          (should (equal (buffer-string)
                                         (concat "AB" (make-string 200000 ?x)
                                                 "!" (substring original 2))))
                          (undo-only 1))
                      (should (= tick (buffer-chars-modified-tick)))
                      (should (string-match-p (if (eq mode 'cancel) "cancelled" "failed")
                                              (error-message-string (car answers)))))
                    (should (equal original (buffer-string))))
                (when (process-live-p proc) (delete-process proc))))))
      (delete-file script))))

(ert-deftest cf-chez-large-response ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  ;; Force multiple reads while UTF-8 sequences cross pipe boundaries.
  (let ((script (expand-file-name "normalize.ss" (file-name-directory cf-test-script)))
        (chunk (apply #'concat (make-list 9000 "中😀"))))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert chunk "e\u0301" chunk)
      (should (equal 1 (cf-test-run-script script)))
      (should (equal (buffer-string) (concat chunk "é" chunk))))))

(ert-deftest cf-chez-concurrent-replies ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "text  ")
    (let* ((results nil)
           (callback (lambda (r) (push r results)))
           (one (cf-emacs-chez-edit cf-test-script callback))
           (two (cf-emacs-chez-edit cf-test-script callback)))
      (with-timeout (5 (ert-fail "Chez timeout"))
        (while (< (length results) 2) (accept-process-output nil 0.05)))
      (should-not (process-live-p one))
      (should-not (process-live-p two))
      ;; Sentinel cleanup can deliver the other callback first.
      (should (= (length results) 2))
      (should (memq 1 results))
      (should (member '(error "Stale buffer snapshot") results))
      (should (equal (buffer-string) "text"))
      (undo-only 1)
      (should (equal (buffer-string) "text  ")))))

(ert-deftest cf-snapshot-reentry ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "abc")
    (let ((other (make-indirect-buffer (current-buffer)
                                       (generate-new-buffer-name " *snapshot*")))
          failure)
      (unwind-protect
          (let* ((nested (cf-emacs-buffer-snapshot other))
                 (before-change-functions
                  (list (lambda (&rest _)
                          (unless failure
                            (setq failure
                                  (condition-case err
                                      (cf-emacs-apply-edits nested [[0 1 "X"]])
                                    (error err))))))))
            (cf-emacs-apply-edits (cf-emacs-buffer-snapshot) [[1 2 "Y"]])
            (should (equal failure '(error "Snapshot transaction already in progress")))
            (should (equal (buffer-string) "aYc"))
            (undo-only 1)
            (should (equal (buffer-string) "abc")))
        (kill-buffer other)))))

(ert-deftest cf-chez-cancel ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (let ((script (make-temp-file "cf-cancel-" nil ".ss"))
        edit review answers)
    (unwind-protect
        (with-temp-buffer
          (buffer-enable-undo)
          (insert "old")
          (with-temp-file script
            (insert "(import (chezscheme))\n"
                    "(get-bytevector-all (standard-input-port))\n"
                    "(display \"[[0,1,\\\"X\\\"]]\") (flush-output-port)\n"
                    "(sleep (make-time 'time-duration 0 10))\n"))
          (let ((done (lambda (r) (push r answers)))
                (tick (buffer-chars-modified-tick)))
            (setq edit (cf-emacs-chez-edit script done)
                  review (cf-emacs-chez-review script nil done))
            ;; Both children have returned valid JSON but neither has exited.
            (with-timeout (4 (ert-fail "No pending Chez output"))
              (while (seq-some (lambda (p) (zerop (buffer-size (process-buffer p))))
                               (list edit review))
                (accept-process-output nil 0.02)))
            (should-error (cf-emacs-chez-cancel) :type 'user-error)
            (with-temp-buffer
              (should-error (cf-emacs-chez-cancel edit) :type 'user-error))
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (_ choices &rest _)
                         (should (= 2 (length choices)))
                         (should (string-prefix-p "Edit buffer" (car (rassq edit choices))))
                         (should (string-prefix-p "Review" (car (rassq review choices))))
                         (car (rassq review choices)))))
              (call-interactively #'cf-emacs-chez-cancel))
            (should-not (process-live-p review))
            (should (process-live-p edit))
            (should-error (cf-emacs-chez-cancel review) :type 'user-error)
            (call-interactively #'cf-emacs-chez-cancel)
            (should-not (process-live-p edit))
            (should-not (cf-emacs--chez-jobs))
            (should (equal answers '((error "Chez request cancelled")
                                     (error "Chez request cancelled"))))
            (dolist (p (list edit review))
              (should-not (buffer-live-p (process-buffer p)))
              (should-not (process-get p 'cf-chez-source)))
            (should (= tick (buffer-chars-modified-tick)))
            (should (equal "old" (buffer-string)))))
      (dolist (p (list edit review))
        (when (and p (process-live-p p)) (delete-process p)))
      (delete-file script))))

(ert-deftest cf-chez-cancel-pending-input ()
  (skip-unless (cf-emacs-capability-p 'chez-lines))
  (let ((script (make-temp-file "cf-blocked-" nil ".ss")) answers proc)
    (unwind-protect
        (with-temp-buffer
          (buffer-enable-undo)
          (insert (make-string 1000000 ?😀) "\nnext  \n")
          (with-temp-file script
            (insert "(import (chezscheme))\n(display \"[]\") (flush-output-port)\n"
                    "(sleep (make-time 'time-duration 0 10))\n"))
          (setq proc (cf-emacs-chez-edit-lines script 0 1 (lambda (r) (push r answers))))
          (with-timeout (4 (ert-fail "Chez did not start"))
            (while (zerop (buffer-size (process-buffer proc)))
              (accept-process-output proc 0.02)))
          (should-not (internal--process-snapshot-sent-p proc))
          (cf-emacs-chez-cancel proc)
          (should-not (process-live-p proc))
          (should-not (internal--process-snapshot-sent-p proc))
          (should (equal (cf-test-chez-lines cf-test-script 1 2) 1))
          (should (equal (buffer-substring (- (point-max) 5) (point-max)) "next\n"))
          (should (equal answers '((error "Chez request cancelled")))))
      (when (and proc (process-live-p proc)) (delete-process proc))
      (delete-file script))))

(ert-deftest cf-chez-truncated-input ()
  (skip-unless (and (cf-emacs-capability-p 'chez-snapshot)
                    (cf-emacs-capability-p 'async-snapshot-input)))
  ;; Exit successfully without reading stdin.  Even a well-formed response
  ;; must not apply to the buffer when the request was incomplete.
  (let ((script (make-temp-file "cf-short-" nil ".ss")))
    (unwind-protect
        (progn
          (with-temp-file script
            (insert "(import (chezscheme))\n(display \"[[0,1,\\\"X\\\"]]\")\n"))
          (with-temp-buffer
            (buffer-enable-undo)
            (insert (make-string 1000000 ?😀))
            (let ((tick (buffer-chars-modified-tick)))
              (should (equal (cf-test-run-script script)
                             '(error "Chez exited before snapshot delivery")))
              (should (= tick (buffer-chars-modified-tick))))))
      (delete-file script))))

(ert-deftest cf-chez-backpressure ()
  (skip-unless (and (cf-emacs-capability-p 'chez-snapshot)
                    (cf-emacs-capability-p 'async-snapshot-input)))
  (let* ((dir (make-temp-file "cf-backpressure-" t))
         (script (expand-file-name "reader.ss" dir))
         (gate (expand-file-name "ready" dir)))
    (unwind-protect
        (progn
          (with-temp-file script
            (insert "(import (chezscheme))
(let loop ((n 500))
  (unless (file-exists? \"ready\")
    (when (zero? n) (exit 3))
    (sleep (make-time 'time-duration 10000000 0))
    (loop (- n 1))))
(unless (= (bytevector-length (get-bytevector-all (standard-input-port))) 4000000)
  (exit 2))
(display \"[[0,1,\\\"X\\\"]]\")\n"))
          (with-temp-buffer
            (buffer-enable-undo)
            (insert (make-string 1000000 ?😀))
            (let* (result
                   (held (when (cf-emacs-capability-p 'shared-snapshot)
                           (cf-emacs-buffer-snapshot)))
                   (before (nth 4 (memory-use-counts)))
                   (proc (cf-emacs-chez-edit script (lambda (r) (setq result r))))
                   (allocated (- (nth 4 (memory-use-counts)) before))
                   (timer (run-at-time 0.02 nil (lambda () (with-temp-file gate)))))
              (unwind-protect
                  (progn
                    (should-not (internal--process-snapshot-sent-p proc))
                    ;; Count string characters, allowing for subprocess setup
                    ;; but excluding even one more copy of the source.
                    (when held
                      (should (cf-emacs-snapshot-current-p held))
                      (should (< allocated (buffer-size))))
                    (garbage-collect)
                    (with-timeout (6 (ert-fail "Timed out waiting for slow reader"))
                      (while (not result) (accept-process-output proc 0.05)))
                    (should (equal result 1))
                    (should (eq (char-after 1) ?X)))
                (cancel-timer timer)
                (when (process-live-p proc) (delete-process proc))))))
      (when (file-exists-p gate) (delete-file gate))
      (delete-file script)
      (delete-directory dir))))
