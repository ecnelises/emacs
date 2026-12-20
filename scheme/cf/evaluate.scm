;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf evaluate)
  (export scheme-commands worker-command)
  (import (chezscheme) (cf interactive) (cf files) (cf source))
  (define (worker-command)
    (let ((script (absolute-path (path-build (path-parent (car (command-line))) "evaluate.scm"))))
      (unless (file-regular? script) (error 'evaluate "Rebuild the editor to install evaluate.scm"))
      (list (or (getenv "EMACS_CHEZ") "chez") "--script" script)))
  (define (evaluate ctx insert?)
    (unless (eq? (ctx 'mode) 'scheme) (error 'evaluate "Choose a Scheme buffer"))
    (let*-values (((p m) (ctx 'selection))
                  ((region?) (and m (not (= p m))))
                  ((from) (if region? (min p m) 0))
                  ((to) (if region? (max p m) (ctx 'view 'size))))
      (unless (<= 1 (- to from) 262144) (error 'eval "Select 1 to 262144 characters"))
      (unless (ctx 'confirm (if region? "Run selected Scheme as a local process?"
                                "Run all visible Scheme as a local process?"))
        (error 'eval "Cancelled"))
      (ctx 'process "Scheme" (path-parent (absolute-path (ctx 'path))) (worker-command)
           (ctx 'view 'read from to) 10000 65536 "Scheme evaluation failed"
        (lambda (fresh result)
          (cond ((string=? result "") "Scheme completed without output")
                (insert?
                 ;; Append comments after the containing line. Trailing user
                 ;; code must never be commented out by the result.
                 (let* ((s (fresh 'view 'visible))
                        (at (or (find-string s "\n" (if (and (> to 0)
                                          (char=? (string-ref s (- to 1)) #\newline)) (- to 1) to))
                                (string-length s)))
                        (end (if (and (> at 0) (char=? (string-ref s (- at 1)) #\return)) (- at 1) at))
                        (eol (if (< end at) "\r\n" "\n"))
                        (note (with-output-to-string
                                (lambda ()
                                  (let loop ((i 0))
                                    (when (< i (string-length result))
                                      (let ((lf (find-string result "\n" i)))
                                        (display eol) (display ";; => ")
                                        (display (substring result i (or lf (string-length result))))
                                        (when lf (loop (+ lf 1))))))))))
                   (fresh 'apply (vector (vector end end note)) (+ end (string-length note)) #f)
                   "Inserted Scheme result"))
                (else
                 (let ((lines (let loop ((i 0) (out '()))
                                 (let ((lf (find-string result "\n" i)))
                                   (cond ((= i (string-length result)) (reverse out))
                                         (lf (loop (+ lf 1) (cons (substring result i lf) out)))
                                         (else (reverse (cons (substring result i (string-length result)) out))))))))
                   (fresh 'choose "Scheme result" (list->vector lines) 0)
                   "Scheme evaluated")))))))
  (define (scheme-commands)
    (list (session-command "scheme-eval" "Evaluate selected or visible Scheme in a child process."
                           '#("C-c z e") (lambda (ctx) (evaluate ctx #f)))
          (session-command "scheme-eval-insert" "Evaluate Scheme and append result comments."
                           '#("C-c z i") (lambda (ctx) (evaluate ctx #t)))
          (session-command "scheme-repl" "Open the project's interactive Chez interpreter."
                           '#("C-c z z") (lambda (ctx) 'repl)))))
