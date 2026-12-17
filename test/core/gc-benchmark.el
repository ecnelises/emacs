;;; gc-benchmark.el --- Compare full collection pauses -*- lexical-binding: t; -*-

(defun core-benchmark-gc (rounds)
  "Report mark and sweep percentiles over ROUNDS forced collections per graph."
  (let ((gc-cons-threshold most-positive-fixnum)
        (jank-profiler-enabled t))
    (dolist (size '(0 1000000))
      (let ((graph (make-vector size nil)))
        (dotimes (i (/ size 4))
          (let ((offset (* i 4)))
            (aset graph offset i)
            (aset graph (+ offset 2) (cons i graph))
            (aset graph (+ offset 3) (aref graph (+ offset 2)))))
        (dotimes (_ 5) (garbage-collect))
        (jank-profiler-reset)
        (dotimes (_ rounds) (garbage-collect))
        (let ((events (jank-profiler-events)))
          (dolist (kind '(gc-mark gc-sweep))
            (let (times)
              (dolist (event events)
                (when (eq kind (aref event 3))
                  (push (/ (aref event 5) 1e6) times)))
              (unless (= (length times) rounds) (error "Incomplete GC trace"))
              (setq times (sort times #'<))
              (princ (format "%d %s ms p50=%.3f p95=%.3f p99=%.3f\n"
                             size kind
                             (nth (1- (ceiling (* 50 rounds) 100)) times)
                             (nth (1- (ceiling (* 95 rounds) 100)) times)
                             (nth (1- (ceiling (* 99 rounds) 100)) times))))))
        (dotimes (i (/ size 4))
          (let* ((offset (* i 4)) (cell (aref graph (+ offset 2))))
            (unless (and (eq i (car cell)) (eq graph (cdr cell))
                         (eq cell (aref graph (+ offset 3))))
              (error "Broken live graph at %d" offset))))))))

;;; gc-benchmark.el ends here
