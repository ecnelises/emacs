;; SPDX-License-Identifier: GPL-3.0-or-later
;; Each change owns the old drafts for exactly the slots it changed.
(library (cf edit-history)
  (export make-history history-record! history-close! history-clear-slot! history-cleanup! history-token
          history-step! history-neighbor history-live? history-entry history-change)
  (import (chezscheme))

  (define (history-entry slot draft mark) (cons* slot draft mark))
  ;; The timeline orders workspace commands. The slot index orders local
  ;; commands without walking unrelated changes. An owner can initiate a
  ;; batch without editing its own text. It can select that batch, but
  ;; only actual participants constrain undo order and own saved drafts.
  (define-record-type change
    (fields token owner entries (mutable newer) (mutable older)))
  (define-record-type timeline
    (fields (mutable first) (mutable last) (mutable size) index))
  (define (empty-timeline) (make-timeline #f #f 0 (make-eqv-hashtable)))
  (define-record-type (journal make-history journal?)
    (fields release past future)
    (protocol (lambda (new) (lambda (release) (new release (empty-timeline) (empty-timeline))))))
  (define (side h backward?) (if backward? (journal-past h) (journal-future h)))
  (define (history-token h)
    (let ((g (timeline-first (journal-past h)))) (and g (change-token g))))
  (define (discard! h g)
    (for-each (lambda (e) ((journal-release h) (cadr e))) (change-entries g)))
  (define (bucket t slot) (hashtable-ref (timeline-index t) slot '()))
  (define (participant t slot) (find cdr (bucket t slot)))
  (define (history-neighbor h backward? slot)
    (let ((hit (participant (side h backward?) slot))) (and hit (cdr hit))))
  (define (history-live? h slot)
    (or (history-neighbor h #t slot) (history-neighbor h #f slot)))

  (define (each-slot g proc)
    (let ((owner (change-owner g)) (entries (change-entries g)))
      (for-each (lambda (e) (proc (car e) (cadr e))) entries)
      (when (and owner (not (assv owner entries))) (proc owner #f))))
  (define (push! t token owner entries)
    (let* ((first (timeline-first t)) (g (make-change token owner entries #f first)))
      (if first (change-newer-set! first g) (timeline-last-set! t g))
      (timeline-first-set! t g)
      (timeline-size-set! t (+ (timeline-size t) 1))
      (each-slot g
        (lambda (slot draft)
          (hashtable-set! (timeline-index t) slot (cons (cons g draft) (bucket t slot)))))))
  (define (unlink! t g)
    (let ((newer (change-newer g)) (older (change-older g)))
      (if newer (change-older-set! newer older) (timeline-first-set! t older))
      (if older (change-newer-set! older newer) (timeline-last-set! t newer))
      (timeline-size-set! t (- (timeline-size t) 1))
      (each-slot g
        (lambda (slot draft)
          (let* ((xs (bucket t slot)) (rest (remq (assq g xs) xs)))
            (if (null? rest) (hashtable-delete! (timeline-index t) slot)
                (hashtable-set! (timeline-index t) slot rest)))))))
  (define (drop! h t g)
    (unlink! t g)
    (discard! h g))
  (define (reset-timeline! t)
    (timeline-first-set! t #f)
    (timeline-last-set! t #f)
    (timeline-size-set! t 0)
    (hashtable-clear! (timeline-index t)))
  (define (history-cleanup! h)
    (for-each
      (lambda (t)
        (let loop ((g (timeline-first t)))
          (when g (discard! h g) (loop (change-older g))))
        (reset-timeline! t))
      (list (journal-past h) (journal-future h))))

  ;; Both a new branch and eviction cut dependent paths towards the
  ;; tail. Crossing a joint edit extends the cut to all its participants.
  (define (cut! h t start entries)
    (let ((stale (make-eqv-hashtable)))
      (define (mark! e) (hashtable-set! stale (car e) #t))
      (for-each mark! entries)
      (let loop ((g start))
        (when g
          (let ((older (change-older g)))
            (when (exists (lambda (e) (hashtable-contains? stale (car e))) (change-entries g))
              (for-each mark! (change-entries g))
              (drop! h t g))
            (loop older))))))
  (define (overflow rows)
    ;; Owner-only rows cost no draft. The common case has fewer than
    ;; 65 rows total and needs no filtering.
    (and (> (length rows) 64)
         (let loop ((xs rows) (n 0))
           (cond ((null? xs) #f)
                 ((not (cdar xs)) (loop (cdr xs) n))
                 ((= n 64) (caar xs))
                 (else (loop (cdr xs) (+ n 1)))))))
  (define (trim! h t entries)
    ;; Before a push every slot had at most 64 saved drafts. Only the
    ;; slots just written can overflow, by at most one draft each.
    (when (> (timeline-size t) 64)
      (for-each
        (lambda (e)
          (let ((g (overflow (bucket t (car e)))))
            (when g
              (if (null? (cdr (change-entries g))) (drop! h t g)
                  (cut! h t g (change-entries g))))))
        entries))
    (when (> (timeline-size t) 512) (drop! h t (timeline-last t))))
  (define (history-record! h owner entries)
    (unless (null? entries)
      (let ((past (journal-past h)) (future (journal-future h)))
        (when (and (timeline-first future) (exists (lambda (e) (participant future (car e))) entries))
          (cut! h future (timeline-first future) entries))
        (push! past (gensym) owner entries)
        (trim! h past entries))))

  (define (history-change h backward? slot label)
    (let* ((t (side h backward?))
           (g (if slot (let ((xs (bucket t slot))) (and (pair? xs) (caar xs))) (timeline-first t))))
      (unless g (error 'native (if backward? "nothing to undo" "nothing to redo")))
      (when slot
        (for-each
          (lambda (e)
            (unless (eq? g (car (participant t (car e))))
              (error (if backward? 'undo 'redo)
                     (format "Grouped edit. ~a the change in ~a first"
                             (if backward? "Undo" "Redo") (label (car e))))))
          (change-entries g)))
      g))
  (define (history-step! h backward? group restore)
    ;; Restore can fail (e.g. read-only peers). Leave both sides intact
    ;; until the caller successfully publishes the inverse drafts.
    (let ((entries (restore (change-entries group))))
      (unlink! (side h backward?) group)
      (push! (side h (not backward?)) (change-token group) (change-owner group) entries)
      (discard! h group)))

  ;; Close compacts slot numbers. Clearing a generated buffer leaves
  ;; them in place. Transfer surviving handles without retaining them.
  (define (project! h slot compact?)
    (define (remap i) (and i (not (= i slot)) (if (and compact? (> i slot)) (- i 1) i)))
    (define (rebuild! t)
      (when (or compact? (pair? (bucket t slot)))
        (let ((last (timeline-last t)))
          (reset-timeline! t)
          (let loop ((g last))
            (when g
              (let* ((entries (change-entries g)) (lost (assv slot entries))
                     (rest (if lost (remq lost entries) entries)))
                (when lost ((journal-release h) (cadr lost)))
                (unless (null? rest)
                  (push! t (change-token g) (remap (change-owner g))
                         (if compact? (map (lambda (e) (cons (remap (car e)) (cdr e))) rest) rest)))
                (loop (change-newer g))))))))
    (rebuild! (journal-past h))
    (rebuild! (journal-future h)))
  (define (history-close! h slot) (project! h slot #t))
  (define (history-clear-slot! h slot) (project! h slot #f)))
