;; SPDX-License-Identifier: GPL-3.0-or-later
;; Fixed read-only Git operations shared by the browser and project index.
(library (cf git-query)
  (export git-query git-program git-root?)
  (import (chezscheme) (only (cf recovery) milliseconds) (only (cf development) resolve-program))

  ;; Linked worktrees have a gitfile. An empty .git directory is not
  ;; sufficient to use its parent as a repository.
  (define (git-root? root)
    (let ((git (path-build root ".git")))
      (and (not (file-symbolic-link? git))
           (or (file-regular? git) (file-regular? (path-build git "HEAD"))))))

  ;; Finder's default PATH can expose just the developer-tools shim. Use
  ;; the same executable for queries and actions, without running a shell.
  (define (git-program)
    (let ((path (resolve-program "git")))
      (or (and (memq (machine-type) '(ta6osx a6osx tarm64osx arm64osx))
               (or (equal? (or (getenv "PATH") "") "") (equal? path "/usr/bin/git"))
               (or (resolve-program "/opt/homebrew/bin/git")
                   (resolve-program "/usr/local/bin/git")
                   (resolve-program "/usr/bin/git")))
          path (error 'git "Cannot start Git. Check Git on PATH"))))

  (define launch (foreign-procedure "cf_git_start" (string string int string) int))
  (define receive (foreign-procedure "cf_git_poll" (u8* int) int))
  (define cancel (foreign-procedure "cf_git_cancel" () void))

  (define (git-query root mode path)
    (define limit (case mode ((3) 16) ((0) 8) (else 2)))
    (define timeout (+ (milliseconds) (if (memv mode '(0 3)) 5000 2000)))
    (define chunk (make-bytevector 32768))
    (let-values (((out finish) (open-bytevector-output-port)))
      (dynamic-wind
        (lambda ()
          (when (zero? (launch (git-program) root mode path))
            (error 'git "Cannot start Git. Check Git on PATH")))
        (lambda ()
          (let loop ((total 0))
            (when (>= (milliseconds) timeout) (error 'git "Git query timed out"))
            (let ((n (receive chunk (bytevector-length chunk))))
              (cond ((= n -1)
                     (let* ((bytes (finish)) (s (utf8->string bytes)))
                       (unless (bytevector=? bytes (string->utf8 s))
                         (error 'git "Git returned non-UTF-8 data"))
                       s))
                    ((< n 0) (error 'git (format "git ~a exited ~a in ~a"
                                          (case mode ((3) "ls-files") ((0) "status") (else "diff"))
                                          (- -1 n) root)))
                    ((zero? n) (sleep (make-time 'time-duration 2000000 0)) (loop total))
                    ((> (+ total n) (* limit 1048576))
                     (error 'git (format "Git output exceeds ~a MiB" limit)))
                    (else (put-bytevector out chunk 0 n) (loop (+ total n)))))))
        cancel)))
)
