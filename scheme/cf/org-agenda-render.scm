;; SPDX-License-Identifier: GPL-3.0-or-later
;; Agenda blocks use a single contiguous link index even with multiple
;; calendars, unlinked time grids, daily totals and source previews.
(library (cf org-agenda-render)
  (export agenda-block-rows agenda-preview-rows)
  (import (chezscheme) (cf special) (cf org-agenda-data) (cf org-agenda-clock) (cf org-outline)
          (cf org-column-data) (cf org-column-layout) (cf org-column-spec)
          (only (cf org-tree) org-join) (only (cf runtime) buffer-value)
          (cf org-calendar) (cf org-sources) (cf org-clock-data))

  ;; One column calculation per document, even for recurring occurrences.
  (define (columns-for matches)
    (define first (hit-info (car matches)))
    (define specs
      (column-specs (or (buffer-value 'org-columns-default-format-for-agenda #f)
                        (column-default (info-rows first) (info-head first)))))
    (define seen (make-eq-hashtable))
    (define (entry hit)
      (let* ((meta (hit-info hit)) (rows (info-rows meta)) (head (info-head meta))
             (index (or (hashtable-ref seen rows #f)
                        (let ((index (make-eqv-hashtable)))
                          (vector-for-each
                            (lambda (item) (hashtable-set! index (column-item-head item) item))
                            (column-items rows #f specs (vector-ref (hit-source hit) 0)))
                          (hashtable-set! seen rows index)
                          index))))
        (or (hashtable-ref index head #f) (error 'org-agenda "Missing column source"))))
    (let-values (((widths labels lines) (table-strings specs (map entry matches) #f)))
      (cons (org-join labels " │ ") (list->vector (map (lambda (fields) (org-join fields " │ ")) lines)))))

  (define (agenda-block-rows view-name scope dates query narrow features restriction filter-status
                             help? matches marks visible-marks offset)
    (define report? (and (pair? dates) (memq 'report features)))
    (define notes (and (pair? dates) (or (memq 'clockcheck features) (memq 'issues features))
                       (agenda-clock-notes matches)))
    (define header (format "~a~a   ~a matches~a~a~a~a~a" view-name
                     (if (string=? query "") "" (string-append "  " query))
                     (length matches) (if (string=? narrow "") "" (string-append "   / " narrow))
                     filter-status
                     (cond (notes (format "   ~a clock issues" (hashtable-size notes)))
                           ((memq 'log-only features) "   Log only") (else ""))
                     (if restriction (string-append "   Restricted to " (restriction-label restriction)) "")
                     (if report?
                         (string-append "   Clocked "
                           (clock-label (fold-left (lambda (n item) (+ n (or (hit-minutes item) 0))) 0 matches)))
                         "")))
    (define items (list->vector matches))
    (define grid-values (and (memq 'columns features) (pair? matches) (columns-for matches)))
    (define i 0)
    (define out '())
    (define (push row) (set! out (cons row out)))
    (define (group day)
      (define total 0)
      (define grid (if (and (memq 'grid features) (pair? dates) (not (equal? day "tasks")))
                       '("08:00" "10:00" "12:00" "14:00" "16:00" "18:00" "20:00") '()))
      (define (ticks before)
        (when (and (pair? grid) (string<? (car grid) before))
          (push (page-text (string-append (car grid) "  ────────────")))
          (set! grid (cdr grid)) (ticks before)))
      (let loop ()
        (when (and (< i (vector-length items)) (equal? (hit-day (vector-ref items i)) day))
          (let ((hit (vector-ref items i)))
            (ticks (hit-rank hit))
            (set! total (+ total (or (hit-minutes hit) 0)))
            (let* ((key (hit-source hit)) (mark? (hashtable-contains? marks key))
                   (label (if grid-values (vector-ref (cdr grid-values) i) (hit-title hit))))
              (when mark? (hashtable-set! visible-marks key #t))
              (push (page-link (if mark? (string-append "* " label) label)
                               "org-agenda-switch-to" (hit-detail hit) (+ offset i))))
            (when notes
              (let ((issue (hashtable-ref notes hit #f)))
                (when issue (push (page-text (string-append "    ! " issue))))))
            (when (info-blocker (hit-info hit))
              (push (page-text (string-append "    " (info-blocker (hit-info hit))))))
            (for-each (lambda (s) (push (page-text (string-append "    " s)))) (hit-body hit))
            (set! i (+ i 1))
            (loop))))
      (ticks "24:00")
      (when (and report? (positive? total))
        (push (page-text (string-append "Total  " (clock-label total))))))
    (push (page-heading header))
    (when grid-values (push (page-text (car grid-values))))
    (when help?
      (for-each (lambda (s) (push (page-text s)))
        '("n/p move    RET visit    g refresh    / filter    q return"
          "SPC preview    DEL scroll back    C cycle    F follow    V dispatch    C-x u undo"
          "d day    w week    v m month    y year    b/f period    . today    j jump to date"
          "v t open    v u unscheduled    D completed    M tags    S search    T show tags"
          "< category   ^ top heading   = regexp   | clear filters   ~ limit   ! deadlines"
          "t TODO    C-c C-s schedule    C-c C-d deadline    , priority    : tags    s save"
          "I start    O stop    X cancel    l log    v L log only    v c check clocks    R report"
          "m mark    u unmark    * mark all    % mark regexp    U clear marks    B bulk edit"
          "C-c C-w refile    W refile to another file"
          "a archive    A show archived    P property    +/- priority    ? hide help")))
    (if (pair? dates)
        (for-each (lambda (d)
                    (let ((day (org-day d)))
                      (push (page-heading (if (equal? day (org-day (current-date)))
                                              (string-append (stamp-day d) "   Today") (stamp-day d))))
                      (group day)))
                  dates)
        (group ""))
    (when (eq? scope 'overview)
      (push (page-heading "Open tasks"))
      (group "tasks"))
    (when (null? matches) (push (page-text "No matching entries. v t open tasks    S search    g refresh")))
    (reverse out))

  ;; Use the rows from the same revision as the link. Expanding a large
  ;; entry must not visit its file or change a live buffer's folds.
  (define (preview-lines hit level)
    (define meta (hit-info hit))
    (define rows (info-rows meta))
    (define head (info-head meta))
    (define last (case level ((0) (+ head 1)) ((1) (org-end rows head +inf.0)) (else (org-end rows head))))
    (let loop ((i head) (lines '()))
      (cond
        ((>= i last) (list->vector (reverse lines)))
        (else
         (let* ((row (vector-ref rows i)) (body (row-body row)))
           (cond
             ((and (= level 2) (> i head) (positive? (row-level row)))
              (loop (org-end rows i) (cons body lines)))
             ((and (< level 4) (equal? (row-opener row) ":end:"))
              (let skip ((j (+ i 1)))
                (cond ((>= j last) (loop j lines))
                      ((string-ci=? (trim-right (trim-left (row-body (vector-ref rows j)))) ":end:")
                       (loop (+ j 1) (cons (string-append body " …") lines)))
                      (else (skip (+ j 1))))))
             (else (loop (+ i 1) (cons body lines)))))))))

  (define (agenda-preview-rows base index hit page level)
    (define rows (preview-lines hit level))
    (define label (vector-ref '#("Folded" "Entry" "Children" "Subtree" "Subtree and drawers") level))
    (define count (vector-length rows))
    (define size 6)
    (define pages (max 1 (div (+ count (- size 1)) size)))
    (define n (if (>= page pages) 0 (max 0 page)))
    (define start (* n size))
    (define stop (min count (+ size start)))
    (define excerpt
      (cons (page-text (format "    ~a ~a/~a  ·  ~a" label (+ n 1) pages (hit-detail hit)))
            (let loop ((i start))
              (if (>= i stop) '()
                  (cons (page-text (string-append "    │ " (vector-ref rows i)))
                        (loop (+ i 1)))))))
    (let loop ((xs base) (out '()))
      (cond ((null? xs) (error 'org-agenda "Select an entry first"))
            ((eqv? index (page-row-value (car xs)))
             (values (append (reverse (cons (car xs) out)) excerpt (cdr xs)) n))
            (else (loop (cdr xs) (cons (car xs) out))))))
)
