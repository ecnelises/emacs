;; SPDX-License-Identifier: GPL-3.0-or-later
;; Local path rules also serve the standalone minibuffer, without the
;; native file I/O library.
(library (cf paths)
  (export native-ssh-path? ssh-path? native-path slash-path directory-prefix)
  (import (chezscheme))

  (define (native-ssh-path? path)
    (and (string? path) (>= (string-length path) 13)
         (string=? (substring path 0 13) "ssh+native://")))
  (define (ssh-path? path)
    (or (native-ssh-path? path)
        (and (string? path) (>= (string-length path) 6) (string=? (substring path 0 6) "ssh://"))))
  ;; Git and file URIs use slash separators. Keep filesystem comparisons
  ;; in the spelling returned by current-directory. On Unix a backslash
  ;; can be part of a literal file name.
  (define (separators path from to)
    (if (char=? (directory-separator) #\/) path
        (let ((s (string-copy path)))
          (do ((i 0 (+ i 1))) ((= i (string-length s)) s)
            (when (char=? (string-ref s i) from) (string-set! s i to))))))
  (define (native-path path) (separators path #\/ #\\))
  (define (slash-path path) (separators path #\\ #\/))
  (define (directory-prefix path) (path-build (native-path path) "")))
