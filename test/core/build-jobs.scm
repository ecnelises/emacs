;; SPDX-License-Identifier: GPL-3.0-or-later
;; Start two real jobs, keep both alive until the picker cancels one,
;; then finish the other. No system build tools or shell sleeps needed.
(import (chezscheme))
(load-shared-object #f)
(define root (cadr (command-line)))
(define exe (caddr (command-line)))
(library-extensions (cons '(".scm" . ".fasl") (library-extensions)))
(library-directories (cons root (library-directories)))
(when (file-regular? (path-build root "editor.fasl")) (load (path-build root "editor.fasl")))
(import (cf build) (cf build-jobs) (cf build-paths) (only (cf tools) milliseconds tool-wait!)
        (only (cf build-marks) index-build-marks)
        (only (cf source) find-string) (only (cf files) save-text native-path))
(define dir (path-build (current-directory) (format "build jobs 测试 ~a" (get-process-id))))
(define child (path-build dir "build.scm"))
(define finish (path-build dir "finish"))
(define query "")
(define input "")
(define question #f)
(define jumped #f)
(define title #f)
(define (check expected actual)
  (unless (equal? expected actual) (error 'build "Unexpected result" expected actual)))
(define (contains? s part) (and (find-string s part 0) #t))
(define (locations command . lines)
  (vector->list (build-log-locations command (list->vector lines) build-location)))
(define (here file) (list (native-path file) 2 3))
(check (list (here "out debug/foo.c"))
       (locations "cmake -S . -B \"out debug\" && cmake --build \"out debug\"" "foo.c:2:3: error"))
(check (list (here "foo.c")) (locations "cmake --build --preset daily" "foo.c:2:3: error"))
(check (list (here "foo.c")) (locations "echo 'make -C other'" "foo.c:2:3: error"))
(check (list (here "out 测试/foo.c")) (locations "ninja.exe -C 'out 测试'" "foo.c(2,3): error"))
(check (list (here "obj/foo.c")) (locations "make --directory=obj" "foo.c:2:3: error"))
(check #f (build-location "[1/1] cd out && cmake -E echo \"foo.c:2:3: error\""))
(check (list #f (here "out/foo.c") #f (here "out/sub/foo.c") #f (here "out/foo.c") #f (here "foo.c"))
       (locations "make" "make: Entering directory 'out'" "foo.c:2:3: error"
                  "make[1]: Entering directory 'sub'" "foo.c:2:3: error"
                  "make[1]: Leaving directory 'sub'" "foo.c:2:3: error"
                  "make: Leaving directory 'out'" "foo.c:2:3: error"))
(check (list #f (here "obj/../foo.c") (list child 2 3))
       (locations "ninja -C obj" "ninja: Entering directory `obj'" "../foo.c:2:3: error"
                  (string-append child ":2:3: error")))
(check (list #f (here "foo.c"))
       (locations "tool" "xmake: Entering directory 'out'" "foo.c:2:3: error"))
;; A make[1] can exit before a sibling that entered later. Keep the
;; directory options on older rows when that happens.
(let* ((log (locations "make -j2"
              "make: Entering directory 'out'"
              "make[1]: Entering directory 'a'"
              "make[1]: Entering directory 'b'"
              "foo.c:2:3: error"
              (string-append child ":2:3: error")
              "make[1]: Leaving directory 'a'"
              "foo.c:2:3: error"
              "make[2]: Entering directory 'sub'"
              "foo.c:2:3: error"
              "make[2]: Leaving directory 'sub'"
              "make[1]: Leaving directory 'b'"
              "foo.c:2:3: error")))
  (check (map native-path '("out/a/foo.c" "out/b/foo.c"))
         (build-path-options (car (list-ref log 3))))
  (check #f (index-build-marks dir #f (vector (append (list-ref log 3) '(2)))))
  (check (list child 2 3) (list-ref log 4))
  (check (here "out/b/foo.c") (list-ref log 6))
  (check (here "out/b/sub/foo.c") (list-ref log 8))
  (check (here "out/foo.c") (list-ref log 11)))
(check (list #f #f (here "same/foo.c"))
       (locations "gmake" "gmake[1]: Entering directory 'same'"
                  "gmake[1]: Entering directory 'same'" "foo.c:2:3: error"))
(let ((log (locations "make -j2"
             "make[1]: Entering directory 'left'"
             "make[1]: Entering directory 'right'"
             "ninja: Entering directory `obj'"
             "cmake --build \"out debug\" --parallel 2"
             "ninja: Entering directory `gen'"
             "foo.c:2:3: error"
             "make[1]: Leaving directory 'right'"
             "cmake --build $(untrusted)"
             "cmake --build other && echo ignored"
             "foo.c:2:3: error")))
  (define (choices dirs)
    (list-sort string<? (map (lambda (d) (native-path (string-append d "/foo.c"))) dirs)))
  (check (choices '("left" "left/obj" "left/out debug" "left/gen"
                    "right" "right/obj" "right/out debug" "right/gen"))
         (build-path-options (car (list-ref log 5))))
  (check (choices '("left" "left/obj" "left/out debug" "left/gen"))
         (build-path-options (car (list-ref log 9)))))
;; A preview can see a complete-looking directory event before its
;; newline arrives. Only a complete row may update the directory stack.
(let ((log (make-build-log "make" build-location)))
  (define (feed! s)
    (let ((b (string->utf8 s))) (log b (bytevector-length b))))
  (define (snapshot dropped length path)
    (let-values (((labels locs lost) (log)))
      (check dropped lost)
      (check length (vector-length labels))
      (check length (vector-length locs))
      (when path (check (here path) (vector-ref locs (- length 1))))))
  (feed! "make: Entering directory 'out'")
  (snapshot 0 1 #f)
  (snapshot 0 1 #f)
  (feed! "\nmake[1]: Entering directory 'src'\r\n")
  ;; Split a multi-byte path and an ANSI sequence at every byte.
  (for-each (lambda (byte) (log (u8-list->bytevector (list byte)) 1))
    (bytevector->u8-list (string->utf8 "\x1b;[1mninja: Entering directory `编译'\x1b;[0m\n")))
  (do ((i 0 (+ i 1))) ((= i 1000)) (feed! "x\n"))
  (feed! "leaf.c:2:3: error")
  (snapshot 4 1000 "out/src/编译/leaf.c")
  (feed! "\nmake[1]: Leaving directory 'src'\nouter.c:2:3: warning\n")
  (snapshot 6 1000 "out/outer.c")
  (feed! (make-string 262145 #\x))
  (snapshot 1007 0 #f)
  (feed! "bogus.c:1:1: error\nouter.c:2:3: error\n")
  (snapshot 1007 1 "out/outer.c")
  (feed! "make: Leaving directory 'out'\nroot.c:2:3: error")
  (snapshot 1007 3 "root.c"))

(define (pick label search)
  (set! title label)
  (let-values (((labels jobs count) (search query)))
    (check 1 count)
    (vector-ref jobs 0)))
(define jobs
  (make-build-jobs
    (lambda () dir)
    (lambda (s) (set! question s) input)
    (lambda (s lines cursor) (- (vector-length lines) 1))
    pick
    (lambda (directory started path row col unit) (set! jumped (list directory path row col)))
    (lambda (mode) (error 'build "Unexpected script"))))
(define (wait-for pred)
  (let ((deadline (+ (milliseconds) 15000)))
    (let loop ()
      (jobs 'poll)
      (unless (pred)
        (when (> (milliseconds) deadline) (error 'build "Timed out" (build-progress) (jobs 'output)))
        (tool-wait! deadline)
        (loop)))))
(define (command name) (format "\"~a\" --script build.scm ~a" exe name))
(define (progress? s)
  (exists (lambda (x) (and (equal? dir (car x)) (contains? (cdr x) s))) (build-progress)))
(define code
  '(begin
     (import (chezscheme))
     (define first? (equal? (cadr (command-line)) "alpha"))
     (display (if first? "[1/3] alpha\nalpha.c:2:3: error: alpha\n"
                  (string-append "[ 40%] beta\nbeta.c:7: note: no warning: expected\n"
                    "beta.c:6: warning: beta\n2>beta.c(4,5): error C2660: beta\n"
                    "beta.c:4:5: warning: beta\n")))
     (flush-output-port)
     (let loop ()
       (unless (file-exists? "finish")
         (sleep (make-time 'time-duration 10000000 0))
         (loop)))
     (display (if first? "alpha done\n" "beta done\n"))))
(mkdir dir)
(dynamic-wind
  void
  (lambda ()
    (save-text child #f (format "~s\n" code))
    (set! input (command "alpha"))
    (jobs 'compile)
    (set! input (command "beta"))
    (jobs 'test)
    (wait-for (lambda () (and (progress? "1/3") (progress? "40%"))))
    (check 2 (length (build-progress)))
    (check #t (contains? (jobs 'output) "beta.c:4:5"))
    (set! query "alpha")
    (check #t (contains? (jobs 'builds) "alpha.c:2:3"))
    (check #t (contains? (jobs 'output) "alpha.c:2:3"))
    (check #t (contains? (jobs 'stop) "Job stopped"))
    (check "Stop job" title)
    (check #t (jobs 'running?))
    (check 1 (length (build-progress)))
    (check #t (progress? "40%"))
    (save-text finish #f "go")
    (wait-for (lambda () (not (jobs 'running?))))
    (check '() (build-progress))
    ;; A later finish in a different job must not change the chosen log.
    (check '() (jobs 'diagnostics))
    (set! query "beta")
    (check "beta done" (jobs 'builds))
    (let* ((report (cdr (assoc dir (jobs 'diagnostics)))) (path (path-build dir "beta.c")))
      (let-values (((time lines) (report path)))
        (check #t (time? time))
        (check 2 (hashtable-size lines))
        (check 2 (hashtable-ref lines 3 #f))
        (check 1 (hashtable-ref lines 5 #f)))
      (let-values (((time other) (report (path-build dir "alpha.c")))) (check #f other)))
    (jobs 'previous-error)
    (check (list dir "beta.c" 4 5) jumped)
    (set! query "alpha")
    (check #t (contains? (jobs 'builds) "alpha.c:2:3"))
    (check '() (jobs 'diagnostics))
    ;; Defaults are shared across launches, but not between test and compile.
    (set! input "")
    (jobs 'compile)
    (check #t (contains? question "alpha"))
    (jobs 'test)
    (check #t (contains? question "beta"))
    (jobs 'stop-all)
    (check #f (jobs 'running?))
    (check '() (build-progress))
    (display "Concurrent local build selection, progress, stop, logs and error navigation passed\n"))
  (lambda ()
    (jobs 'stop-all)
    (for-each (lambda (p) (when (file-exists? p) (delete-file p))) (list finish child))
    (delete-directory dir)))
