;;; editor-data.el --- Verify a freshly built editor -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)

(ert-deftest core-build-data ()
  (should (member "cmds.o" build-files))
  (should (member "alloc.o" build-files))
  (should (eq (and (member "nsterm.o" build-files) t) (featurep 'ns)))
  (should (file-equal-p (expand-file-name internal-doc-file-name doc-directory)
                        (expand-file-name "../etc/DOC" invocation-directory)))
  (should (string-prefix-p "Move N lines forward" (documentation 'forward-line t)))
  (should (string-match-p "garbage collections"
                          (documentation-property 'gc-cons-threshold
                                                  'variable-documentation))))

(ert-deftest core-portable-dump ()
  (let ((stats (pdumper-stats)))
    (should (alist-get 'dumped-with-pdumper stats))
    (should (file-equal-p (alist-get 'dump-file-name stats)
                          (expand-file-name "emacs.pdmp" invocation-directory)))))
