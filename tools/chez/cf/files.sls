;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf files)
  (export load-text load-source save-text absolute-path)
  (import (chezscheme))
  (define save (foreign-procedure "cf_file_save" (string int u8* size_t u8* size_t) int))

  ;; Resolve the parent only. Guarded writes check the last component.
  (define (absolute-path path)
    (let* ((dir (path-parent path))
           (parent (parameterize ((current-directory (if (equal? dir "") "." dir)))
                     (current-directory))))
      (path-build parent (path-last path))))

  (define (save-text path previous text)
    (let ((old (string->utf8 (or previous ""))) (data (string->utf8 text)))
      (case (save path (if previous 1 0) old (bytevector-length old)
                  data (bytevector-length data))
        ((1) (void))
        ((0) (error 'save "file changed on disk"))
        ((-2) (error 'save "need a writable, owned regular file with one link"))
        (else (error 'save "cannot write file")))))

  (define (load-text path) (read-file path #f))
  (define (load-source path) (read-file path 2097152))

  (define (read-file path limit)
    (and (file-exists? path)
         (begin
           (unless (file-regular? path) (error 'load-text "expected a regular file" path))
           (let ((port (open-file-input-port path)))
             (dynamic-wind void
               (lambda ()
                 (let* ((size (and limit (port-length port)))
                        (bytes (cond ((not limit) (get-bytevector-all port))
                                     ((> size limit) (error 'load-source "too large" path))
                                     (else (get-bytevector-n port (+ size 1))))))
                   (when (and limit (not (eof-object? bytes)))
                     (unless (= size (bytevector-length bytes))
                       (error 'load-source "size changed" path))
                     (do ((i 0 (+ i 1))) ((= i size))
                       (when (zero? (bytevector-u8-ref bytes i))
                         (error 'load-source "binary file" path))))
                   (if (eof-object? bytes) ""
                       (let ((s (utf8->string bytes)))
                         (unless (bytevector=? (string->utf8 s) bytes)
                           (error 'load-text "file is not UTF-8" path))
                         s))))
               (lambda () (close-port port))))))))
