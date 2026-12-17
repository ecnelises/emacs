;;; encoding-range-tests.el --- Unicode selection differential test -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cl-lib)
(require 'core-gap-fixture
         (expand-file-name "gap-fixture" (file-name-directory load-file-name)))
(require 'ert)

(ert-deftest core-encoding-random-ranges ()
  ;; Keep the seed local and independent of the editor's random state.
  (let* ((seed 51271)
         (alphabet [0 13 10 ?a ?é ?中 ?😀 ?𠀀 #x10ffff #x0301 #xfeff])
         (chars (make-vector 40000 0))
         (codecs [utf-8 utf-8-auto utf-8-with-signature-dos utf-8-mac
                  utf-16 utf-16le-dos utf-16le-with-signature-mac
                  utf-16be-with-signature-dos raw-text-dos raw-text-mac]))
    (cl-labels ((pick (n)
                  (setq seed (logand #x7fffffff (+ (* 1103515245 seed) 12345)))
                  (mod seed n)))
      (dotimes (i (length chars))
        (aset chars i (aref alphabet (pick (length alphabet)))))
      (let ((text (concat chars)))
        (with-temp-buffer
          (dotimes (i 80)
            (insert (substring text (* i 500) (* (1+ i) 500))))
          (internal--buffer-snapshot)
          (dotimes (i 4000)
            ;; Exercise short final spans as well as multi-leaf ranges.
            (let* ((a (pick (1+ (length text))))
                   (limit (min (- (length text) a) (if (< i 2000) 8 22000)))
                   (b (+ a (pick (1+ limit))))
                   (codec (aref codecs (mod i (length codecs))))
                   (expected (encode-coding-string (substring text a b) codec))
                   (actual (encode-coding-region (1+ a) (1+ b) codec t))
                   (source (current-buffer))
                   (binary (with-temp-buffer
                             (set-buffer-multibyte nil)
                             (let ((target (current-buffer)))
                               (with-current-buffer source
                                 (encode-coding-region (1+ a) (1+ b) codec target)))
                             (buffer-string))))
              (unless (and (not (multibyte-string-p actual)) (equal actual expected)
                           (equal binary expected))
                (ert-fail (list i codec a b)))))
          (should (internal--buffer-view-deferred-p)))))))

(ert-deftest core-encoding-pinned-binary-target ()
  (dolist (coding '(utf-8-unix utf-8-with-signature-dos utf-16le-with-signature-dos
                    utf-16be-mac utf-16 raw-text-dos))
    (dolist (body (list "x" "\n" "漢𠀀\0\n" (concat (make-string 18000 ?😀) "\r\nx")))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert "[]")
        (goto-char 2)
        (buffer-enable-undo)
        (let ((target (current-buffer))
              (expected (encode-coding-string body coding))
              (right (copy-marker 2 t)))
          (with-temp-buffer
            (insert "前" body "後")
            (let ((source (current-buffer)))
              (with-current-buffer target
                (setq-local before-change-functions
                            (list (lambda (&rest _)
                                    (kill-buffer source)
                                    (garbage-collect)))))
              (should (= (length expected)
                         (encode-coding-region 2 (1- (point-max)) coding target)))))
          (should (= (point) 2))
          (should (= right (+ 2 (length expected))))
          (should (equal (buffer-substring 2 right) expected))
          (setq-local before-change-functions nil)
          (primitive-undo 1 buffer-undo-list)
          (should (equal (buffer-string) "[]")))))))

(ert-deftest core-encoding-ascii-replacement ()
  (dolist (coding '(utf-8-unix utf-8-dos utf-8-mac raw-text-unix raw-text-mac
                    raw-text-dos utf-8-with-signature-dos))
    (dolist (body (list "x\0\r\ny" (concat (make-string 32765 ?a) "\n\n"
                                           (make-string 65536 ?\n) "b")))
      (let (reference)
        (dolist (flat '(t nil))
          (with-temp-buffer
            (when flat (core-test-use-gap))
            (insert "前" (propertize body 'test-source t) "後")
            (narrow-to-region 2 (1- (point-max)))
            (goto-char (point-max))
            (buffer-enable-undo)
            (let* ((end (copy-marker (point-max) t))
                   (n (encode-coding-region 2 end coding))
                   (state (list n last-coding-system-used (point)
                                (point-max) (marker-position end) (buffer-string))))
              (if flat
                  (setq reference state)
                (should (equal-including-properties state reference))
                (unless (eq coding 'utf-8-with-signature-dos)
                  (should (internal--buffer-view-deferred-p)))
                (primitive-undo 1 buffer-undo-list)
                (should (equal (buffer-string) body))
                (should (get-text-property 2 'test-source))))))))))

(ert-deftest core-encoding-translation-after-change-preparation ()
  (let ((standard-translation-table-for-encode nil))
    (with-temp-buffer
      (insert "x\n")
      (setq-local before-change-functions
                  (list (lambda (&rest _)
                          (setq standard-translation-table-for-encode
                                (make-translation-table '((?x . ?y)))))))
      (encode-coding-region 1 3 'utf-8-dos)
      (should (equal (buffer-string) "y\r\n")))))

;;; encoding-range-tests.el ends here
