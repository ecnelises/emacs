;; SPDX-License-Identifier: GPL-3.0-or-later
;; Publish a validated directory edit with exclusive moves. A crash
;; must leave a readable map from every temporary to both pathnames.
(library (cf rename-batch)
  (export make-rename-step rename-step-source rename-step-destination
          rename-step-previous mkdir-private publish-rename-batch!)
  (import (chezscheme) (cf files))

  ;; Source is the reviewed (path . stamp) cell. An inverse step keeps
  ;; that exact pre-move cell so undo cannot bless an intervening edit.
  (define-record-type rename-step (fields source destination previous))
  (define-record-type transfer (fields step temporary (mutable current)))

  (define (mkdir-private root prefix)
    (let loop ((n 0))
      (when (> n 64) (error 'dired "Cannot allocate a temporary directory"))
      (let ((path (path-build root (format "~a-~a-~a" prefix (get-process-id) (random #x3fffffff)))))
        (if (file-exists? path #f) (loop (+ n 1)) (begin (mkdir path #o700) path)))))

  (define (moved-stamp path before)
    (define now (file-version path))
    ;; Device, inode, size and mtime must survive the move. Never carry a
    ;; new writer's version into a rollback when the name was replaced.
    (unless (and now (for-all (lambda (i) (= (bytevector-u64-native-ref now i)
                                             (bytevector-u64-native-ref before i)))
                              '(0 8 16 24 32)))
      (error 'wdired "File changed during rename"))
    now)

  (define (publish-rename-batch! root plan publish-file! restored!)
    (define (from step) (car (rename-step-source step)))
    (define stage (mkdir-private root ".rev-rename"))
    (define transfers
      (map (lambda (step i)
             (make-transfer step (path-build stage (number->string i)) (rename-step-source step)))
           plan (iota (length plan))))
    (define trail '())
    (define manifest (path-build stage "RECOVER.txt"))
    (define version #f)
    (define (write-plan!)
      (define contents
        (with-output-to-string
          (lambda ()
            (display "Rev Emacs directory changes\n")
            (display "Check the numbered files and both paths before restoring.\n")
            (display "Slot  File ID  Size in bytes  Original -> Destination\n")
            (for-each
              (lambda (item)
                (let* ((step (transfer-step item)) (stamp (cdr (rename-step-source step))))
                  (printf "~a  ~a  ~a  ~s -> ~s\n"
                          (path-last (transfer-temporary item))
                          (bytevector-u64-native-ref stamp 8)
                          (bytevector-u64-native-ref stamp 16)
                          (from step) (rename-step-destination step))))
              transfers))))
      (save-text manifest #f contents)
      (set! version (file-version manifest)))
    (define (move! item dest forward?)
      (let* ((row (or (transfer-current item) (error 'wdired "Missing file version")))
             (path (car row)) (stamp (cdr row)))
        (publish-file! 'rename path dest stamp)
        ;; Record success before the fallible stat. If we cannot
        ;; identify the moved file, leave it in place for inspection.
        (when forward? (set! trail (cons (cons item path) trail)))
        (transfer-current-set! item #f)
        (transfer-current-set! item (cons dest (moved-stamp dest stamp)))))
    (define (cleanup!)
      (guard (c (else (void)))
        (when (and version (equal? version (file-version manifest))) (delete-file manifest))
        (delete-directory stage)))
    (define (rollback! reason)
      (define failed? #f)
      (define changes '())
      (for-each
        (lambda (op)
          (guard (c (else (transfer-current-set! (car op) #f) (set! failed? #t)))
            (let* ((item (car op)) (path (cdr op)) (step (transfer-step item)))
              (move! item path #f)
              (when (equal? path (from step))
                (set! changes (cons (cons (rename-step-source step) (cdr (transfer-current item)))
                                    changes))))))
        trail)
      (restored! root changes)
      (if failed?
          (error 'wdired (format "Rename interrupted. Check ~s" manifest))
          (begin (cleanup!) (raise reason))))
    (guard (c (else (rollback! c)))
      (write-plan!)
      (for-each (lambda (item) (move! item (transfer-temporary item) #t)) transfers)
      (for-each (lambda (item) (move! item (rename-step-destination (transfer-step item)) #t))
                transfers)
      (let ((inverse (map (lambda (item)
                            (let ((step (transfer-step item)))
                              (make-rename-step (transfer-current item) (from step) (rename-step-source step))))
                          transfers)))
        (cleanup!)
        inverse))))
