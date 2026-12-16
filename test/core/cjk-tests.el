;;; cjk-tests.el --- Mixed-script widths and wrapping -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)

(ert-deftest core-cjk-column-widths ()
  (let ((char-width-table char-width-table)
        (cjk-char-width-table-list (copy-tree cjk-char-width-table-list)))
    (dolist (wide '(nil t))
      (let ((cjk-ambiguous-chars-are-wide wide))
        (dolist (locale '(nil ja_JP zh_CN zh_HK zh_TW ko_KR))
          (if locale
              (update-cjk-ambiguous-char-widths locale)
            (use-default-char-width-table))
          (dolist (mark '(#x302a #x302b #x302c #x302d #x3099 #x309a
                          #x16fe4 #x301 #xfe0f #xe0100))
            (should (= 0 (char-width mark))))
          (dolist (spacing '(#x309b #x309c #x30a2 #x3001 #x3002))
            (should (= 2 (char-width spacing))))
          (dolist (s '("汉" "𠀀" "葛\U000e0100" "か\u3099" "が" "は\u309a" "ぱ"
                       "한" "한" "中\u302a"))
            (should (= 2 (string-width s))))
          (should (= 1 (string-width "e\u0301"))))))))

(ert-deftest core-cjk-wrap-defaults ()
  (should word-wrap-by-category)
  (should (featurep 'kinsoku))
  (dolist (c '(?汉 ?𠀀 ?中 ?あ ?カ))
    (should (aref (char-category-set c) ?|)))
  (dolist (c '(?， ?。 ?》 ?」 #x3099 #x309a #xe0100))
    (should (aref (char-category-set c) ?>)))
  (dolist (c '(?《 ?「 ?【))
    (should (aref (char-category-set c) ?<))))

;; Batch frames do not perform interactive word wrapping.
(unless noninteractive
  (ert-deftest core-cjk-visual-breaks ()
    (save-window-excursion
      (with-temp-buffer
        (switch-to-buffer (current-buffer))
        (visual-line-mode 1)
        (insert "a " (make-string (* 2 (window-body-width)) ?中))
        (goto-char (point-min))
        (redisplay t)
        (vertical-motion 1)
        (let ((boundary (point)))
          (should (> boundary 5))
          (dolist (pair '((0 . "，") (0 . "。") (-1 . "《")))
            (goto-char (+ boundary (car pair)))
            (delete-char 1)
            (insert (cdr pair))
            (goto-char (point-min))
            (redisplay t)
            (vertical-motion 1)
            (should (< (point) boundary))
            (should (> (point) 3))
            (goto-char (+ boundary (car pair)))
            (delete-char 1)
            (insert "中"))
          (let ((word-wrap-by-category nil))
            (goto-char (point-min))
            (redisplay t)
            (vertical-motion 1)
            (should (= (point) 3)))
          (should-not (string-search "\n" (buffer-string))))))))

;;; cjk-tests.el ends here
