;; SPDX-License-Identifier: GPL-3.0-or-later
;; Infer working directories for local build diagnostics. Neither a
;; command nor a line of output is evaluated or used to change directory.
(library (cf build-paths)
  (export build-log-locations)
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
                                     (for-all char-numeric?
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
                       (cons (cond (ninja? 'ninja) (leave? 'leave) (else 'enter))
                             (native-path (substring line (+ a 1) b)))))))))

  (define (build-log-locations command log parse)
    (define base (command-directory command))
    (define stack '())
    (define (current) (if (null? stack) base (cdar stack)))
    ;; The chooser can jump backwards or straight to an arbitrary row.
    ;; Record each location in log order before navigation begins.
    (let ((locations (make-vector (vector-length log) #f)))
      (do ((i 0 (+ i 1))) ((= i (vector-length log)) locations)
        (let* ((line (vector-ref log i)) (event (directory-event line)))
          (cond (event
                 (let ((dir (cdr event)))
                   (case (car event)
                     ((enter) (set! stack (cons (cons dir (join (and (pair? stack) (current)) dir)) stack)))
                     ((leave) (let ((match (assoc dir stack)))
                                (when match (set! stack (remq match stack)))))
                     ((ninja) (if (null? stack) (set! base dir)
                                  (set-cdr! (car stack) (join (caar stack) dir)))))))
                ((parse line)
                 => (lambda (loc)
                      (let ((file (join (current) (car loc))))
                        (when (string? file)
                          (vector-set! locations i (cons file (cdr loc)))))))))))))
