;; SPDX-License-Identifier: GPL-3.0-or-later
;; Composite views use data from the trusted Chez profile. File contents,
;; dispatcher input and option values are never evaluated as code.
(library (cf org-agenda-views)
  (export agenda-presets preset-key preset-label preset-files append-agenda agenda-span agenda-start agenda-title
          compose-agenda)
  (import (chezscheme) (cf org-calendar) (cf org-agenda-data) (cf org-agenda-render)
          (cf org-agenda-order) (cf special) (cf org-sources)
          (only (cf regexp) with-regexp-first) (only (cf org-outline) org-scan)
          (only (cf org-link-scan) org-links-in link-target link-start link-end)
          (only (cf runtime) buffer-value with-variable-bindings))

  (define-record-type preset (fields key label blocks files))
  (define-record-type block (fields scope query options))
  (define allowed
    '(org-columns-default-format-for-agenda org-agenda-overriding-header org-agenda-span org-agenda-start-day org-agenda-start-on-weekday
      org-agenda-sorting-strategy org-agenda-sort-noeffort-is-high
      org-agenda-max-entries org-agenda-max-tags org-agenda-max-todos org-agenda-max-effort
      org-agenda-start-with-log-mode org-agenda-clock-consistency-checks org-agenda-start-with-entry-text-mode
      org-agenda-start-with-archives-mode org-agenda-start-with-clockreport-mode org-agenda-use-time-grid
      org-agenda-include-deadlines org-agenda-skip-comment-trees org-deadline-warning-days
      org-agenda-todo-ignore-with-date org-agenda-todo-ignore-scheduled org-agenda-todo-ignore-deadlines
      org-agenda-todo-ignore-timestamp org-agenda-tags-todo-honor-ignore-options
      org-agenda-skip-scheduled-if-done org-agenda-skip-deadline-if-done org-agenda-skip-timestamp-if-done
      org-agenda-skip-scheduled-if-deadline-is-shown org-agenda-skip-timestamp-if-deadline-is-shown
      org-agenda-skip-scheduled-repeats-after-deadline org-agenda-skip-deadline-prewarning-if-scheduled
      org-agenda-skip-scheduled-delay-if-deadline org-agenda-skip-additional-timestamps-same-entry
      org-agenda-show-future-repeats org-habit-show-habits org-habit-show-all-today))
  (define (options xs)
    (unless (list? xs) (error 'org-agenda "Expected an agenda option list"))
    (map (lambda (x)
           (unless (and (list? x) (= (length x) 2) (memq (car x) allowed))
             (error 'org-agenda "Unknown or malformed agenda option" x))
           (cons (car x) (cadr x))) xs))
  (define (parse-block x common)
    (unless (and (list? x) (<= 2 (length x) 3) (string? (cadr x)))
      (error 'org-agenda "Expected (view query [settings])"))
    (make-block
      (case (car x) ((agenda) 'calendar) ((alltodo todo) 'todo) ((tags-todo) 'tasks-by-tag)
            ((tags search regexp undated done overview stuck) (car x))
            (else (error 'org-agenda "Unknown agenda block type" (car x))))
      (if (eq? (car x) 'alltodo) "" (cadr x))
      (append (if (null? (cddr x)) '() (options (caddr x))) common)))
  (define (agenda-presets)
    (define input (buffer-value 'org-agenda-custom-commands '()))
    (define (parse x)
      (unless (and (list? x) (<= 3 (length x) 6)
                   (string? (car x)) (= (string-length (car x)) 1)
                   (char<=? #\! (string-ref (car x) 0) #\~)
                   (string? (cadr x)) (positive? (string-length (cadr x))))
        (error 'org-agenda "Expected (key title blocks [settings]) or (key title view query [settings])"))
      (make-preset (car x) (cadr x)
        (if (symbol? (caddr x)) (list (parse-block (list-head (cddr x) (min 3 (- (length x) 2))) '()))
            (let ((blocks (caddr x)))
              (unless (and (<= (length x) 5) (list? blocks) (<= 1 (length blocks) 32))
                (error 'org-agenda "Use one to 32 blocks"))
              (let ((common (if (null? (cdddr x)) '() (options (cadddr x)))))
                (map (lambda (b) (parse-block b common)) blocks))))
        (let* ((n (if (symbol? (caddr x)) 5 4)) (files (if (> (length x) n) (list-ref x n) '())))
          (unless (and (list? files) (for-all string? files))
            (error 'org-agenda "Expected a list of agenda output paths"))
          files)))
    (unless (list? input) (error 'org-agenda "Expected a list of custom commands"))
    (let ((views (map parse input)))
      (let loop ((rest views) (seen '()))
        (if (null? rest) views
            (let ((key (preset-key (car rest))))
              (when (member key seen) (error 'org-agenda "Duplicate agenda key" key))
              (loop (cdr rest) (cons key seen)))))))
  (define (append-agenda preset scope query start span extra)
    (define label (if preset (preset-label preset) (agenda-title scope span)))
    (define current
      (if preset (preset-blocks preset)
          (list (make-block scope query
                  (list (cons 'org-agenda-span span)
                        (cons 'org-agenda-start-day (org-day (or start (agenda-start span))))
                        (cons 'org-agenda-start-on-weekday #f))))))
    (define addition (if (preset? extra) (preset-blocks extra)
                         (list (make-block (car extra) (cdr extra) '()))))
    (when (> (+ (length current) (length addition)) 32)
      (error 'org-agenda "Use at most 32 blocks"))
    (make-preset "" (string-append label " + " (if (preset? extra) (preset-label extra)
                                                  (agenda-title (car extra) span)))
                 (append current addition) '()))
  (define (agenda-span n)
    (case n ((day) 1) ((week) 7) ((fortnight) 14) (else n)))
  (define (agenda-start span)
    (let* ((now (current-date)) (input (buffer-value 'org-agenda-start-day #f))
           (date (if input (read-day input now) now))
           (weekday (buffer-value 'org-agenda-start-on-weekday #f)))
      (if (and weekday (fixnum? span) (> span 1))
          (advance-day date (- (modulo (- (date-week-day date) weekday) 7))) date)))
  (define (agenda-title scope span)
    (case scope
      ((overview) "Agenda and tasks") ((stuck) "Stuck projects")
      ((calendar) (case span ((1) "Day") ((7) "Week") ((14) "Fortnight") ((month) "Month") ((year) "Year") (else "Agenda")))
      ((todo) "Open tasks") ((undated) "Unscheduled") ((done) "Completed")
      ((tags) "Tags") ((tasks-by-tag) "Tagged tasks") ((search) "Search") ((regexp) "Regexp") ((backlinks) "Links to this entry")))
  (define (effective-features features)
    (fold-left (lambda (m item)
                 (let ((key (if (eq? 'log (car item))
                                (case (buffer-value (cdr item) #f) ((clockcheck) 'clockcheck) ((only) 'log-only) (else 'log))
                                (car item))))
                   (if (not (buffer-value (cdr item) #f)) m
                       (if (memq key m) (remq key m) (cons key m)))))
      features '((log . org-agenda-start-with-log-mode) (report . org-agenda-start-with-clockreport-mode)
                 (body . org-agenda-start-with-entry-text-mode) (archive . org-agenda-start-with-archives-mode)
                 (grid . org-agenda-use-time-grid))))
  (define (compose-agenda ctx files restriction preset scope query start span features narrow
                          apply-filters status help? marks visible-marks)
    (define inventory (agenda-inventory ctx files restriction))
    (define blocks (if preset (preset-blocks preset) (list (make-block scope query '()))))
    (define (expand block offset)
      (define mode (block-scope block))
      (define text (block-query block))
      (define width (if preset (agenda-span (buffer-value 'org-agenda-span span)) span))
      (define dates (if (calendar? mode) (range-days (or start (agenda-start width)) width) '()))
      (define flags (effective-features features))
      (define (collect match) (collect-hits inventory mode dates text narrow flags match))
      (define hits (apply-filters (order-agenda inventory mode
                      (case mode
                        ((regexp) (with-regexp-first text collect))
                        ((backlinks)
                         (collect (lambda (s)
                                    (let ((link (find (lambda (item) (equal? text (link-target item)))
                                                      (org-links-in (org-scan s)))))
                                      (and link (cons (link-start link) (link-end link)))))))
                        (else (collect #f))))))
      (define title (or (buffer-value 'org-agenda-overriding-header #f) (agenda-title mode width)))
      (unless (string? title) (error 'org-agenda "Expected a string for the agenda header"))
      (when (> (+ offset (length hits)) 50000) (error 'org-agenda "Too many agenda results"))
      (values (agenda-block-rows title mode dates text narrow flags restriction status
                                  (and help? (eq? block (car blocks))) hits marks visible-marks offset) hits))
    (let loop ((xs blocks) (offset 0) (rows '()) (hits '()))
      (if (null? xs)
          (values (append (if preset (list (page-heading (preset-label preset))) '())
                          (apply append (reverse rows)))
                  (list->vector (apply append (reverse hits))))
          (let-values (((rs hs) (with-variable-bindings (block-options (car xs)) (lambda () (expand (car xs) offset)))))
            (loop (cdr xs) (+ offset (length hs)) (cons rs rows) (cons hs hits))))))
)
