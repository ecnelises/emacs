;; SPDX-License-Identifier: GPL-3.0-or-later
;; Infer working directories for local build diagnostics. Neither a
;; command nor a line of output is evaluated or used to change directory.
(library (cf build-paths)
  (export make-build-location-reader build-log-locations build-path-options)
  (import (chezscheme) (cf paths) (only (cf source) find-string))

  (define (join dir name)
    (let ((p (native-path name)))
      (cond ((or (not dir) (path-absolute? p)) p)
            ((or (eq? dir 'invalid) (> (+ (string-length dir) (string-length p)) 4096)) 'invalid)
            (else (path-build dir p)))))

  ;; Recognize literal arguments, including quoted paths with spaces.
  ;; Ignore shell substitutions, redirections and arbitrary pipelines.
  (define (words cmd)
    (let ((n (string-length cmd)))
      (let scan ((i 0) (quote-char #f) (word '()) (out '()))
        (define (finish)
          (if (null? word) out (cons (list->string (reverse word)) out)))
        (cond
          ((= i n) (and (not quote-char) (reverse (finish))))
          (else
           (let ((c (string-ref cmd i)))
             (cond ((memv c '(#\$ #\x60 #\newline #\return)) #f)
                   (quote-char
                    (if (char=? c quote-char) (scan (+ i 1) #f word out)
                        (scan (+ i 1) quote-char (cons c word) out)))
                   ((memv c '(#\' #\")) (scan (+ i 1) c word out))
                   ((char-whitespace? c) (scan (+ i 1) #f '() (finish)))
                   ((memv c '(#\; #\| #\< #\>)) #f)
                   (else (scan (+ i 1) #f (cons c word) out)))))))))

  (define (tool name)
    (let ((base (string-downcase (path-last (native-path name)))))
      (if (equal? (path-extension base) "exe") (path-root base) base)))

  (define (command-directory cmd)
    (define (option args flag)
      (let ((rest (member flag args)))
        (and rest (pair? (cdr rest)) (not (char=? #\- (string-ref (cadr rest) 0))) (cadr rest))))
    (define (directory driver args)
      (cond
        ((equal? driver "cmake") (option args "--build"))
        ((equal? driver "ctest") (option args "--test-dir"))
        ((member driver '("make" "gmake" "mingw32-make" "ninja" "ninja-build"))
         (or (option args "-C") (option args "--directory")
             (exists
               (lambda (arg)
                 (let ((n (string-length arg)))
                   (cond ((and (> n 2) (eqv? 0 (find-string arg "-C" 0))) (substring arg 2 n))
                         ((and (> n 12) (eqv? 0 (find-string arg "--directory=" 0))) (substring arg 12 n))
                         (else #f))))
               args)))
        (else #f)))
    (let ((args (and cmd (words cmd))))
      (and (pair? args)
           (let ((second (member "&&" args)) (driver (tool (car args))))
             (cond ((not second) (directory driver (cdr args)))
                   ;; The default configure-and-build command.
                   ((and (equal? driver "cmake") (pair? (cdr second))
                         (equal? (tool (cadr second)) driver) (not (member "&&" (cddr second))))
                    (directory driver (cddr second)))
                   (else #f))))))

  ;; GNU Make emits a pair of messages, including for recursive invocations.
  ;; Ninja reports a single directory, often relative, with a backtick.
  (define (directory-event line)
    (define entering "Entering directory ")
    (define leaving "Leaving directory ")
    (define sep (find-string line ": " 0))
    (and sep (<= 4 sep 32)
         (let* ((name (substring line 0 sep))
                (sub (find-string name "[" 0))
                (make? (and (member (tool (if sub (substring name 0 sub) name))
                                    '("make" "gmake" "mingw32-make"))
                            (or (not sub)
                                (and (char=? #\] (string-ref name (- sep 1)))
                                     (< (+ sub 2) sep)
                                     (for-all (lambda (c) (char<=? #\0 c #\9))
                                       (string->list (substring name (+ sub 1) (- sep 1))))))))
                (ninja? (member (tool name) '("ninja" "ninja-build")))
                (start (+ sep 2))
                (enter? (and (or make? ninja?) (eqv? start (find-string line entering start))))
                (leave? (and make? (eqv? start (find-string line leaving start)))))
           (and (or enter? leave?)
                (let ((a (+ start (string-length (if enter? entering leaving))))
                      (b (let trim ((n (string-length line)))
                           (if (and (> n start) (char-whitespace? (string-ref line (- n 1))))
                               (trim (- n 1)) (- n 1)))))
                  (and (< (+ a 1) b) (memv (string-ref line a) '(#\' #\x60))
                       (char=? #\' (string-ref line b))
                       (list (cond (ninja? 'ninja) (leave? 'leave) (else 'enter))
                             (if sub (string->number (substring name (+ sub 1) (- sep 1))) 0)
                             (native-path (substring line (+ a 1) b)))))))))

  ;; Recursive Make prefixes directory messages with a depth, not a
  ;; process id. Two children at the same depth can print diagnostics
  ;; concurrently and leave in either order. Keep all possible leaves.
  (define-record-type invocation (fields depth name parent roots (mutable dirs)))
  (define-record-type alternatives (fields name dirs))
  (define (unique items)
    (let ((seen (make-hashtable equal-hash equal?)))
      (filter (lambda (x)
                (and (not (hashtable-contains? seen x))
                     (begin (hashtable-set! seen x #t) #t))) items)))
  (define (build-path-options path)
    (if (string? path) (list path)
        (list-sort string<?
          (unique (filter string?
                    (map (lambda (d) (join d (alternatives-name path))) (alternatives-dirs path)))))))

  (define (make-build-location-reader command parse)
    (define base (command-directory command))
    (define active '())
    (define dirs (list base))
    (define overflow? #f)
    (define (leaves)
      (let ((parents (make-eq-hashtable)))
        (for-each (lambda (job) (hashtable-set! parents (invocation-parent job) #t)) active)
        (remp (lambda (job) (hashtable-contains? parents job)) active)))
    (define (under roots dir)
      (if (path-absolute? dir) (list dir)
          (unique (map (lambda (d) (join d dir)) roots))))
    ;; Make may echo a recipe for a CMake build that never prints a
    ;; directory banner. Only accept literal, standalone invocations.
    (define (recipe line)
      (and (pair? active) (<= (string-length line) 4096)
           (find-string line "--build" 0)
           (let ((args (words line)))
             (and args (>= (length args) 3) (equal? (tool (car args)) "cmake")
                  (equal? (cadr args) "--build") (not (member "&&" args))
                  (not (char=? #\- (string-ref (caddr args) 0)))
                  (list 'cmake 0 (native-path (caddr args)))))))
    (define (update! event)
      (let ((depth (cadr event)) (dir (caddr event)))
        (case (car event)
          ((enter)
           (let* ((parents (filter (lambda (job) (= (+ 1 (invocation-depth job)) depth)) active))
                  (parent (and (pair? parents) (null? (cdr parents)) (car parents)))
                  (roots (under (if (null? parents) (list (and (positive? depth) base))
                                    (apply append (map invocation-roots parents))) dir)))
             (set! active (cons (make-invocation depth dir parent roots roots) active))))
          ((leave)
           (let ((match (find (lambda (job) (and (= depth (invocation-depth job))
                                                (equal? dir (invocation-name job)))) active)))
             (when match (set! active (remq match active)))))
          ((ninja cmake)
           (if (null? active) (set! base dir)
               (let ((jobs (leaves)))
                 (for-each
                   (lambda (job)
                     ;; A second child can start before the first prints
                     ;; its diagnostic. Neither tool identifies its Make
                     ;; parent, and an echoed command has no exit banner.
                     (let ((paths (under (invocation-roots job) dir)))
                       (invocation-dirs-set! job
                         (if (and (eq? (car event) 'ninja) (null? (cdr jobs))
                                  (equal? (invocation-dirs job) (invocation-roots job)))
                             paths
                             (unique (append (invocation-dirs job) paths))))))
                   jobs)))))
        (set! dirs (if (null? active) (list base)
                       (unique (apply append (map invocation-dirs (leaves))))))
        ;; Bound incomplete or malformed logs. Absolute diagnostics are
        ;; independent of the directory history and still work.
        (when (or (> (length active) 256) (> (length dirs) 256))
          (set! overflow? #t) (set! dirs '(invalid)))))
    ;; Keep the immutable directory choices with each row. Never stat a
    ;; path from the log until the user actually requests a jump.
    (lambda (line complete?)
      (let ((event (or (directory-event line) (recipe line))))
        (cond (event (when (and complete? (not overflow?)) (update! event)) #f)
              ((parse line)
               => (lambda (loc)
                    (let* ((name (native-path (car loc)))
                           (file (cond ((path-absolute? name) name)
                                       ((null? (cdr dirs)) (join (car dirs) name))
                                       (else (make-alternatives name dirs)))))
                      (and (not (eq? file 'invalid)) (cons file (cdr loc))))))
              (else #f)))))

  (define (build-log-locations command log parse)
    (let ((locations (make-vector (vector-length log)))
          (resolve (make-build-location-reader command parse)))
      (do ((i 0 (+ i 1))) ((= i (vector-length log)) locations)
        (vector-set! locations i (resolve (vector-ref log i) #t))))))
