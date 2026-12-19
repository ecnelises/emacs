;;; vm-roots-tests.el --- Bytecode stack and GC boundaries -*- lexical-binding:t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'bytecomp)
(require 'cl-lib)

(defun core-vm--compile (form depth)
  "Use a valid compiled FORM with extra unused stack capacity."
  (let ((f (byte-compile form)))
    (should (byte-code-function-p f))
    (should (<= (aref f 3) depth))
    (make-byte-code (aref f 0) (aref f 1) (aref f 2) depth)))

(defun core-vm--stats ()
  (garbage-collect)
  (gc-thread-root-stats))

(defvar core-vm--weak nil)
(defun core-vm--key (n)
  (let ((key (vector n)))
    (puthash key n core-vm--weak)
    key))

(defun core-vm--consume (&rest args)
  ;; All outgoing operands must remain valid during reentry through C.
  (garbage-collect)
  (cl-loop for key in args for i from 1
           unless (eq (gethash key core-vm--weak) i)
           do (error "Missing argument %d" i))
  (length args))

(ert-deftest core-vm-discarded-operands ()
  (let* ((core-vm--weak (make-hash-table :weakness 'key :test 'eq))
         (f (byte-compile
             `(lambda ()
                (core-vm--consume
                 ,@(mapcar (lambda (i) `(core-vm--key ,i)) (number-sequence 1 128)))
                (garbage-collect)
                (garbage-collect)
                (hash-table-count core-vm--weak)))))
    ;; A few incidental copies on the native stack are legal.  The old
    ;; scan of unused bytecode slots kept all 128 keys alive.
    (should (< (funcall f) 16))))

(defvar core-vm--cleanup-count 0)
(declare-function core-vm--recurse nil (depth action))
(defun core-vm--run (depth action)
  (let ((f (core-vm--compile
            '(lambda (n callback)
               (let ((local (vector n (make-string 300 (+ ?a (% n 20))))))
                 (prog1
                     (if (zerop n) (funcall callback)
                       (core-vm--recurse (1- n) callback))
                   (unless (and (= n (aref local 0))
                                (= (aref (aref local 1) 299) (+ ?a (% n 20))))
                     (error "Lost local at depth %d" n)))))
            4096)))
    (cl-letf (((symbol-function 'core-vm--recurse) f))
      (funcall f depth action))))

(ert-deftest core-vm-sparse-segments ()
  (let* ((before (core-vm--stats))
         (during (core-vm--run 80 #'core-vm--stats))
         (after (core-vm--stats)))
    (should (>= (plist-get during :vm-frames) 81))
    (should (>= (plist-get during :vm-capacity) (* 81 4096)))
    (should (< (plist-get during :vm-live-slots) 4096))
    (should (> (plist-get during :vm-segments) (plist-get before :vm-segments)))
    (should (> (plist-get during :dynamic-slots) 0))
    (should (> (plist-get during :c-stack-bytes) 0))
    (should (= (plist-get before :vm-bytes) (plist-get after :vm-bytes)))))

(ert-deftest core-vm-unwind-across-segments ()
  (let ((before (core-vm--stats))
        (core-vm--cleanup-count 0)
        (catcher (core-vm--compile
                  '(lambda (run)
                     (let ((saved (vector (make-string 128 ?字))))
                       (list (catch 'vm (funcall run))
                             (progn (garbage-collect) (aref saved 0)))))
                  8192)))
    (dotimes (_ 4)
      (should
       (equal (funcall catcher
                       (lambda ()
                         (core-vm--run
                          20 (lambda ()
                               (unwind-protect (throw 'vm (vector 42))
                                 (cl-incf core-vm--cleanup-count)
                                 (garbage-collect))))))
              (list [42] (make-string 128 ?字))))
      (should-error (core-vm--run 24 (lambda () (error "vm signal")))))
    (should (= 4 core-vm--cleanup-count))
    (should (= (plist-get before :vm-segments)
               (plist-get (core-vm--stats) :vm-segments)))))

(ert-deftest core-vm-overflow-recovery ()
  (let* ((max-lisp-eval-depth 2000)
         (before (core-vm--stats))
         (failure (should-error (core-vm--run 140 #'ignore))))
    (should (string-match-p "Bytecode stack overflow" (error-message-string failure)))
    (should (= (plist-get before :vm-bytes) (plist-get (core-vm--stats) :vm-bytes)))
    (should (equal (core-vm--run 3 (lambda () (vector 1 2))) [1 2]))))

(ert-deftest core-vm-rest-and-handler-reentry ()
  ;; Exercise a compiled handler which resumes in a frame that survived
  ;; several segment pops.  Keep both a rest list and a local across GC.
  (let* ((f (core-vm--compile
             '(lambda (fn &optional opt &rest args)
                (let ((held (vector opt args)))
                  (condition-case err
                      (funcall fn)
                    (arith-error
                     (garbage-collect)
                     (list (car err) held args)))))
             3000))
         (payload (make-string 1024 ?界))
         (result (funcall f
                          (lambda () (core-vm--run 10 (lambda () (signal 'arith-error nil))))
                          payload 1 2 3)))
    (should (eq (car result) 'arith-error))
    (should (eq (aref (cadr result) 0) payload))
    (should (eq (aref (cadr result) 1) (nth 2 result)))
    (should (equal (nth 2 result) '(1 2 3)))
    (should-error (funcall f) :type 'wrong-number-of-arguments)))

(ert-deftest core-vm-backedge-collection ()
  (let ((f (core-vm--compile
            '(lambda (n)
               (let ((root (vector (make-string 512 ?文)))
                     (chain nil))
                 (while (> n 0)
                   (setq chain (cons root chain) n (1- n)))
                 (list (length chain) (eq (car chain) root) (aref root 0))))
            8192))
        (gc-cons-threshold 1024)
        (gc-cons-percentage 0.0))
    (garbage-collect)
    (let* ((before gcs-done)
           (result (funcall f 30000)))
      (should (> gcs-done before))
      (should (equal result (list 30000 t (make-string 512 ?文)))))))

(defvar core-vm--ready nil)
(defvar core-vm--release nil)

(ert-deftest core-vm-parked-thread ()
  (skip-unless (featurep 'threads))
  (setq core-vm--ready nil core-vm--release nil)
  (let* ((worker (core-vm--compile
                  '(lambda ()
                     (let ((value (vector (make-string 1234 ?界))))
                       (setq core-vm--ready t)
                       (while (not core-vm--release) (thread-yield))
                       (aref value 0)))
                  32768))
         (thread (make-thread worker))
         (deadline (+ (float-time) 5)))
    (unwind-protect
        (progn
          (while (and (not core-vm--ready) (< (float-time) deadline))
            (thread-yield))
          (should core-vm--ready)
          (dotimes (_ 3)
            (let ((stats (core-vm--stats)))
              (should (>= (plist-get stats :threads) 2))
              (should (>= (plist-get stats :vm-capacity) 32768)))))
      (setq core-vm--release t))
    (should (equal (thread-join thread) (make-string 1234 ?界)))))
