;; SPDX-License-Identifier: GPL-3.0-or-later
;; A reviewed edit belongs to both a buffer revision and a disk snapshot.
;; Revalidate before visiting closed targets and again after visit hooks.
(library (cf workspace-edit)
  (export make-plan plan-path plan-text plan-edits verify-base! verify-plans! resolve-plan apply-plans!)
  (import (chezscheme) (only (cf files) absolute-path file-version load-coded)
          (only (cf hooks) mode-name) (only (cf recovery) content-id))

  (define-record-type plan (fields path mode id stamp disk text edits))

  ;; An open buffer can already be stale before the first prompt.
  ;; Keep its unsaved edits if the last saved text still matches.
  (define (verify-base! workspace slot file disk)
    (unless (and (equal? file (absolute-path file)) (equal? disk (file-version file))
                 (or (not slot)
                     (equal? (workspace 'saved-content slot)
                             (and disk (load-coded file (workspace 'disk-coding slot))))))
      (error 'edit "Source changed on disk. Review again")))

  (define (verify-plans! plans validate!)
    (for-each
      (lambda (p)
        (let ((file (plan-path p)))
          (when validate! (validate! file))
          (unless (and (equal? file (absolute-path file))
                       (equal? (plan-disk p) (file-version file)))
            (error 'edit "Source changed on disk. Review again"))))
      plans))

  (define (resolve-plan p lookup open path mode stamp text)
    (define file (plan-path p))
    (define i (if (plan-id p) (lookup (plan-id p)) (open file (content-id (plan-text p)))))
    (unless (and i (equal? file (absolute-path (path i)))
                 (or (not (plan-mode p)) (eq? (plan-mode p) (mode i)))
                 (or (not (plan-stamp p)) (= (plan-stamp p) (stamp i)))
                 (equal? (plan-text p) (text i)))
      (error 'edit "Workspace edit target closed or changed during review"))
    i)

  (define (apply-plans! workspace view text plans verify! name navigate)
    (define (resolve p)
      (define i
        (resolve-plan p (lambda (id) (workspace 'lookup id)) (lambda (f rev) (workspace 'open f rev))
                      (lambda (i) (workspace 'path i)) (lambda (i) (mode-name (workspace 'mode i)))
                      (lambda (i) (view 'stamp i)) text))
      (unless (zero? (view 'scope i))
        (error 'edit "Target changed or narrowed. No replacements applied"))
      (cons i (plan-edits p)))
    (verify!)
    (let ((edits (let loop ((rest plans) (out '()))
                   (if (null? rest) (reverse out)
                       (loop (cdr rest) (cons (resolve (car rest)) out))))))
      (verify!)
      (when (and navigate (not (assv (view 'slot) edits))) (navigate 'select (caar edits)))
      (view 'apply-many name edits))))
