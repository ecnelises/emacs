;;; jank-rpc-bench.el --- Time local JSON-RPC instrumentation -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'jsonrpc)

(defun jank-bench-jsonrpc (conn enabled count)
  (let ((jank-profiler-enabled enabled)
        (gc-cons-threshold most-positive-fixnum))
    (garbage-collect)
    (let ((start (current-time)))
      (dotimes (_ count)
        (let ((id (car (jsonrpc-async-request conn :test nil :timeout nil
                                              :success-fn #'ignore))))
          (jsonrpc-connection-receive conn (list :id id :result t))))
      (/ (* 1e6 (float-time (time-since start))) count))))

(let ((conn (make-instance 'jsonrpc-connection :name "jank-bench"
                           :events-buffer-config '(:size 0)))
      on off ratios)
  (cl-letf (((symbol-function 'jsonrpc-connection-send) #'ignore))
    (jank-bench-jsonrpc conn t 1000)
    (dotimes (i 21)
      (if (zerop (% i 2))
          (progn (push (jank-bench-jsonrpc conn nil 10000) off)
                 (push (jank-bench-jsonrpc conn t 10000) on))
        (push (jank-bench-jsonrpc conn t 10000) on)
        (push (jank-bench-jsonrpc conn nil 10000) off))
      (push (/ (car on) (car off)) ratios)))
  (princ (format "21 paired runs in microseconds/request off %.3f on %.3f overhead %.2f%%\n"
                 (nth 10 (sort off #'<)) (nth 10 (sort on #'<))
                 (* 100 (1- (nth 10 (sort ratios #'<)))))))

;; Count allocation independently from elapsed time.  Compile the loop
;; so that evaluating the benchmark forms doesn't dominate cons counts.
(let ((measure
       (byte-compile
        (lambda ()
          (let ((gc-cons-threshold most-positive-fixnum)
                (before (memory-use-counts)))
            (dotimes (_ 100000) (internal--jank-request-start))
            (cl-mapcar #'- (memory-use-counts) before))))))
  (let ((counts (funcall measure)))
    (princ (format "100k tickets, conses %d vector cells %d\n"
                   (car counts) (nth 2 counts)))))
