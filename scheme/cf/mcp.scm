;; SPDX-License-Identifier: GPL-3.0-or-later
;; Model Context Protocol (MCP) server over stdio JSON-RPC 2.0.
;; Exposes revision-checked reads, symbol indexing, project search,
;; atomic multi-file edits with one-step undo, and sandboxed/budgeted
;; Scheme evaluation. Never writes diagnostics to stdout.
(library (cf mcp)
  (export mcp-serve!)
  (import (chezscheme) (cf json) (cf files) (cf recovery) (cf syntax) (cf source-lines)
          (cf buffer-regexp) (cf hooks) (cf budget) (cf proposal-plan) (only (cf source) find-string))

  (define (str? x) (string? x))
  (define (int? x) (and (integer? x) (exact? x)))

  (define (fail msg) (error 'mcp msg))

  (define (has-git-component? p)
    (let loop ((q p))
      (let ((base (path-last q)) (parent (path-parent q)))
        (cond ((string-ci=? base ".git") #t)
              ((equal? q parent) #f)
              (else (loop parent))))))

  (define (resolve-safe root raw)
    (unless (and (str? raw) (positive? (string-length raw))
                 (not (memv #\nul (string->list raw)))
                 (not (ssh-path? raw)))
      (fail "Invalid path"))
    (let* ((joined (if (path-absolute? raw) raw (path-build root raw)))
           (p (absolute-path joined))
           (prefix (directory-prefix root)))
      (unless (and (>= (string-length p) (string-length prefix))
                   (string=? prefix (substring p 0 (string-length prefix))))
        (fail "Path outside workspace root"))
      (when (has-git-component? p)
        (fail "Refusing access to .git metadata"))
      (when (file-symbolic-link? p)
        (fail "Refusing symbolic link"))
      (unless (file-regular? p)
        (fail (string-append "File not found: " raw)))
      p))

  (define (relative-path root full)
    (let ((prefix (directory-prefix root)))
      (if (and (>= (string-length full) (string-length prefix))
               (string=? prefix (substring full 0 (string-length prefix))))
          (slash-path (substring full (string-length prefix) (string-length full)))
          full)))

  ;; Keep the hit in view without materializing an entire minified line.
  (define (line-snippet text locate offset)
    (let*-values (((line start) (locate offset))
                  ((column) (+ 1 (- offset start)))
                  ((left?) (> column 239)) ((a) (if left? (- offset 119) start))
                  ((n) (string-length text)) ((limit) (+ a (if left? 239 240))))
      (let loop ((i a))
        (cond ((or (= i n) (char=? (string-ref text i) #\newline)
                   (and (char=? (string-ref text i) #\return) (< (+ i 1) n)
                        (char=? (string-ref text (+ i 1)) #\newline)))
               (values line column (string-append (if left? "…" "") (substring text a i))))
              ((= i limit)
               (values line column (string-append (if left? "…" "") (substring text a (- i 1)) "…")))
              (else (loop (+ i 1)))))))

  (define (sandbox-environment)
    (copy-environment
      (environment
        '(only (chezscheme)
           + - * / = < > <= >= quotient remainder modulo abs min max expt sqrt
           floor ceiling round exact inexact number? integer? string? char?
           symbol? boolean? pair? null? list? vector? procedure? not eq? eqv? equal?
           car cdr caar cadr cdar cddr cons list append reverse length list-ref
           list-tail memq memv member assq assv assoc map for-each filter remp
           find exists for-all fold-left fold-right list-sort
           string-length string-ref substring string-append string=? string<?
           string-ci=? string->list list->string string->number number->string
           vector vector-length vector-ref vector->list list->vector format
           quote if cond case and or let let* letrec lambda define begin
           values call-with-values))))

  (define (mcp-serve! root workspace view)
    (define sandbox (sandbox-environment))
    (define (no-format-submit . args)
      (fail "Async formatter unavailable in MCP mode"))

    (define (find-open path)
      (let ((n (workspace 'count)))
        (let loop ((i 0))
          (cond ((= i n) #f)
                ((and (not (workspace 'auxiliary i))
                      (not (workspace 'untitled? i))
                      (not (workspace 'remote? i))
                      (equal? path (absolute-path (workspace 'path i))))
                 i)
                (else (loop (+ i 1)))))))

    (define (ensure-open! path)
      (or (find-open path) (workspace 'open path #f)))

    (define (save-slot! i)
      (workspace 'save i no-format-submit))

    (define (walk-files max-files)
      (define out '())
      (define count 0)
      (define skip-dirs '(".git" ".hg" ".svn" ".bzr" ".jj" "build" "out" "target" "node_modules"))
      (define (visit dir)
        (when (< count max-files)
          (for-each
            (lambda (name)
              (when (< count max-files)
                (let ((p (path-build dir name)))
                  (cond ((or (member name '("." "..")) (file-symbolic-link? p)) (void))
                        ((file-directory? p)
                         (unless (member name skip-dirs) (visit p)))
                        ((file-regular? p)
                         (set! out (cons p out))
                         (set! count (+ count 1)))))))
            (guard (c (else '())) (directory-list dir)))))
      (visit root)
      (reverse out))

    (define (tool-list-buffers args)
      (let ((n (workspace 'count)))
        (let loop ((i 0) (out '()))
          (if (= i n)
              (list->vector (reverse out))
              (if (workspace 'auxiliary i)
                  (loop (+ i 1) out)
                  (let ((text (view 'visible i)))
                    (loop (+ i 1)
                          (cons (json-object
                                  "name" (workspace 'name i)
                                  "path" (if (workspace 'untitled? i) "" (workspace 'path i))
                                  "mode" (symbol->string (mode-name (workspace 'mode i)))
                                  "revision" (content-id text)
                                  "dirty" (workspace 'dirty? i)
                                  "size" (string-length text))
                                out))))))))

    (define (tool-read-document args)
      (let* ((path (resolve-safe root (field args "path")))
             (slot (ensure-open! path))
             (text (view 'visible slot))
             (start (let ((s (field args "start_line"))) (and (int? s) s)))
             (end (let ((e (field args "end_line"))) (and (int? e) e)))
             (body (cond ((and start (< start 1)) (fail "start_line must be >= 1"))
                         ((and end (< end (or start 1))) (fail "end_line must be >= start_line"))
                         ((or start end) (slice-lines text (or start 1) end))
                         (else text))))
        (json-object
          "path" (relative-path root path)
          "mode" (symbol->string (mode-name (workspace 'mode slot)))
          "revision" (content-id text)
          "size" (string-length text)
          "total_lines" (count-lines text)
          "text" body)))

    (define (tool-prepare-proposal args)
      (let* ((path (resolve-safe root (field args "path")))
             (base (view 'visible (ensure-open! path)))
             (entry (json-object "path" path "expected_revision" (field args "expected_revision")
                                 "base_text" base "edits" (field args "edits"))))
        (parse-proposal-entry path entry fail)
        (json-object "title" "Tool suggestions" "files" (vector entry))))

    (define (tool-list-symbols args)
      (let* ((path (resolve-safe root (field args "path")))
             (slot (ensure-open! path))
             (mode (mode-name (workspace 'mode slot)))
             (text (view 'visible slot)))
        (let-values (((defs refs issue) (language-index mode text #f)))
          (json-object
            "path" (relative-path root path)
            "mode" (symbol->string mode)
            "revision" (content-id text)
            "symbols" (map-definition-lines text defs
                        (lambda (d line)
                          (json-object "name" (cdr d) "offset" (car d) "line" line)))
            "issue" (if issue
                        (json-object "offset" (car issue) "message" (cdr issue))
                        'null)))))

    (define (tool-search-project args)
      (let* ((query (field args "query"))
             (re? (eq? #t (field args "regexp")))
             (limit (let ((m (field args "max_results")))
                      (if (and (int? m) (positive? m)) (min m 200) 50)))
             (hits '())
             (found 0))
        (unless (and (str? query) (positive? (string-length query)))
          (fail "query must be a non-empty string"))
        (for-each
          (lambda (path)
            (when (< found limit)
              (let* ((slot (find-open path))
                     (text (if slot (view 'visible slot) (guard (c (else #f)) (load-source path)))))
                (when (and text (<= (string-length text) 2097152))
                  (let loop ((pos 0) (locate (make-line-locator text)))
                    (when (and (< found limit) (<= pos (string-length text)))
                      (let ((at (if re?
                                    (let ((r (regexp-find query text pos (string-length text) #f)))
                                      (and r (car r)))
                                    (find-string text query pos))))
                        (when at
                          (let-values (((ln col snip) (line-snippet text locate at)))
                            (set! hits (cons (json-object
                                               "path" (relative-path root path)
                                               "line" ln
                                               "column" col
                                               "snippet" snip)
                                             hits))
                            (set! found (+ found 1)))
                          (let ((next (+ at (max 1 (if re? 1 (string-length query))))))
                            (loop next locate))))))))))
          (walk-files 500))
        (json-object "query" query "matches" (list->vector (reverse hits)))))

    (define (tool-apply-edits args)
      (let* ((raw-edits (field args "edits"))
             (save? (eq? #t (field args "save"))))
        (unless (and (vector? raw-edits) (positive? (vector-length raw-edits)))
          (fail "edits must be a non-empty array"))
        ;; Group edits by resolved path, validating every field before touching state.
        (let ((groups (make-hashtable string-hash string=?))
              (order '()))
          (vector-for-each
            (lambda (e)
              (let* ((path (resolve-safe root (field e "path")))
                     (rev (field e "expected_revision"))
                     (a (field e "start"))
                     (b (field e "end"))
                     (txt (field e "text")))
                (unless (str? rev) (fail "expected_revision must be a string"))
                (unless (and (int? a) (int? b) (<= 0 a b))
                  (fail "start and end must be non-negative integers with start <= end"))
                (unless (and (str? txt) (not (memv #\nul (string->list txt))))
                  (fail "text must be a string without NUL bytes"))
                (unless (hashtable-contains? groups path)
                  (set! order (cons path order))
                  (hashtable-set! groups path '()))
                (hashtable-set! groups path
                  (cons (list rev a b txt) (hashtable-ref groups path '())))))
            raw-edits)
          (set! order (reverse order))
          ;; Atomic pre-flight: open all target files and verify revisions and ranges.
          (let ((plans '()) (slots '()))
            (for-each
              (lambda (path)
                (let* ((slot (ensure-open! path))
                       (current (view 'visible slot))
                       (actual-rev (content-id current))
                       (size (string-length current))
                       (edits (list-sort (lambda (x y) (< (cadr x) (cadr y)))
                                         (hashtable-ref groups path '()))))
                  ;; Check every edit's expected_revision and bounds.
                  (for-each
                    (lambda (e)
                      (unless (equal? (car e) actual-rev)
                        (fail (format "Revision mismatch for ~a: expected ~a, got ~a"
                                      (relative-path root path) (car e) actual-rev)))
                      (unless (<= (caddr e) size)
                        (fail (format "Edit range [~a, ~a) exceeds size ~a in ~a"
                                      (cadr e) (caddr e) size (relative-path root path)))))
                    edits)
                  ;; Reject overlapping ranges within the same file (edits sorted ascending).
                  (let check ((xs edits))
                    (when (and (pair? xs) (pair? (cdr xs)))
                      (when (< (cadr (cadr xs)) (caddr (car xs)))
                        (fail (format "Overlapping edits in ~a" (relative-path root path))))
                      (check (cdr xs))))
                  (set! slots (cons slot slots))
                  (set! plans (cons (cons slot
                                          (list->vector
                                            (map (lambda (e) (vector (cadr e) (caddr e) (cadddr e)))
                                                 edits)))
                                    plans))))
              order)
            (set! slots (reverse slots))
            (set! plans (reverse plans))
            ;; Commit all files in one atomic workspace undo transaction.
            (view 'apply-peers "mcp-apply-edits" plans)
            (when save? (for-each save-slot! slots))
            (json-object
              "applied" (vector-length raw-edits)
              "saved" save?
              "files" (list->vector
                        (map (lambda (path slot)
                               (let ((t (view 'visible slot)))
                                 (json-object
                                   "path" (relative-path root path)
                                   "revision" (content-id t)
                                   "size" (string-length t))))
                             order slots)))))))

    (define (tool-undo-transaction args)
      (let ((save? (eq? #t (field args "save"))))
        (view 'undo-workspace)
        (let ((n (workspace 'count)) (out '()))
          (do ((i 0 (+ i 1))) ((= i n))
            (when (and (not (workspace 'auxiliary i))
                       (not (workspace 'untitled? i)))
              (when (and save? (workspace 'dirty? i))
                (save-slot! i))
              (set! out (cons (json-object
                                "path" (relative-path root (workspace 'path i))
                                "revision" (content-id (view 'visible i))
                                "dirty" (workspace 'dirty? i))
                              out))))
          (json-object "undone" #t "buffers" (list->vector (reverse out))))))

    (define (tool-eval-scheme args)
      (let ((expr (field args "expression")))
        (unless (and (str? expr) (<= 1 (string-length expr) 65536))
          (fail "expression must be a string (1..65536 chars)"))
        (let* ((form (read (open-input-string expr)))
               (val (run-with-budget (lambda () (eval form sandbox)) 1000000)))
          (json-object "result" (format "~s" val)))))

    (define (tool-def name desc props req)
      (json-object
        "name" name
        "description" desc
        "inputSchema" (json-object
                        "type" "object"
                        "properties" props
                        "required" req)))

    (define tools
      (vector
        (tool-def "list_buffers" "List open non-auxiliary buffers with revisions."
                  (json-object) '#())
        (tool-def "read_document" "Read a workspace document (optionally by 1-based line range) and return its revision."
                  (json-object
                    "path" (json-object "type" "string")
                    "start_line" (json-object "type" "integer")
                    "end_line" (json-object "type" "integer"))
                  '#("path"))
        (tool-def "list_symbols" "List parsed definitions/symbols in a workspace document."
                  (json-object "path" (json-object "type" "string"))
                  '#("path"))
        (tool-def "search_project" "Search workspace files by literal text or regular expression."
                  (json-object
                    "query" (json-object "type" "string")
                    "regexp" (json-object "type" "boolean")
                    "max_results" (json-object "type" "integer"))
                  '#("query"))
        (tool-def "prepare_proposal" "Prepare attributed edits for proposal/open or proposal/append with a live review_id. Does not change text."
          (json-object "path" (json-object "type" "string")
                       "expected_revision" (json-object "type" "string")
                       "edits" (json-object "type" "array" "items"
                         (json-object "type" "object" "properties"
                           (json-object "author" (json-object "type" "string")
                                        "start" (json-object "type" "integer")
                                        "end" (json-object "type" "integer")
                                        "text" (json-object "type" "string"))
                           "required" '#("author" "start" "end" "text"))))
          '#("path" "expected_revision" "edits"))
        (tool-def "apply_edits" "Atomically apply revision-checked edits across one or more files in one undo step."
                  (json-object
                    "edits" (json-object
                              "type" "array"
                              "items" (json-object
                                        "type" "object"
                                        "properties" (json-object
                                                       "path" (json-object "type" "string")
                                                       "expected_revision" (json-object "type" "string")
                                                       "start" (json-object "type" "integer")
                                                       "end" (json-object "type" "integer")
                                                       "text" (json-object "type" "string"))
                                        "required" '#("path" "expected_revision" "start" "end" "text")))
                    "save" (json-object "type" "boolean"))
                  '#("edits"))
        (tool-def "undo_transaction" "Atomically undo the last workspace edit transaction."
                  (json-object "save" (json-object "type" "boolean"))
                  '#())
        (tool-def "eval_scheme" "Evaluate a pure Scheme expression inside a budgeted read-only sandbox."
                  (json-object "expression" (json-object "type" "string"))
                  '#("expression"))))

    (define (dispatch-tool name args)
      (cond ((equal? name "list_buffers") (tool-list-buffers args))
            ((equal? name "read_document") (tool-read-document args))
            ((equal? name "list_symbols") (tool-list-symbols args))
            ((equal? name "search_project") (tool-search-project args))
            ((equal? name "prepare_proposal") (tool-prepare-proposal args))
            ((equal? name "apply_edits") (tool-apply-edits args))
            ((equal? name "undo_transaction") (tool-undo-transaction args))
            ((equal? name "eval_scheme") (tool-eval-scheme args))
            (else (fail (string-append "Unknown tool: " (if (str? name) name ""))))))

    (define (send! obj)
      (display (json-write obj))
      (newline)
      (flush-output-port))

    (define (err-msg c)
      (guard (e (else "Error"))
        (cond ((format-condition? c)
               (with-output-to-string (lambda () (display-condition c))))
              ((message-condition? c) (condition-message c))
              (else "Error"))))

    (let loop ()
      (let ((line (get-line (current-input-port))))
        (unless (eof-object? line)
          (unless (for-all char-whitespace? (string->list line))
            (guard (c (else (send! (json-object "jsonrpc" "2.0" "id" 'null
                                                "error" (json-object "code" -32700
                                                                     "message" (err-msg c))))))
              (let* ((msg (json-read line))
                     (id (field msg "id"))
                     (method (field msg "method"))
                     (params (or (field msg "params") '())))
                (when id
                  (cond
                    ((equal? method "initialize")
                     (send! (json-object
                              "jsonrpc" "2.0" "id" id
                              "result" (json-object
                                         "protocolVersion" "2024-11-05"
                                         "capabilities" (json-object "tools" (json-object))
                                         "serverInfo" (json-object "name" "rev-emacs"
                                                                   "version" "31.1")))))
                    ((equal? method "ping")
                     (send! (json-object "jsonrpc" "2.0" "id" id "result" (json-object))))
                    ((equal? method "tools/list")
                     (send! (json-object "jsonrpc" "2.0" "id" id
                                         "result" (json-object "tools" tools))))
                    ((equal? method "tools/call")
                     (let ((tname (field params "name"))
                           (targs (or (field params "arguments") '())))
                       (guard (c (else (send! (json-object
                                                "jsonrpc" "2.0" "id" id
                                                "result" (json-object
                                                           "content" (vector (json-object "type" "text"
                                                                                          "text" (err-msg c)))
                                                           "isError" #t)))))
                         (let ((res (dispatch-tool tname targs)))
                           (send! (json-object
                                    "jsonrpc" "2.0" "id" id
                                    "result" (json-object
                                               "content" (vector (json-object "type" "text"
                                                                              "text" (json-write res)))
                                               "isError" #f)))))))
                    (else
                     (send! (json-object
                              "jsonrpc" "2.0" "id" id
                              "error" (json-object "code" -32601
                                                   "message" "Method not found")))))))))
          (loop))))))
