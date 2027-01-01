;; SPDX-License-Identifier: GPL-3.0-or-later
;; Cocoa pane decorations. Resolve native entry points only when the GUI
;; starts, so terminal and batch hosts can load the same library bundle.
(library (cf cocoa-display)
  (export make-cocoa-display)
  (import (chezscheme) (cf runtime) (cf hooks) (cf display) (cf decorations) (cf timing)
          (cf inline) (cf org-inline) (cf org-layout) (only (cf source) find-string) (cf org-table-guide) (only (cf term) term-char-mode?)
          (only (cf mode-line) mode-line-guides) (only (cf dired) dired-entry-at?)
          (cf rectangle) (only (cf syntax) syntax-issue syntax-grammar-directory))

  ;; Only text layout and style inputs determine whether spans can be
  ;; reused. Rulers, input policy and selection can change independently.
  (define-record-type snapshot
    (fields config revision folds headings outline inline active guides emphasis gutter?
            attributes window other-window issues))

  ;; Keep the original sparse index in its own coordinate system. A
  ;; non-structural splice preserves line numbers, so even a change on
  ;; the first line needs no shifted copy of a ten-thousand-entry vector.
  ;; Readers retain CoW snapshots of the baseline and previous revision.
  (define-record-type outline (fields (immutable options outline-options-of) baseline previous))

  (define (outline-change old view delta)
    (define start (view 'from-utf16 (cadr delta)))
    (define added (cadddr delta))
    (define info (view 'line-at start))
    (define prior (snapshot-outline old))
    (define before (outline-previous prior))
    (define row (before 'line-at start))
    (define left (vector-ref info 2))
    (define right (vector-ref info 3))
    (and (<= (- right left) 4096) (<= (- (vector-ref row 3) left) 4096)
         (= (vector-ref row 1) (vector-ref info 1)) (= (vector-ref row 2) left)
         (<= (+ start (string-length added)) right)
         (not (find-string added "\n" 0))
         (org-stable-line (before 'read left (vector-ref row 3)) (view 'read left right))
         (let* ((base ((outline-baseline prior) 'line-range (vector-ref info 0)))
                (at (vector-ref base 0))
                (h (org-line-layout (snapshot-headings old) at))
                (body (if h (body-pad h) 0)))
           (list (view 'to-utf16 left) (view 'to-utf16 right)
                 (- (view 'to-utf16 (+ start (string-length added))) (caddr delta))
                 (if (and h (= at (heading-start h))) (heading-pad h) body) body))))

  (define (make-cocoa-display workspace view panes viewport hint-size)
    (define cache (make-eqv-hashtable))
    (define workbench-style (foreign-procedure "cf_gui_workbench" (int int u8* int) void))
    (define appearance (foreign-procedure "cf_gui_appearance" (int int int string int string string int int u8*) void))
    (define line-numbers (foreign-procedure "cf_gui_line_numbers" (int int int int int) void))
    (define build-lines (foreign-procedure "cf_gui_build_lines" (int u8* int) void))
    (define (send-issues id issues)
      (let* ((count (if issues (hashtable-size issues) 0)) (data (make-bytevector (* count 8))))
        (when issues
          (let-values (((rows levels) (hashtable-entries issues)))
            (do ((i 0 (+ i 1))) ((= i count))
              (bytevector-u32-native-set! data (* 8 i) (vector-ref rows i))
              (bytevector-u32-native-set! data (+ (* 8 i) 4) (vector-ref levels i)))))
        (build-lines id data count)))
    (define org-inline-view (foreign-procedure "cf_gui_org_inline" (int u8* iptr int string) void))
    (define org-view (foreign-procedure "cf_gui_org_layout" (int u8* iptr int) void))
    (define org-line (foreign-procedure "cf_gui_org_line" (int size_t size_t iptr int int) int))
    (define fold-view (foreign-procedure "cf_gui_folds" (int u8* int) void))
    (define table-guides (foreign-procedure "cf_gui_table_guides" (int string string) void))
    (define reveal-caret (foreign-procedure "cf_gui_reveal_caret" (int int) void))
    (define input-state (foreign-procedure "cf_gui_input_state" (int int int int int) void))
    (define highlight-line (foreign-procedure "cf_gui_highlight_line" (int size_t) void))
    (define set-marks (foreign-procedure "cf_gui_whitespace_marks" (int int) void))
    (define styles (foreign-procedure "cf_gui_styles" (int int u8* int iptr iptr iptr iptr) void))

    (define inline-for (make-org-inline-reader view #t))
    (define guide-for (make-org-guide view))
    (define (send-inline id slot lines active)
      (let* ((items (inline-visible lines active))
             (n (length items))
             (tail (* n 16))
             (out (make-bytevector (fold-left (lambda (len span)
                                    (+ len (bytevector-length (vector-ref span 2)))) tail items))))
        (do ((xs items (cdr xs)) (k 0 (+ k 16))) ((null? xs))
          (let* ((span (car xs)) (label (vector-ref span 2)) (len (bytevector-length label)))
            (bytevector-u32-native-set! out k (view 'to-utf16 (vector-ref span 0)))
            (bytevector-u32-native-set! out (+ k 4) (view 'to-utf16 (vector-ref span 1)))
            (bytevector-u32-native-set! out (+ k 8) len)
            (bytevector-u32-native-set! out (+ k 12) (vector-ref span 3))
            (bytevector-copy! label 0 out tail len)
            (set! tail (+ tail len))))
        (org-inline-view id out tail n (or (workspace 'path slot) ""))))
    (define org-layout-for (make-org-layout-reader view))
    (define (send-org-layout id index)
      ;; Six native words per heading, then ASCII labels in heading order.
      (define count (if index (vector-length index) 0))
      (define size (* count 24))
      (define tail size)
      (define out
        (make-bytevector
          (let loop ((i 0) (n size))
            (if (= i count) n
                (loop (+ i 1) (+ n (string-length (heading-label (vector-ref index i)))))))))
      (do ((i 0 (+ i 1))) ((= i count))
        (let* ((h (vector-ref index i)) (k (* 24 i)) (label (heading-label h))
               (n (string-length label)))
          (bytevector-u32-native-set! out k (view 'to-utf16 (heading-start h)))
          (bytevector-u32-native-set! out (+ k 4) (heading-stars h))
          (bytevector-u32-native-set! out (+ k 8) (heading-pad h))
          (bytevector-u32-native-set! out (+ k 12) (body-pad h))
          (bytevector-u32-native-set! out (+ k 16) (hidden-stars h))
          (bytevector-u32-native-set! out (+ k 20) n)
          (unless (zero? n)
            (bytevector-copy! (string->utf8 label) 0 out tail n)
            (set! tail (+ tail n)))))
      (org-view id out tail count))
    (define style-for (make-styler workspace view))
    (define decorate-spans (make-decoration-styler workspace view))
    (define paren-spans (make-paren-highlighter view))
    (define (font-weight-code weight)
      (case weight ((medium) 1) ((semibold) 2) ((bold) 3) (else 0)))

    (define (send-folds id folds)
      (let ((out (make-bytevector (* 8 (length folds)))))
        (do ((rs folds (cdr rs)) (k 0 (+ k 8))) ((null? rs))
          (bytevector-u32-native-set! out k (view 'to-utf16 (caar rs)))
          (bytevector-u32-native-set! out (+ k 4) (view 'to-utf16 (cdar rs))))
        (fold-view id out (length folds))))

    (define (send-styles id slot theme marks diagnostics window semantic highlights parens rectangle focus preserve)
      (input-phase "syntax")
      (let* ((data (style-for slot)) (issue (and data (syntax-issue data)))
             (normal (decorate-spans slot data marks diagnostics (buffer-value 'syntax-highlighting)
                                     window semantic highlights parens))
             (spans (if rectangle (vector-append normal (rectangle-spans view rectangle)) normal))
             (n (vector-length spans)) (out (make-bytevector (* n 12))))
        (input-phase "styled")
        (do ((i 0 (+ i 1))) ((= i n))
          (let ((span (vector-ref spans i)) (k (* i 12)))
            (bytevector-u32-native-set! out k (view 'to-utf16 (vector-ref span 0)))
            (bytevector-u32-native-set! out (+ k 4) (view 'to-utf16 (vector-ref span 1)))
            (bytevector-u32-native-set! out (+ k 8) (vector-ref span 2))))
        (input-phase "attributes")
        (styles id theme out n (if issue (view 'to-utf16 (car issue)) -1)
                (if focus (view 'to-utf16 (car focus)) -1)
                (if focus (view 'to-utf16 (cdr focus)) -1)
                preserve)
        (input-phase "applied")))

    (define (send-workbench id home)
      (when home
        (let* ((entries (cdr home)) (n (length entries)) (data (make-bytevector (* n 16))))
          (do ((rows entries (cdr rows)) (k 0 (+ k 16))) ((null? rows))
            (bytevector-u32-native-set! data k (vector-ref (car rows) 0))
            (do ((i 1 (+ i 1))) ((= i 4))
              (bytevector-u32-native-set! data (+ k (* i 4))
                (view 'to-utf16 (vector-ref (car rows) i)))))
          (workbench-style id (car home) data n))))

    (define (visible-groups id folds stamp)
      (let ((bounds (make-bytevector 16)) (hidden (fold-lines view folds stamp)))
        (define (row offset)
          (visible-line hidden
            (vector-ref (view 'line-at
              (view 'from-utf16 (bytevector-u64-native-ref bounds offset))) 0)))
        (viewport id bounds)
        (display-window (row 0) (+ 1 (row 8)) hidden)))

    (define (pane-guides id slot inline point focused?)
      (guide-for slot inline point
        (lambda ()
          (let ((bounds (make-bytevector 16)))
            (viewport id bounds)
            (view 'from-utf16 (bytevector-u64-native-ref bounds 0))))
        focused? (modulo (hint-size) 65536)))

    (define (decorate id slot project pages rev updates)
      (define mode (mode-name (workspace 'mode slot)))
      (with-buffer (car rev) mode
        (lambda () (decorate-buffer id slot project pages rev mode updates))))

    (define (decorate-buffer id slot project pages rev mode updates)
      (define old (hashtable-ref cache id #f))
      (define prior (and old (snapshot-revision old)))
      (define same-buffer? (and prior (eq? (car prior) (car rev)) (= (caddr prior) (caddr rev))))
      (define same-text? (and same-buffer? (equal? rev prior)))
      (define-values (point mark) (view 'pane-selection id))
      (define org? (eq? mode 'org))
      (define focused? (= id (panes 'focused)))
      (define terminal? (and (eq? mode 'term) (term-char-mode? (workspace 'auxiliary slot))))
      (define capture? (and org? (buffer-value 'org-capture-mode #f)))
      (define emphasis (or terminal? capture?))
      (define options (display-options))
      (define home (pages 'workbench))
      (define style (pane-gutter-style mode home (and old (snapshot-gutter? old))))
      (define issues (and (memv style '(1 2)) (project 'build-marks slot)))
      (define weight (buffer-value 'font-weight))
      (define han-weight (buffer-value 'han-font-weight))
      (define variable (buffer-value 'variable-pitch-font))
      (define theme (theme-appearance))
      (define config (list mode (and home #t) (theme-rgb) options (buffer-value 'syntax-highlighting)
                           variable weight han-weight (positive? style)))
      (define same-config? (and old (equal? config (snapshot-config old))))
      (define focus (focus-range view point mode))
      (define diagnostics (project 'diagnostic-spans slot))
      (define semantic (project 'semantics slot))
      (define-values (overlays folds) (apply display-ranges rev))
      (define marks (project 'debug-spans slot overlays))
      (define outline-options
        (and org? (>= (view 'size) 8192) (not (buffer-value 'org-startup-numerated))
             (map buffer-value '(org-startup-indented org-hide-leading-stars
                                 org-indent-indentation-per-level org-odd-levels-only))))
      (define reuse-outline?
        (and outline-options same-buffer? same-config? (snapshot-outline old)
             (equal? outline-options (outline-options-of (snapshot-outline old)))))
      (define changed-line
        (and reuse-outline? (not same-text?)
             (let ((delta (assoc prior updates))) (and delta (outline-change old view delta)))))
      (define headings
        (and org? (if (or changed-line (and reuse-outline? same-text?))
                      (snapshot-headings old) (org-layout-for slot))))
      (define inline (if org? (inline-for slot) (project 'inlays slot)))
      (define active
        (and inline org? (let ((a (vector-ref (view 'line-at point) 2)))
                           (and (inline-line inline a) a))))
      (define guides
        (mode-line-guides (if org? (pane-guides id slot inline point focused?) '())
                          view slot point (and (buffer-value 'which-function-mode) (style-for slot))))
      (define guides-changed? (not (and same-config? (equal? guides (snapshot-guides old)))))
      (define same-folds? (and old (equal? folds (snapshot-folds old))))
      (define same-headings? (and same-config? same-buffer? (eq? headings (snapshot-headings old))))
      (define same-inline? (and same-headings? (eq? inline (snapshot-inline old))
                                (eqv? active (snapshot-active old))))
      (define same-layout? (and same-text? same-folds? same-inline?))

      ;; Apply the layout before measuring the viewport. A fold may
      ;; expose headings thousands of physical lines further down.
      (define (layout!)
        (input-state id (cond ((buffer-value 'buffer-read-only) 1)
                              ((printable-keys?) 2)
                              (else 0))
                     (if terminal? 1 (case (buffer-value 'cursor-type) ((box) 1) ((hbar) 2) (else 0)))
                     (if emphasis 1 0) (if capture? 1 0))
        (set-marks id (if (or home (eq? mode 'term)) 0
                          (+ (whitespace-marks) (* 8 (indent-bar-step (workspace 'mode slot))))))
        (unless same-config?
          (appearance id theme (if (positive? style) 1 0)
                      (vector-ref options 3) (vector-ref options 4) (vector-ref options 5)
                      variable (font-weight-code weight) (font-weight-code han-weight) (theme-rgb)))
        (when guides-changed?
          (table-guides id (if (pair? guides) (car guides) "")
                           (if (and (pair? guides) (pair? (cdr guides))) (cadr guides) "")))
        (when (and (not same-inline?) (or inline (and old (snapshot-inline old))))
          (send-inline id slot inline active))
        (cond ((and changed-line (zero? (apply org-line id changed-line)))
               ;; Full native replacement or temporary composition discarded
               ;; the paragraph state. Rebuild from current offsets.
               (set! changed-line #f)
               (set! headings (org-layout-for slot))
               (send-org-layout id headings))
              ((and (not same-headings?) (or headings (and old (snapshot-headings old))))
               (send-org-layout id headings)))
        (unless (and same-text? same-folds?) (send-folds id folds)))

      (define highlights (display-highlights view point))
      (define window
        (begin (input-phase "layout") (layout!) (input-phase "laid-out")
               (and (windowed-display? mode (view 'size) (buffer-value 'syntax-highlighting) highlights)
                    (visible-groups id folds (cadr rev)))))
      (define parens
        (and focused? (not home)
             (paren-spans (cadr rev) point
               (lambda (q)
                 (let ((bounds (make-bytevector 16)) (pos (view 'to-utf16 q)))
                   (viewport id bounds)
                   (and (<= (bytevector-u64-native-ref bounds 0) pos)
                        (< pos (bytevector-u64-native-ref bounds 8))
                        (not (exists (lambda (r) (and (<= (car r) q) (< q (cdr r)))) folds))))))))
      (define rectangle (rectangle-columns view point mark))
      (define attributes (list focus marks diagnostics (runtime-ref 'faces) rectangle semantic highlights parens
                               (syntax-grammar-directory mode)))
      (define same-attributes? (and old (equal? attributes (snapshot-attributes old))))
      ;; Scrolling extends the fontified groups. After edits retain only
      ;; the verified prefix before the first group being rescanned.
      (define (preserve)
        (cond
          ((not (and same-attributes? (pair? window) (pair? (snapshot-window old)))) 0)
          (same-layout? -1)
          ((and same-config? same-buffer? same-folds?)
           (view 'to-utf16
             (min (view 'change-start (cadr prior))
                  (vector-ref (view 'line-range (display-window-start (car window))) 0))))
          (else 0)))
      ;; TextKit keeps the other end of a long jump styled when preserve
      ;; is negative. Remember just that window, and only when the two
      ;; scans (including two context groups on either side) are disjoint.
      (define reusable? (and same-layout? same-attributes?))
      (define same-window? (and reusable? (equal? window (snapshot-window old))))
      (define other-window
        (and reusable? (pair? window)
             (let ((prior (snapshot-window old)))
               (cond (same-window? (snapshot-other-window old))
                     ((and (pair? prior)
                           (or (> (- (car window) (car (last-pair prior))) 4)
                               (> (- (car prior) (car (last-pair window))) 4))) prior)
                     (else #f)))))
      (unless (or same-window? (and other-window (equal? window (snapshot-other-window old))))
        (send-styles id slot theme marks diagnostics window semantic highlights parens rectangle focus (preserve))
        (send-workbench id home))
      (if (zero? style) (line-numbers id 0 1 1 1)
          (let ((info (view 'line-at point)))
            (line-numbers id style (buffer-value 'display-line-numbers-width)
                          (+ 1 (vector-ref info 0)) (vector-ref info 1))))
      (highlight-line id (if (and focused? (eq? mode 'dired)
                                  (dired-entry-at? (workspace 'auxiliary slot) point))
                             (+ 1 (view 'to-utf16 (vector-ref (view 'line-at point) 2))) 0))
      (unless (and old (eq? issues (snapshot-issues old))) (send-issues id issues))
      ;; The key chooser has released its field editor by this point.
      ;; Hand focus back after installing the draft, its header and folds.
      (when (and emphasis focused? (or guides-changed? (not same-buffer?) (not (snapshot-emphasis old))))
        (reveal-caret id (if (and capture? (not same-buffer?)) 1 0)))
      (let ((outline
              (and outline-options headings (positive? (vector-length headings))
                   (if (and reuse-outline? same-text?) (snapshot-outline old)
                       (let ((reader (view 'snapshot)))
                         (make-outline outline-options
                           (if changed-line (outline-baseline (snapshot-outline old)) reader) reader))))))
        (hashtable-set! cache id
          (make-snapshot config rev folds headings outline inline active guides emphasis (positive? style)
                         attributes window other-window issues))))

    (values decorate (lambda (id) (hashtable-delete! cache id)) (lambda () (hashtable-clear! cache)))))
