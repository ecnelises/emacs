;;; utf16-tests.el --- Buffer offsets and edit invalidation -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cl-lib)
(require 'cf-emacs-refactoring)

(defun core-utf16-units (s)
  "Count UTF-16 units without depending on the native converter."
  (cl-loop for c across s sum (if (<= #x10000 c #x10ffff) 2 1)))

(defun core-utf16-check (pos)
  (let ((units (core-utf16-units
                (buffer-substring-no-properties (point-min) pos))))
    (should (= units (buffer-utf16-offset pos)))
    (should (= pos (buffer-utf16-position units)))
    (when (and (< pos (point-max)) (<= #x10000 (char-after pos) #x10ffff))
      (should-not (buffer-utf16-position (1+ units))))))

(ert-deftest core-utf16-boundaries ()
  (should (cf-emacs-capability-p 'buffer-utf16))
  (with-temp-buffer
    (insert "X😀中e\u0301\0" (string #x10ffff #xd7ff #xe000 #x3fff80) "Y")
    (narrow-to-region 2 (1- (point-max)))
    (cl-loop for gap from (point-min) to (point-max) do
             (goto-char gap)
             (insert "a")
             (delete-char -1)
             (mapc #'core-utf16-check (number-sequence (point-min) (point-max))))
    (should-not (buffer-utf16-offset 1))
    (should-not (buffer-utf16-offset (1+ (point-max))))
    (should-not (buffer-utf16-position -1))
    (should-not (buffer-utf16-position (1+ (buffer-utf16-offset (point-max)))))
    (should-not (buffer-utf16-position (1+ most-positive-fixnum)))
    (widen)
    (erase-buffer)
    (core-utf16-check 1)
    (set-buffer-multibyte nil)
    (insert (unibyte-string 0 128 255))
    (should (= 3 (buffer-utf16-offset 4)))
    (should (= 4 (buffer-utf16-position 3)))))

(ert-deftest core-utf16-prefix-edits ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert (make-string 768 ?😀))
    (should (= 1536 (buffer-utf16-offset (point-max))))
    (undo-boundary)
    ;; A non-scalar must not invalidate the index or record undo.
    (let ((undo buffer-undo-list))
      (should-error (subst-char-in-region 2 45 ?😀 #x110000))
      (should (eq undo buffer-undo-list))
      (should (= 1536 (buffer-utf16-offset (point-max)))))
    ;; Replace supplementary scalars by BMP text and check the new prefix.
    (translate-region-internal 2 45 (make-translation-table '((?😀 . ?漢))))
    (should (= (- 1536 43) (buffer-utf16-offset (point-max))))
    (core-utf16-check (point-max))
    (undo-boundary)
    (undo-only 1)
    (should (= 1536 (buffer-utf16-offset (point-max))))
    (let ((other (make-indirect-buffer (current-buffer)
                                       (generate-new-buffer-name " *utf16*"))))
      (unwind-protect
          (progn
            (with-current-buffer other
              (goto-char 3)
              (insert "中文")
              (delete-char 3))
            (core-utf16-check (point-max))
            (with-current-buffer other
              (narrow-to-region 25 590)
              (core-utf16-check (point-max)))
            (core-utf16-check (point-max)))
        (kill-buffer other)))
    (set-buffer-multibyte nil)
    (should (= (buffer-size) (buffer-utf16-offset (point-max))))
    (set-buffer-multibyte t)
    (core-utf16-check (point-max))))

(ert-deftest core-utf16-random-edits ()
  (with-temp-buffer
    (insert (make-string 300 ?a) (make-string 300 ?😺) (make-string 300 ?中))
    ;; Repeatable edits, including changes at and near the cached prefix.
    (let ((seed 1849))
      (cl-labels ((pick (n)
                    (setq seed (logand #x7fffffff (+ 12345 (* seed 1103515245))))
                    (% (ash seed -8) n)))
        (dotimes (i 250)
          (save-restriction
            (when (zerop (% i 3))
              (narrow-to-region (+ 1 (pick 100)) (- (point-max) (pick 100))))
            (core-utf16-check (point-max))
            (goto-char (if (zerop (% i 2))
                           (- (point-max) (+ 124 (pick 10)))
                         (+ (point-min) (pick (- (point-max) (point-min))))))
            (delete-char (min (pick 4) (- (point-max) (point))))
            (insert (aref ["a" "é" "中😺" "😀中a" "e\u0301" ""] (pick 6)))
            (core-utf16-check (point-max))
            (core-utf16-check (point))
            (let* ((offset (pick (1+ (buffer-utf16-offset (point-max)))))
                   (pos (buffer-utf16-position offset)))
              (if pos
                  (should (= offset (core-utf16-units
                                     (buffer-substring-no-properties (point-min) pos))))
                (should (= 1 (- (buffer-utf16-position (1+ offset))
                                (buffer-utf16-position (1- offset)))))))))))))

(ert-deftest core-utf16-line-bounds ()
  (with-temp-buffer
    (insert "😀\na😺中\nend")
    (let ((start (copy-marker 3)) (end 6))
      (should (= 4 (buffer-utf16-offset end start)))
      (should-not (buffer-utf16-offset 1 start))
      (should-not (buffer-utf16-position 0 end start))
      (should-not (buffer-utf16-position 5 start end))
      (should-not (buffer-utf16-position 2 start end))
      (should (= end (buffer-utf16-position 4 start end))))))

(ert-deftest core-utf16-swap-and-replace ()
  (with-temp-buffer
    (insert (make-string 512 ?😀))
    (core-utf16-check (point-max))
    (let ((first (current-buffer)))
      (with-temp-buffer
        (insert (make-string 512 ?中))
        (core-utf16-check (point-max))
        (buffer-swap-text first)
        (core-utf16-check (point-max))
        (with-current-buffer first (core-utf16-check (point-max)))
        (replace-buffer-contents first)
        (core-utf16-check (point-max))))))

(ert-deftest core-utf16-eglot ()
  (require 'eglot)
  (with-temp-buffer
    (insert "😀\na𠀀中\n葛\U000e0100か\u3099한")
    (internal--buffer-snapshot)
    (goto-char 3)
    (dolist (pair '((0 3) (1 4) (2 5) (3 5) (4 6) (99 6)))
      (should (= (cadr pair) (eglot-move-to-utf-16-linepos (car pair))))
      (should (= (eglot-utf-16-linepos)
                 (core-utf16-units (buffer-substring-no-properties 3 (point))))))))
