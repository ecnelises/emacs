;; SPDX-License-Identifier: GPL-3.0-or-later
;; Reserve every destination and collect overwrite decisions before the
;; first write. Writes retain the workspace's disk revision checks.
(library (cf org-output)
  (export publish-text!)
  (import (chezscheme) (only (cf files) absolute-path) (only (cf recovery) expand-path))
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
