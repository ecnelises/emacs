;; SPDX-License-Identifier: GPL-3.0-or-later
;; Dune stanza heads have a different role from atoms in field values.
;; Remember this distinction across display windows without retaining text.
(library (cf dune)
  (export dune-keywords dune-lex)
  (import (chezscheme) (only (cf source) scan-scheme-fragment))

  (define dune-keywords
    '("library" "executable" "executables" "test" "tests" "rule" "alias" "install"
      "include" "dynamic_include" "subdir" "copy_files" "copy_files#" "env" "dirs"
      "vendored_dirs" "data_only_dirs" "include_subdirs" "ignored_subdirs"
      "menhir" "ocamllex" "ocamlyacc" "ocaml" "ocamlopt" "ocamlc" "toplevel"
      "documentation" "mdx" "cram" "coq.theory" "foreign_library" "foreign_stubs"
      "lang" "name" "names" "public_name" "public_names" "package" "version"
      "generate_opam_files" "using" "source" "license" "authors" "maintainers"
      "synopsis" "description" "depends" "conflicts" "depopts" "tags"
      "context" "profile" "workspace" "lock_dir" "repository" "toolchain"
      "libraries" "modules" "modules_without_implementation" "private_modules"
      "wrapped" "modes" "flags" "link_flags" "ocamlc_flags" "ocamlopt_flags"
      "preprocess" "preprocessor_deps" "pps" "staged_pps" "per_module" "lint"
      "inline_tests" "enabled_if" "build_if" "optional" "select" "implements"
      "virtual_modules" "default_implementation" "instrumentation" "backend"
      "deps" "target" "targets" "action" "mode" "fallback" "promote" "locks"
      "run" "progn" "concurrent" "chdir" "setenv" "echo" "cat" "diff" "copy"
      "write-file" "with-stdout-to" "with-stderr-to" "with-outputs-to" "with-stdin-from"
      "system" "bash" "section" "files" "glob_files" "glob_files_rec" "source_tree"
      ":standard" ":include"))
  (define keywords
    (let ((t (make-hashtable string-hash string=?)))
      (for-each (lambda (s) (hashtable-set! t s #t)) dune-keywords)
      t))

  ;; A frame holds the opening position and the next expected datum.
  ;; Only explicit name and target fields contribute definitions.
  (define-record-type checkpoint (fields reader stack))
  (define (dune-lex text emit literals? previous save)
    (define stack (if previous (checkpoint-stack previous) '()))
    (define reader #f)
    (define issue #f)
    (define (paint a b k) (when (and emit (or (not literals?) (memv k '(2 3)))) (emit a b k)))
    (define (replace! kind) (set! stack (cons (cons (caar stack) kind) (cdr stack))))
    (define (consume!)
      (when (and (pair? stack) (memq (cdar stack) '(head name))) (replace! 'body)))
    (define (token kind a b)
      (define role (and (pair? stack) (cdar stack)))
      (define (named?)
        (and (memq role '(name names))
             (not (and (= b (+ a 1)) (eqv? (string-ref text a) #\-)))))
      (case kind
        ((#\() (consume!) (set! stack (cons (cons a 'head) stack)))
        ((#\))
         (cond ((pair? stack) (set! stack (cdr stack)))
               ((not issue) (set! issue (cons a "Unexpected closing parenthesis")))))
        ((literal)
         (if (and (not literals?) (> (- b a) 2) (named?) (eqv? (string-ref text a) #\")
                  (eqv? (string-ref text (- b 1)) #\") (not (eqv? (string-ref text (+ a 1)) #\\)))
             (paint (+ a 1) (- b 1) 5)
             (paint a b 2))
         (consume!))
        ((atom)
         (cond
           ((eq? role 'head)
            (let ((s (and (<= (- b a) 48) (substring text a b))))
              (replace! (cond ((member s '("name" "public_name" "target")) 'name)
                              ((member s '("names" "public_names" "targets")) 'names)
                              (else 'body)))
              (paint a b (if (and s (hashtable-contains? keywords s)) 1 7))))
           (else
            (when emit
              (let ((c (string-ref text a)))
                (paint a b
                  (cond ((and (eqv? c #\%) (< (+ a 1) b) (eqv? (string-ref text (+ a 1)) #\{)) 4)
                        ((named?) 5)
                        ((char-numeric? c) 4)
                        ((or (eqv? c #\:) (eqv? c #\\)) 1)
                        (else 7)))))
            (consume!))))))
    (let ((problem
            (scan-scheme-fragment text token 'dune (lambda (a b) (paint a b 3))
              (and previous (checkpoint-reader previous)) (and save (lambda (r) (set! reader r))))))
      (when (and save (or reader (pair? stack))) (save (make-checkpoint reader stack)))
      (or issue problem (and (pair? stack) (cons (caar stack) "Unclosed parenthesis"))))))
