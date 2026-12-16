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

(ert-deftest core-cjk-column-runs ()
  ;; The combining mark starts at byte offset 32768 in the full text.
  (dolist (root '(nil t))
    (with-temp-buffer
      (let ((sample "か\u3099𠀀한中"))
        (insert (make-string 32765 ?a) sample (make-string 40000 ?b))
        (goto-char 32767)
        (insert "x")
        (delete-char -1)
        (when root (internal--buffer-snapshot))
        (narrow-to-region 32766 (+ 32766 (length sample)))
        (goto-char (point-max))
        (should (= (current-column) 8))
        (save-window-excursion
          (dolist (show '(nil t))
            ;; The selected window supplies geometry even when its
            ;; displayed buffer has no character at this offset.
            (when show (switch-to-buffer (current-buffer)))
            (let ((motion (compute-motion (point-min) '(0 . 0) (point-max)
                                          nil 40 nil nil)))
              (should (= (car motion) (point-max)))
              (should (= (cadr motion) 8)))))
        (let* ((glyphs (composition-get-gstring (point-min) (point-max) nil nil))
               (header (aref glyphs 0)))
          (should (equal (cdr (append header nil)) (string-to-list sample))))
        (goto-char (point-min))
        (should (= (move-to-column 3) 4))
        (should (= (point) (+ (point-min) 3)))
        (put-text-property (point) (1+ (point)) 'display
                           '(space :relative-width 3))
        (goto-char (point-max))
        (should (= (current-column) 12))
        (should (equal (buffer-string) sample))))))

(ert-deftest core-cjk-indentation-runs ()
  (with-temp-buffer
    (setq-local tab-width 8 indent-tabs-mode nil)
    (insert (make-string 65536 ?\s) "見えない\t  한\n中\t後")
    (put-text-property 65537 65541 'invisible t)
    (internal--buffer-snapshot)
    (goto-char 1)
    (should (= (current-indentation) 65546))
    (goto-char (point-max))
    (should (= (current-column) 10))
    (should (= (move-to-column 5 t) 5))
    (should (equal (buffer-substring (line-beginning-position)
                                     (line-end-position))
                   "中      後"))
    (should (equal (internal--snapshot-copy-text (internal--snapshot-root))
                   (buffer-string))))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert (unibyte-string 160 32 9 255))
    (should (= (current-indentation) 8))
    (should (= (current-column) 12))))

(ert-deftest core-cjk-composition-gc ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "xP中P")
      (internal--buffer-snapshot)
      (let* ((auto-composition-mode t)
             (composition-function-table (make-char-table nil))
             (calls 0)
             (auto-composition-function
              (lambda (&rest _)
                ;; Drop the buffer's reference to the reader's version.
                (internal--buffer-snapshot)
                (garbage-collect)
                (setq calls (1+ calls))
                nil)))
        (set-char-table-range composition-function-table ?P (list [nil 0 ignore]))
        (should (= (current-column) 5))
        (should (> calls 0))
        (setq calls 0)
        (should (= (cadr (compute-motion 1 '(0 . 0) 5 nil 40 nil nil)) 5))
        (should (> calls 0))))))

(ert-deftest core-cjk-redisplay-revisions ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local bidi-paragraph-direction nil
                  display-line-numbers t
                  display-line-numbers-widen t)
      (insert (make-string 32762 ?a) "\nאבג 中 𠀀\nかな 한\n")
      (internal--buffer-snapshot)
      (narrow-to-region 32764 (point-max))
      (goto-char (point-min))
      (should (eq (current-bidi-paragraph-direction) 'right-to-left))
      (let ((old (internal--snapshot-root)))
        (redisplay t)
        (delete-char 3)
        (insert "漢字文")
        (goto-char (point-min))
        (should-not (eq old (internal--snapshot-root)))
        (garbage-collect)
        (redisplay t)
        (should (eq (current-bidi-paragraph-direction) 'left-to-right))
        (should (= (line-number-at-pos nil t) 2))
        (should (= (line-number-at-pos) 1))
        (should (= (point-min) 32764))
        (should (string-match-p "אבג" (internal--snapshot-copy-text old)))))))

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
