;;; newline-tests.el --- Editor integration tests -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)

(ert-deftest core-newline-motion ()
  (dolist (cache '(nil t))
    (with-temp-buffer
      (setq-local cache-long-scans cache)
      (insert "X甲\n\nβ\0\r\n尾Y")
      (narrow-to-region 2 (1- (point-max)))
      (dotimes (offset (1+ (buffer-size)))
        (when (<= (+ (point-min) offset) (point-max))
          ;; Move the gap without changing the text.
          (goto-char (+ (point-min) offset))
          (insert "x")
          (delete-char -1)
          (goto-char (point-min))
          (should (= 0 (forward-line 3)))
          (should (= 9 (point)))
          (should (= 0 (forward-line -2)))
          (should (= 4 (point)))
          (should (= 2 (forward-line 5)))
          (should (= (point-max) (point)))
          (when cache
            (should (equal (newline-cache-check) [[3 4 8] [3 4 8]]))))))))

(ert-deftest core-newline-cache-after-edit ()
  (with-temp-buffer
    (setq-local cache-long-scans t)
    (insert (make-string 32768 ?中) "\n\n")
    (goto-char (point-min))
    (forward-line 2)
    (should (equal (newline-cache-check) [[32769 32770] [32769 32770]]))
    (goto-char 2)
    (insert "\n")
    (delete-region 32770 32772)
    (should (equal (newline-cache-check) [[2] [2]]))))

(ert-deftest core-newline-indirect-cache ()
  (with-temp-buffer
    (setq-local cache-long-scans t)
    (insert "前\n甲\n\nかな\n한글\n後")
    (goto-char 1)
    (forward-line 20)
    (let ((base (current-buffer))
          (view (make-indirect-buffer (current-buffer)
                                      (generate-new-buffer-name " lines"))))
      (unwind-protect
          (with-current-buffer view
            (setq-local cache-long-scans t)
            (narrow-to-region 3 11)
            (goto-char (point-max))
            (should (= (forward-line -3) 0))
            (should (= (point) (point-min)))
            (with-current-buffer base
              (goto-char 7)
              (insert "\n"))
            (goto-char (point-min))
            (should (= (forward-line 4) 0))
            (should (= (point) 10))
            (should (= (forward-line -4) 0))
            (should (= (point) (point-min)))
            (should (equal (newline-cache-check) [[4 5 7 9] [4 5 7 9]])))
        (kill-buffer view)))))
