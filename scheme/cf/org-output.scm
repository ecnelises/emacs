;; SPDX-License-Identifier: GPL-3.0-or-later
;; Reserve every destination and collect overwrite decisions before the
;; first write. Writes retain the workspace's disk revision checks.
(library (cf org-output)
  (export publish-text! export-binary!)
  (import (chezscheme) (cf org-export-stack) (only (cf files) absolute-path load-bytes save-bytes ssh-path?) (only (cf recovery) expand-path))
  ;; Async converters never keep locks across idle turns. Confirm one
  ;; version, then compare and replace exactly those bytes at completion.
  (define (export-binary! ctx path start open?)
    (define dest (absolute-path (expand-path path)))
    (when (or (equal? path "") (ssh-path? path)) (error 'org "Choose a local export file"))
    (let ((old (ctx 'with-closed-path dest (lambda () (load-bytes dest 16777216)))))
      (when (and old (not (ctx 'confirm (string-append "Replace " dest "?")))) (error 'org "Cancelled"))
      (start
        (lambda (fresh bytes)
          (fresh 'with-closed-path dest (lambda () (save-bytes dest old bytes)))
          (remember-export! fresh dest)
          (if open? (open-export! fresh dest) (string-append "Exported " dest))))))
  (define (publish-text! ctx outputs)
    (define paths (make-hashtable string-hash string=?))
    (define (save rest actions)
      (if (null? rest) (for-each (lambda (action) (action)) (reverse actions))
          (let ((path (caar rest)) (text (cdar rest)))
            (ctx 'with-output path
              (lambda (old write!)
                (when (and old (not (ctx 'confirm (string-append "Replace " path "?"))))
                  (error 'org-export "Cancelled"))
                (save (cdr rest) (cons (lambda () (write! text)) actions)))))))
    (unless (<= 1 (length outputs) 32) (error 'org-export "Configure one to 32 agenda output files"))
    (for-each
      (lambda (item)
        (let ((key (absolute-path (expand-path (car item)))))
          (when (hashtable-contains? paths key) (error 'org-export "Duplicate export destination"))
          (hashtable-set! paths key #t))) outputs)
    (save outputs '()))
)
