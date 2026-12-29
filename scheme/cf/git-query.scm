;; SPDX-License-Identifier: GPL-3.0-or-later
;; Fixed read-only Git operations shared by the browser and project index.
(library (cf git-query)
  (export git-query git-program git-root? git-file-names git-file-member?)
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

  ;; ls-files usually returns one sorted run for untracked files and
  ;; another for the index. Detect the runs instead of relying on Git's
  ;; ordering. Merge in pairs to bound work even with many short runs.
  (define (git-file-names text . progress)
    (define length (string-length text))
    (define poll! (if (null? progress) void (car progress)))
    (define (join runs)
      (poll!)
      (if (null? (cdr runs)) (car runs)
          (let pairs ((rest runs) (next '()))
            (cond ((null? rest) (join next))
                  ((null? (cdr rest)) (join (cons (car rest) next)))
                  (else (pairs (cddr rest) (cons (merge! string<? (car rest) (cadr rest)) next)))))))
    (define (finish rows runs)
      (let ((names (join (cons (reverse! rows) runs))))
        (poll!)
        ;; Unmerged paths can have three entries at different index stages.
        (let deduplicate ((p names))
          (when (and (pair? p) (pair? (cdr p)))
            (if (string=? (car p) (cadr p))
                (begin (set-cdr! p (cddr p)) (deduplicate p))
                (deduplicate (cdr p)))))
        (poll!)
        (list->vector names)))
    (let scan ((a 0) (b 0) (rows '()) (runs '()))
      (when (fxzero? (fxand b 65535)) (poll!))
      (cond
        ((= b length)
         (unless (= a b) (error 'git "Incomplete Git file list"))
         (finish rows runs))
        ((not (char=? (string-ref text b) #\nul)) (scan a (+ b 1) rows runs))
        ((or (= a b) (char=? (string-ref text (- b 1)) #\/)) (scan (+ b 1) (+ b 1) rows runs))
        (else
         (let ((name (substring text a b)))
           (if (and (pair? rows) (string<? name (car rows)))
               (scan (+ b 1) (+ b 1) (list name) (cons (reverse! rows) runs))
               (scan (+ b 1) (+ b 1) (cons name rows) runs)))))))

  ;; Only already-open buffers need a membership query. Keep a single
  ;; ordered vector for both these lookups and the subsequent walk.
  (define (git-file-member? names name)
    (let loop ((lo 0) (hi (vector-length names)))
      (and (< lo hi)
           (let* ((mid (div (+ lo hi) 2)) (entry (vector-ref names mid)))
             (cond ((string=? name entry) #t)
                   ((string<? name entry) (loop lo mid))
                   (else (loop (+ mid 1) hi)))))))

  (define launch (foreign-procedure "cf_git_start" (string string int string) int))
  (define receive (foreign-procedure "cf_git_poll" (u8* int) int))
  (define cancel (foreign-procedure "cf_git_cancel" () void))

  (define (git-query root mode path . progress)
    (define poll! (if (null? progress) void (car progress)))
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
            (poll!)
            (when (>= (milliseconds) timeout) (error 'git "Git query timed out"))
            (let ((n (receive chunk (bytevector-length chunk))))
              (cond ((= n -1)
                     ;; Large lists can take several frames to decode
                     ;; and round-trip. Check for cancellation in between.
                     (let ((bytes (finish)))
                       (poll!)
                       (let ((s (utf8->string bytes)))
                         (poll!)
                         (unless (bytevector=? bytes (string->utf8 s))
                           (error 'git "Git returned non-UTF-8 data"))
                         s)))
                    ((< n 0) (error 'git (format "git ~a exited ~a in ~a"
                                          (case mode ((3) "ls-files") ((0) "status") (else "diff"))
                                          (- -1 n) root)))
                    ((zero? n) (loop total))
                    ((> (+ total n) (* limit 1048576))
                     (error 'git (format "Git output exceeds ~a MiB" limit)))
                    (else (put-bytevector out chunk 0 n) (loop (+ total n)))))))
        cancel)))
)
