;; SPDX-License-Identifier: GPL-3.0-or-later
;; Keep recurrence in civil days. Local clock changes must not shift dates.
(library (cf org-calendar)
  (export org-month-names org-day-names org-tree-levels org-datetree
          org-day parse-day read-day stamp-day clock? repeat-rule
          advance-day advance-month days-between repeat-after-completion repeat-on-day?)
  (import (chezscheme) (cf org-outline))

  (define (org-day d)
    (format "~4,'0d-~2,'0d-~2,'0d" (date-year d) (date-month d) (date-day d)))
  (define (number s a b)
    (let loop ((i a) (x 0))
      (if (= i b) x
          (let ((c (string-ref s i)))
            (and (char<=? #\0 c #\9)
                 (loop (+ i 1) (+ (* 10 x) (- (char->integer c) 48))))))))
  (define (civil day month year)
    (and day month year (<= 1 year 9999)
         (guard (e (else #f)) (make-date 0 0 0 12 day month year 0))))
  (define (parse-day s)
    (and (= (string-length s) 10)
         (char=? (string-ref s 4) #\-) (char=? (string-ref s 7) #\-)
         (civil (number s 8 10) (number s 5 7) (number s 0 4))))
  (define (read-day s now)
    (or (cond
          ((string-ci=? s "today") now)
          ((and (<= 2 (string-length s) 5) (memv (string-ref s 0) '(#\- #\+)))
           (let ((days (number s 1 (string-length s))))
             (and days (advance-day now (if (starts? s "-") (- days) days)))))
          (else (parse-day s)))
        (error 'org "Expected YYYY-MM-DD, today, +N, -N or - to clear")))

  (define (stamp-day d)
    (string-append (org-day d) " "
      (vector-ref '#("Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat") (date-week-day d))))

  (define (clock? s)
    (and (= 5 (string-length s)) (char=? #\: (string-ref s 2))
         (<= 0 (or (number s 0 2) -1) 23) (<= 0 (or (number s 3 5) -1) 59)))

  ;; Return #f for non-repeat tokens, but never silently turn a broken or
  ;; unsupported repeater into a one-shot task.
  (define (repeat-rule token)
    (define n (string-length token))
    (define mode (cond ((starts? token "++") 'catch-up)
                       ((starts? token ".+") 'restart)
                       ((starts? token "+") 'step)
                       (else #f)))
    (define offset (if (eq? mode 'step) 1 2))
    (and mode
         (let ((unit (string-ref token (- n 1)))
               (count (and (<= 1 (- n offset 1) 4) (number token offset (- n 1)))))
           (unless (and count (> count 0) (memv unit '(#\d #\w #\m #\y)))
             (error 'org "Use +N, ++N or .+N with d, w, m or y"))
           (list mode count unit))))

  (define (civil-utc d)
    (date->time-utc (civil (date-day d) (date-month d) (date-year d))))

  (define (days-between a b)
    (div (- (time-second (civil-utc b)) (time-second (civil-utc a))) 86400))

  (define (advance-day date days)
    (let ((d (time-utc->date (add-duration (civil-utc date) (make-time 'time-duration 0 (* 86400 days))) 0)))
      (unless (<= 1 (date-year d) 9999) (error 'org "Date outside Org range"))
      d))

  (define org-month-names '#("January" "February" "March" "April" "May" "June"
                    "July" "August" "September" "October" "November" "December"))
  (define org-day-names '#("Sunday" "Monday" "Tuesday" "Wednesday" "Thursday" "Friday" "Saturday"))
  (define (org-tree-levels grouping)
    (define order '(year quarter month week day))
    (cond ((or (not grouping) (null? grouping)) '(year month day))
          ((eq? grouping 'month) '(year month))
          ((eq? grouping 'week) '(year week day))
          ((and (list? grouping) (for-all (lambda (item) (memq item order)) grouping))
           (filter (lambda (item) (memq item grouping)) order))
          (else #f)))

  ;; ISO weeks belong to their Thursday's month and year. When the
  ;; month is omitted, count 13-week quarters and put week 53 in Q4.
  (define (org-datetree d grouping)
    (define levels (or (org-tree-levels grouping) (error 'org "Invalid date tree")))
    (define weekly? (memq 'week levels))
    (define anchor (if weekly? (advance-day d (- 4 (+ 1 (mod (- (date-week-day d) 1) 7)))) d))
    (define year (date-year anchor))
    (define month (date-month anchor))
    (define week (and weekly? (+ 1 (div (days-between (civil 1 1 year) anchor) 7))))
    (define quarter (if (and weekly? (not (memq 'month levels)))
                        (min 4 (+ 1 (div (- week 1) 13))) (+ 1 (div (- month 1) 3))))
    (map (lambda (level)
           (case level
             ((year) (number->string year))
             ((quarter) (format "~a-Q~a" year quarter))
             ((month) (format "~a-~2,'0d ~a" year month (vector-ref org-month-names (- month 1))))
             ((week) (format "~a-W~2,'0d" year week))
             ((day) (string-append (org-day d) " " (vector-ref org-day-names (date-week-day d))))))
         levels))

  (define (month-index d) (+ (* 12 (date-year d)) (- (date-month d) 1)))

  ;; Clamp the day of month without spilling into the month after the target.
  (define (advance-month date months)
    (let* ((index (+ (month-index date) months))
           (year (div index 12)) (month (+ 1 (mod index 12))))
      (let loop ((day (date-day date)))
        (or (civil day month year)
            (and (> day 28) (loop (- day 1)))
            (error 'org "Date outside Org range")))))

  (define (step date rule n)
    (let ((amount (* n (cadr rule))))
      (case (caddr rule)
        ((#\d) (advance-day date amount))
        ((#\w) (advance-day date (* 7 amount)))
        ((#\m) (advance-month date amount))
        ((#\y) (advance-month date (* 12 amount))))))

  ;; Estimate the number of complete intervals directly, even for old
  ;; timestamps. For month/year intervals compare the clamped date as well.
  (define (index start rule date)
    (define unit (caddr rule))
    (define count (cadr rule))
    (if (memv unit '(#\d #\w))
        (div (- (time-second (civil-utc date)) (time-second (civil-utc start)))
             (* (if (char=? unit #\w) 7 1) 86400 count))
        (div (- (month-index date) (month-index start))
             (* (if (char=? unit #\y) 12 1) count))))

  (define (repeat-after-completion start rule today)
    (case (car rule)
      ((step) (step start rule 1))
      ((restart) (step today rule 1))
      ((catch-up)
       (let* ((k (max 1 (index start rule today))) (d (step start rule k)))
         (if (string>? (org-day d) (org-day today)) d (step start rule (+ 1 k)))))))

  (define (repeat-on-day? start rule date)
    (and rule (not (eq? (car rule) 'restart))
         (let ((k (index start rule date)))
           (and (> k 0) (string=? (org-day (step start rule k)) (org-day date))))))
)
