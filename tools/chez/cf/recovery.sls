;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf recovery)
  (export open-workspace)
  (import (chezscheme) (cf files))
  (define lock (foreign-procedure "cf_draft_lock" (string string u8*) int))
  (define digest (foreign-procedure "cf_draft_digest" (u8* size_t u8*) void))

  (define (hex fill!)
    (let ((out (make-bytevector 65)))
      (fill! out)
      (substring (utf8->string out) 0 64)))

  (define (directory root path)
    (and root
         (string-append root "/"
           (hex (lambda (out)
                  (case (lock root path out)
                    ((1) (void))
                    ((0) (error 'recovery "Already open in a Chez workspace" path))
                    (else (error 'recovery "Cannot lock private draft directory" root path))))))))

  ;; A draft is plain UTF-8. Its filename identifies the *disk* revision.
  (define (draft-name dir base)
    (and dir
         (string-append dir "/"
           (if base
               (let ((bytes (string->utf8 base)))
                 (hex (lambda (out) (digest bytes (bytevector-length bytes) out))))
               "new")
           ".draft")))

  (define (pending dir expected recover?)
    (when dir
      (for-each
        (lambda (name)
          (let ((n (string-length name)) (path (string-append dir "/" name)))
            (when (and (>= n 6) (string=? ".draft" (substring name (- n 6) n)))
              (unless (equal? expected path)
                (error 'recovery "Disk version changed. Move draft aside and compare" path))
              (unless recover?
                (error 'recovery "Unsaved draft. Restart with --recover before file paths" path)))))
        (directory-list dir)))
    (and expected (load-text expected)))

  (define (milliseconds)
    (let ((t (current-time 'time-monotonic)))
      (+ (* 1000 (time-second t)) (quotient (time-nanosecond t) 1000000))))

  (define (open-workspace args)
    (define recover? (and (pair? args) (equal? "--recover" (car args))))
    (define paths (list->vector (if recover? (cdr args) args)))
    (define n (vector-length paths))
    (define root
      (let ((s (getenv "CHEZ_EDITOR_STATE")))
        (cond ((equal? s "off") #f)
              ((and s (path-absolute? s)) s)
              (s (error 'recovery "Use an absolute state directory or off"))
              (else (string-append (getenv "HOME") "/.chez-editor")))))
    (unless (<= 1 n 16) (error 'workspace "give 1–16 file paths"))
    (let* ((dirs (vector-map (lambda (p) (directory root p)) paths))
           (original (vector-map load-text paths))
           (names (vector-map draft-name dirs original))
           (drafts (vector-map (lambda (d p) (pending d p recover?)) dirs names))
           (saved (make-vector n 0)) (written (make-vector n 0))
           (indices (iota n)) (last (milliseconds)))
      (define (clear! i)
        (when (vector-ref drafts i)
          (let ((path (vector-ref names i)))
            (when (file-exists? path)
              (unless (equal? (load-text path) (vector-ref drafts i))
                (error 'recovery "Draft changed externally. Move it aside before cleanup" path))
              (delete-file path)))
          (vector-set! drafts i #f))
        (vector-set! written i (vector-ref saved i)))
      ;; A full disk or a conflict on one draft must not skip later buffers.
      (define (checkpoint-all write!)
        (let ((failure #f))
          (for-each
            (lambda (i)
              (guard (c (else (set! failure i))) (write! i)))
            indices)
          (when failure
            (error 'recovery (format "Draft write failed for buffer ~a" (+ 1 failure))))))
      (define (attach run text switch view)
        (define (checkpoint i)
          (let ((stamp (view 'stamp i)))
            (unless (= stamp (vector-ref written i))
              (if (= stamp (vector-ref saved i))
                  (clear! i)
                  (let ((s (text i)))
                    (save-text (vector-ref names i) (vector-ref drafts i) s)
                    (vector-set! drafts i s)
                    (vector-set! written i stamp))))))
        (for-each
          (lambda (i)
            (let ((s (vector-ref drafts i)))
              (when s
                (switch i)
                (view 'seek (view 'size) 0)
                (run "insert-text" s)
                (vector-set! written i (view 'stamp i)))))
          indices)
        (switch 0)
        (lambda (op . args)
          (case op
            ((dirty?) (let ((i (car args))) (not (= (view 'stamp i) (vector-ref saved i)))))
            ((save)
             (let* ((i (car args)) (s (text i)) (name (draft-name (vector-ref dirs i) s)))
               (save-text (vector-ref paths i) (vector-ref original i) s)
               (vector-set! original i s)
               (vector-set! saved i (view 'stamp i))
               (guard (c (else
                          (vector-set! drafts i #f)
                          (vector-set! written i (view 'stamp i))
                          (vector-set! names i name)
                          (error 'recovery "File saved but old draft could not be removed")))
                 (clear! i))
               (vector-set! names i name)))
            ((discard) (for-each clear! indices))
            ((tick idle flush)
             (when root
               (let ((now (milliseconds)))
                 (when (or (eq? op 'flush) (>= (- now last) (if (eq? op 'idle) 400 3000)))
                   (set! last now)
                   (checkpoint-all checkpoint))))))))
      (values paths original attach))))
