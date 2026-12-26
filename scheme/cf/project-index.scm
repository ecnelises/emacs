;; SPDX-License-Identifier: GPL-3.0-or-later
;; Share decoded source between literal search, regexp search and navigation.
;; Every disk lookup re-reads the file. Reusing an index on an mtime/size
;; match would silently miss a same-length edit or a Git checkout.
(library (cf project-index)
  (export make-project-index project-source-text project-source-revision project-source-index
          project-source-mode project-same-language?)
  (import (chezscheme) (only (cf files) load-source-bytes decode-source)
          (only (cf hooks) mode-for-file mode-name)
          (only (cf recovery) content-id) (only (cf syntax) code-mode? language-index syntax-grammar-directory))

  (define-record-type project-source
    (fields version text revision-promise (mutable analysis)))
  (define (project-source-revision source)
    (force (project-source-revision-promise source)))

  ;; Search and reviewed reference edits use the same language selection.
  ;; In particular a #! line can provide the mode of an extensionless file.
  (define (project-source-mode workspace path slot source)
    (define (sample)
      (let* ((entry (force source)) (s (if entry (project-source-text entry) "")))
        (if (> (string-length s) 65536) (substring s 0 65536) s)))
    (mode-name
      (cond (slot (workspace 'mode slot))
            ((equal? "" (path-extension path)) (mode-for-file path sample))
            (else (let ((by-name (mode-for-file path)))
                    (if (code-mode? (mode-name by-name)) (mode-for-file path sample) by-name))))))
  (define (project-same-language? mode language)
    (or (eq? mode language)
        (and (memq mode '(c cpp objc objcpp)) (memq language '(c cpp objc objcpp)))))

  ;; Mode and grammar rules can change independently of the file bytes. Cache the
  ;; definitions and first issue only, never a query's reference positions.
  (define (project-source-index source mode needle)
    (let ((old (project-source-analysis source)) (key (cons mode (syntax-grammar-directory mode))))
      (cond
        ((and (not needle) old (equal? key (car old))) (values (cadr old) '() (cddr old)))
        (else
         (let-values (((defs refs issue) (language-index mode (project-source-text source) needle)))
           (project-source-analysis-set! source (cons key (cons defs issue)))
           (values defs refs issue))))))

  (define (make-project-index workspace view text)
    (define (empty) (make-hashtable equal-hash equal?))
    (define current (empty))
    (define previous (empty))
    (define weight 0)
    ;; At most two generations of 256 entries or 1 MiB of source per
    ;; generation. A disk entry retains the exact bytes and decoded text.
    (define (remember! key source)
      (let* ((version (project-source-version source))
             (size (if (bytevector? version) (bytevector-length version)
                       (string-length (project-source-text source)))))
        (when (<= size 1048576)
          (when (or (>= (hashtable-size current) 256) (> (+ weight size) 1048576))
            (set! previous current)
            (set! current (empty))
            (set! weight 0))
          (hashtable-set! current key source)
          (set! weight (+ weight size)))
        source))
    (lambda (path slot)
      (let* ((key (if slot (workspace 'id slot) path))
             (version (if slot (view 'stamp slot) (load-source-bytes path)))
             (hit (hashtable-ref current key #f))
             (old (or hit (hashtable-ref previous key #f))))
        (and version
             (cond
               ((and old (equal? version (project-source-version old)))
                (if hit old (remember! key old)))
               (else
                (let ((s (string->immutable-string (if slot (text slot) (decode-source path version)))))
                  (remember! key (make-project-source version s (delay (content-id s)) #f))))))))))
