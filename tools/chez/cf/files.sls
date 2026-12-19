;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf files)
  (export load-text save-text)
  (import (chezscheme))
  (define save (foreign-procedure "cf_file_save" (string int u8* size_t u8* size_t) int))

  (define (save-text path previous text)
    (let ((old (string->utf8 (or previous ""))) (data (string->utf8 text)))
      (case (save path (if previous 1 0) old (bytevector-length old)
                  data (bytevector-length data))
        ((1) (void))
        ((0) (error 'save "file changed on disk"))
        ((-2) (error 'save "need a writable, owned regular file with one link"))
        (else (error 'save "cannot write file")))))

  (define (load-text path)
    (and (file-exists? path)
         (begin
           (unless (file-regular? path) (error 'load-text "expected a regular file" path))
           (let ((port (open-file-input-port path)))
             (dynamic-wind void
               (lambda ()
                 (let ((bytes (get-bytevector-all port)))
                   (if (eof-object? bytes) ""
                       (let ((s (utf8->string bytes)))
                         (unless (bytevector=? (string->utf8 s) bytes)
                           (error 'load-text "file is not UTF-8" path))
                         s))))
               (lambda () (close-port port))))))))
