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

(defun jank-bench-burst (conn count)
  "Measure COUNT requests with replies in send order."
  (let ((jank-profiler-enabled t)
        (gc-cons-threshold most-positive-fixnum)
        samples)
    (dotimes (_ 7)
      (garbage-collect)
      (let ((start (current-time)) ids)
        (dotimes (_ count)
          (push (car (jsonrpc-async-request conn :test nil :timeout nil
                                            :success-fn #'ignore)) ids))
        (dolist (id (nreverse ids))
          (jsonrpc-connection-receive conn (list :id id :result t)))
        (push (* 1000 (float-time (time-since start))) samples))
      (unless (zerop (jsonrpc-continuation-count conn)) (error "Pending calls")))
    (princ (format "%d pending, %.3f ms\n" count (nth 3 (sort samples #'<))))))

(let ((conn (make-instance 'jsonrpc-connection :name "burst"
                           :events-buffer-config '(:size 0))))
  (cl-letf (((symbol-function 'jsonrpc-connection-send) #'ignore))
    (dolist (count '(128 1024 4096)) (jank-bench-burst conn count))))

;; Measure only the cost of adding timing data to existing request state.
(let* ((legacy (zerop (car (func-arity #'internal--jank-request-start))))
       (measure
        (byte-compile
         `(lambda ()
            (let* ((gc-cons-threshold most-positive-fixnum)
                   ,@(unless legacy '((call (make-vector 7 nil))))
                   (before (memory-use-counts)))
              (dotimes (_ 100000)
                ,(if legacy '(internal--jank-request-start)
                   '(internal--jank-request-start call)))
              (cl-mapcar #'- (memory-use-counts) before)))))
       (counts (funcall measure)))
  (princ (format "100k starts, conses %d vector cells %d\n"
                 (car counts) (nth 2 counts))))
