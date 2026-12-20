;; SPDX-License-Identifier: GPL-3.0-or-later
;; A short, private, newline-delimited list of absolute paths. Never pass
;; history data to the Scheme reader, or open files merely to display it.
(library (cf recentf)
  (export make-recent-files recent-path)
  (import (chezscheme) (cf hooks) (cf files))

  (define (recent-path path)
    (let* ((dir (path-parent path))
           (parent (parameterize ((current-directory (if (equal? dir "") "." dir)))
                     (current-directory))))
      (path-build parent (path-last path))))

  (define (take items count)
    (let loop ((all items) (n count) (result '()))
      (if (or (null? all) (zero? n)) (reverse result)
          (loop (cdr all) (- n 1) (cons (car all) result)))))

  (define (decode text)
    (let ((in (open-string-input-port (or text ""))))
      (let loop ((paths '()))
        (let ((s (get-line in)))
          (cond ((eof-object? s) (reverse paths))
                ((path-absolute? s) (loop (cons s paths)))
                (else (error 'recentf "Malformed history file")))))))
  (define (encode paths)
    (with-output-to-string (lambda () (for-each (lambda (s) (display s) (newline)) paths))))

  (define (make-recent-files root lock unlock)
    (define file (and root (string-append root "/recent/paths")))
    (define (update op path)
      (let ((handle (lock root "recent")))
        (unless (> handle 0) (error 'recentf "Cannot lock recent files"))
        (dynamic-wind void
          (lambda ()
            (when (and (file-exists? file) (file-symbolic-link? file))
              (error 'recentf "Invalid history file"))
            (let* ((old (load-source file)) (limit (recent-file-limit))
                   (paths (take (decode old) limit)))
              (case op
                ((list) paths)
                ((record clear)
                 (let ((s (if path (encode (take (cons path (remove path paths)) limit)) "")))
                   (unless (equal? s (or old "")) (save-text file old s)))))))
          (lambda () (unlock handle)))))
    (lambda (op . args)
      (cond
        ((or (not root) (zero? (recent-file-limit)))
         (if (eq? op 'clear) (error 'recentf "Recent files disabled") '()))
        ((eq? op 'record)
         ;; A corrupt cache or concurrent visit must never abort an edit.
         (guard (c (else (void)))
           (let ((path (recent-path (car args))))
             (unless (or (equal? path file) (file-symbolic-link? path)
                         (exists (lambda (c) (memv c '(#\newline #\return))) (string->list path)))
               (update 'record path)))))
        (else (update op #f))))))
