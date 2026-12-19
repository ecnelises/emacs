;;; alloc-tests.el --- alloc tests -*- lexical-binding: t -*-

;; Copyright (C) 2015-2026 Free Software Foundation, Inc.

;; Author: Daniel Colascione <dancol@dancol.org>
;; Keywords:

;; This file is part of GNU Emacs.

;; GNU Emacs is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; GNU Emacs is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with GNU Emacs.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;;

;;; Code:

(require 'ert)
(require 'cl-lib)

(ert-deftest alloc-tests-sparse-mark-stack ()
  ;; Force growth while retaining a partially consumed array entry.
  (let ((slots (make-vector 32770 nil)))
    (dotimes (i 16384)
      (aset slots (* 2 i) (- i)))
    (aset slots 8191 (make-symbol "holder"))
    (put (aref slots 8191) 'payload (vector slots))
    (set (aref slots 8191) (list (copy-sequence "live")))
    (fset (aref slots 8191) (make-symbol "function"))
    (aset slots 32768 (cons -1 slots))
    (aset slots 32769 (vector slots))
    (aset slots 16385 (cons most-positive-fixnum (aref slots 32768)))
    (dotimes (_ 16384)
      (aset slots 16385 (cons (aref slots 16385) (list slots))))
    (dotimes (_ 4) (garbage-collect))
    (let ((holder (aref slots 8191))
          (chain (aref slots 16385)))
      (should (eq slots (aref (get holder 'payload) 0)))
      (should (equal (symbol-value holder) '("live")))
      (should (equal (symbol-name (symbol-function holder)) "function"))
      (dotimes (_ 16384)
        (unless (eq slots (cadr chain)) (ert-fail "Lost pending cdr"))
        (setq chain (car chain)))
      (should (eq (car chain) most-positive-fixnum))
      (should (eq (cdr chain) (aref slots 32768)))
      (should (eq slots (aref (aref slots 32769) 0)))
      (should (eq (cddr chain) slots)))))

(ert-deftest alloc-tests-repeated-roots-and-block-reuse ()
  ;; Exercise partial mark words, isolated survivors, and free-list reuse.
  (let* ((n 16387)
         (slots (make-vector n nil))
         (shared (make-vector 4097 nil)))
    (dotimes (i n)
      (aset slots i (cons i (+ i 0.25))))
    (let ((cycle (cons shared slots)))
      (fillarray shared cycle)
      (aset shared 4096 (vector shared)))
    (dotimes (round 5)
      (dotimes (i n)
        (unless (zerop (% (+ i round) 65))
          (aset slots i nil)))
      (garbage-collect)
      (dotimes (i n)
        (unless (aref slots i)
          (aset slots i (cons i (+ i 0.25)))))
      (garbage-collect)
      (dotimes (i n)
        (let ((cell (aref slots i)))
          (unless (and (eq (car cell) i) (= (cdr cell) (+ i 0.25)))
            (ert-fail (list round i cell)))))
      (should (eq shared (car (aref shared 0))))
      (should (eq slots (cdr (aref shared 4095))))
      (should (eq shared (aref (aref shared 4096) 0))))))

(ert-deftest alloc-tests-free-run-invalidation ()
  ;; Reoccupy a free block and drop those objects before the next GC.
  ;; Its mark bits can be unchanged even though its links were overwritten.
  (let* ((n 32771) (roots (make-vector n nil))
         (gc-cons-threshold most-positive-fixnum))
    (dotimes (i n) (aset roots i (cons i (+ i 0.25))))
    (dotimes (i n) (unless (zerop (% i 8)) (aset roots i nil)))
    (dotimes (_ 3) (garbage-collect))
    (dotimes (round 3)
      (dotimes (i n)
        (unless (aref roots i)
          (aset roots i (cons i (+ i 0.5)))))
      (dotimes (i n)
        (let ((cell (aref roots i)) (live (zerop (% i 8))))
          (unless (and (eq (car cell) i)
                       (= (cdr cell) (+ i (if live 0.25 0.5))))
            (ert-fail (list round i cell)))
          (unless live (aset roots i nil))))
      (garbage-collect))
    ;; Change marks without first taking any of the cached holes.
    (dotimes (i n) (when (= (% i 16) 8) (aset roots i nil)))
    (dotimes (_ 2) (garbage-collect))
    (dotimes (i n)
      (when (zerop (% i 16))
        (unless (= (cdr (aref roots i)) (+ i 0.25))
          (ert-fail (list 'lost-root i)))))))

(ert-deftest finalizer-object-type ()
  (should (equal (type-of (make-finalizer #'ignore)) 'finalizer)))

(ert-deftest record-1 ()
  (let ((x (record 'foo 1 2 3)))
    (should (recordp x))
    (should (eq (type-of x) 'foo))
    (should (eq (aref x 0) 'foo))
    (should (eql (aref x 3) 3))
    (should (eql (length x) 4))))

(ert-deftest record-2 ()
  (let ((x (make-record 'bar 1 0)))
    (should (eql (length x) 2))
    (should (eql (aref x 1) 0))))

(ert-deftest record-3 ()
  (let* ((x (record 'foo 1 2 3))
         (y (copy-sequence x)))
    (should-not (eq x y))
    (dotimes (i 4)
      (should (eql (aref x i) (aref y i))))))

;;; alloc-tests.el ends here
