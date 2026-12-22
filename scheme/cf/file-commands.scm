;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf file-commands)
  (export file-commands)
  (import (chezscheme) (cf interactive) (cf arguments) (cf files))

  ;; The file may have changed since the visitor opened it. Show the
  ;; current on-disk version here. The writer repeats its own checks.
  (define (difference before after)
    (define (snippet s i)
      (if (= i (string-length s)) "<end>"
          (format "~s" (substring s i (min (string-length s) (+ i 36))))))
    (let loop ((i 0) (line 1))
      (cond ((and (= i (string-length before)) (= i (string-length after))) "Identical. ")
            ((or (= i (string-length before)) (= i (string-length after))
                 (not (char=? (string-ref before i) (string-ref after i))))
             (format "Line ~a  -~a  +~a. " line (snippet before i) (snippet after i)))
            (else (loop (+ i 1) (if (char=? #\newline (string-ref before i)) (+ line 1) line))))))

  (define (save-some ctx)
    (define (eligible? i)
      (and (ctx 'dirty? i) (not (ctx 'untitled? i)) (not (ssh-path? (ctx 'buffer-path i)))))
    (define (save picked)
      (if (null? picked) "Saved 0 buffers" (ctx 'save-selected picked)))
    (if (current-prefix-argument) 'save-all
        (let loop ((rest (filter eligible? (iota (ctx 'count)))) (picked '()))
          (if (null? rest) (save picked)
              (let* ((i (car rest)) (path (ctx 'buffer-path i))
                     (question (format "Save file ~a? [y n ! . q d] " path)))
                (let ask ((info ""))
                  (case (ctx 'read-key (string-append info question))
                    ((#\y #\Y #\space) (loop (cdr rest) (cons i picked)))
                    ((#\n #\N #\delete #\backspace) (loop (cdr rest) picked))
                    ((#\!) (save (append rest picked)))
                    ((#\.) (save (cons i picked)))
                    ((#\q #\Q #\return #\newline) (save picked))
                    ((#\x7 #\esc) (error 'save "Cancelled. No files saved"))
                    ((#\d) (ask (difference (or (load-text path) "") (ctx 'buffer-text i))))
                    (else (ask "y save, n skip, ! all, . last, q stop, d diff. ")))))))))

  (define (insert-file ctx)
    (let*-values (((p m) (ctx 'selection)) ((path) (ctx 'read-file "Insert file"))
                  ((s) (or (load-text path) (error 'insert-file "No such file")))
                  ((end) (+ p (string-length s))))
      (ctx 'apply (vector (vector p p s)) p #f)
      (ctx 'remember-mark end)
      (format "Inserted ~a characters" (string-length s))))

  (define (file-commands)
    (list (counted-command "save-some-buffers" "Choose which changed files to save. With prefix save all."
            '#("C-x s") save-some)
          (session-command "save-all-buffers" "Save every changed file without querying." '#()
            (lambda (ctx) 'save-all))
          (session-command "insert-file" "Insert a file after point and set mark at its end."
            '#("C-x i") insert-file))))
