# Extending Rev Emacs while it runs

Open a document, or press q to leave Workbench. Press M-: (Option-Shift-; on
a US Mac keyboard) or C-c z : and paste the following forms together.
Press Return to evaluate them in order or C-g to cancel. On macOS
and GTK, Shift-Return inserts a newline. In a terminal, use bracketed
paste so embedded line breaks stay inside the prompt. Evaluate only
trusted input. Existing profiles need no changes.

~~~scheme
(define-interactive (stamp ctx) "Insert lambda" (insert! "λ"))
(local-set-key! "C-c j" 'stamp)
(set-local! 'display-line-numbers 'relative)
~~~

Try C-c j, then C-x u. Press C-h k and **press** C-c j to inspect the
binding without executing it. Type q to leave Help. Open another file.
The command still works through M-x stamp. The local key and line number
override stayed in the first document.

## Evil extensions

See [Evil extension examples](EVIL.md#scheme-extension-api) for state maps,
motions, operators, text objects, jump hooks and Ex commands. They share
the same package scopes, unload behavior and callback budgets as other
Scheme commands. Existing profiles keep their Emacs bindings until Evil
is enabled.

## User palettes

Import `(cf palette)` in `init.scm`. Define palettes **before** the final
`editor-theme!` call so saved names resolve on startup. In a profile
that already loads `custom.scm` before selecting the theme, put the
definition there. This example uses the new theme as the default and
keeps interactive changes in memory.

~~~scheme
(import (cf palette))
(define-theme! 'ink-light 'lacold-rainbow-light
  '((background . "#FAFAF6") (keyword . #x704596)
    (function . "#477500") (method . "#1F7329")
    (type . "#006E83") (parameter . "#B44909") (macro . "#365DA8")))
(define-theme! 'ink-dark 'lacold-rainbow-dark
  '((keyword . "#DCBEFF")))
(editor-theme! 'ink-light)
~~~

To retain the bundled preference file, keep the original `editor-theme!`
call with its path and change just its first argument. A theme is a copy
of its parent palette with validated RGB overrides. Choose a parent
other than `system`. Built-ins and aliases are reserved. Use names ending
in `-light` and `-dark` for pairing. Available slots are `foreground`,
`background`, `cursor`, `selection`, `comment`, `gutter`, `error`,
`string`, `number`, `function`, `keyword`, `blue`, `teal`, `purple`,
`ochre`, `magenta`, `green`, `indigo`, `red`, `method`, `type`,
`parameter` and `macro`.
Existing profiles inherit the new colors from the parent theme.
To keep both kinds of calls the same color, give `function` and `method`
the same value. `(theme-names)` lists
choices and `(current-theme)` reads the active name.

`M-x load-theme` previews the highlighted palette as you browse.
`C-g` restores the original theme, including an Auto setting.
`RET` applies the selected palette and saves its name if
configured. It runs no theme code, stacks no faces and leaves fonts and
editing settings alone. `M-x preview-theme` only changes the live display.
`M-x reset-theme` restores the profile default immediately and writes
`default` to a configured `theme.local` so later defaults take effect.
A recognized `CONFIG_THEME` overrides startup and prevents preference
writes. A conflicting external edit prevents the save. Profile reload
(`C-c , R`) also discards a preview. These guarantees cover palette
changes. A user's own Scheme code can have separate side effects.

To refresh the bundled palettes from unpacked VS Code extensions, run
`python3 admin/import-vscode-themes.py "$LACOLD_EXTENSION" "$CATPPUCCIN_EXTENSION"`
with the Lacold 0.3.2 and Catppuccin 3.19.0 extension directories.
Use `ruby admin/import-lacold.rb "$LACOLD_020_SOURCE"` for legacy palettes.
Rebuild after either command. If a new built-in name conflicts with
a profile's `define-theme!`, rename the custom theme and its references.
The packaged editor uses the generated Scheme table directly.

## Learn Scheme

Press `C-c W l` or run `M-x scheme-tutorial`. The lesson is an editable
buffer. Press `C-c z p` (`preview-profile`), type `yes` and press Return.
Select `hello` and press `C-c j`. Undo with `C-x u`. Change the delimiters
in the command and preview again. This example also works in the
[browser](WEB.md).

~~~scheme
(import (cf extensions) (cf palette))
(editor-theme! 'solarized-light)
(define-interactive (my-wrap ctx) "Wrap selected text"
  (insert! "[" (region-string) "]"))
(global-set-key! "C-c j" 'my-wrap)
~~~

To keep it, copy the example to your personal `init.scm` after
`(editor-defaults!)`. Change the last line to choose a free key if
`C-c j` is already bound. The shortcut is installed only when you run
the example. Existing profiles need no edits.

The lesson runs on top of the saved desktop profile. In the actual
init buffer a preview evaluates the entire unsaved profile, including
its `profile-serve` call. Both replace session-only registrations just
like a reload. A failed preview leaves the active command registry in
place and moves point to the failing top-level form. The preview
itself never saves the source. Run only trusted code since explicit
file writes and other external effects of Scheme cannot be undone.

* `C-c z u` (`restore-profile-source`) restores the last successfully
  previewed source for the current buffer or its starting text. Confirm
  before replacing the text. Undo this edit with `C-x u`.
* `C-c , R` restores the saved settings and keeps buffer edits.
* `C-x C-s` in the init buffer saves your changes. Reload to apply them.

## Files and sessions

The profile uses Scheme. To migrate `(global-auto-revert-mode 1)` and
`(desktop-save-mode 1)` from init.el, put these settings after the
profile's defaults. Both are off initially.

~~~scheme
(import (cf extensions))
(set-default! 'global-auto-revert-mode #t)
(set-default! 'auto-revert-interval 2)
(set-default! 'desktop-save-mode #t)
(mode-hook! 'org (lambda (path) (set-local! 'auto-revert-mode #f)))
~~~

For the equivalent of `(server-start)`, use the `--server` launch option
or `M-x server-start` in an existing session. See [local clients](DAILY.md#local-clients).
Use `C-c w l` for the former quick buffer list. Dired's mark-all key is
now `*`, freeing `M` for permissions.

## From experiment to profile

The live evaluator starts with the active profile plus (cf extensions).
To keep a definition, put it in your trusted init.scm or in a file that
it loads. Keep the existing profile-serve call. The personal Workbench
profile also loads custom.scm. A minimal addition to either file follows.

~~~scheme
(import (cf extensions))

(define-interactive (quote-selection ctx) "Wrap selection in angle quotes"
  (insert! "«" (region-string) "»"))

(define-minor-mode! 'review-mode "Toggle review keys" #f)
(minor-mode-set-key! 'review-mode "C-c j" 'quote-selection)
(mode-default! 'markdown 'review-mode #t)
(mode-default! 'scheme 'display-line-numbers 'relative)
(mode-hook! 'scheme
  (lambda (path) (set-local! 'display-line-numbers-width 4)))
~~~

Save and press C-c , R. Open a Markdown file, select a phrase and press
C-c j. Undo restores both the text and the selection. M-x review-mode
toggles its bindings for the current document. C-h m lists active modes,
settings and custom maps. A Scheme file inherits relative numbers with
at least four digits of space.

Use [review.scm](review.scm) for a complete, optional Workbench extension.
Load it once with M-x load-file or C-c z L. In the application bundle
the example lives under Contents/Resources/review.scm. Make an edit, open
another buffer, press C-c U and use Return or v to jump to an unsaved
document. C-c W then u opens the same list. The example never saves files.
To customize it, copy the file next to your profile and load the copy
from init.scm.

~~~scheme
(load (path-build (path-parent (car (command-line))) "review.scm"))
~~~

## Inspect, evaluate and reload

| Key | Effect |
| --- | --- |
| C-h k | Press a chord or type a key name to inspect its command and scope |
| C-h f / C-h w | Search registered commands and list their effective keys |
| C-h v | Inspect an editor variable, its value and source |
| C-h m | See the current document's modes, variables and custom keys |
| C-h B | Search bindings and **run** a selection |
| M-: / C-c z : | Evaluate trusted Scheme directly in this editor |
| C-M-x | Evaluate the top-level Scheme form at point |
| M-x ielm | Open a live Scheme transcript sharing the editor's bindings |
| C-j in lisp-interaction-mode or C-c z P | Evaluate the last form and insert its value as a comment |
| C-x C-e | Read accessible text up to point and run only the final top-level datum |
| C-c z R / C-c z B | Run the region or the accessible buffer in this editor |
| C-c z L | Load a local UTF-8 Scheme source file into the session |
| C-c z e / C-c z i | Run Scheme in a separate process, display the result or insert output comments |
| C-c , R | Rebuild the session from the trusted startup profile |

C-x C-e requires a readable sequence of complete top-level forms up to
point. Select a region for a nested form. Live source input is limited to
262,144 characters. File, last-form, region and buffer execution require
confirmation. Use only trusted code. Live evaluation runs synchronously
with the editor's permissions, bounded by a Chez engine tick budget
(`eval-budget` / `eval-budget!`, default 5,000,000 ticks) so a runaway
loop aborts with `"Evaluation exceeded time budget"` and rolls back
mutable top-level values instead of freezing the UI. The separate
process also has your account's permissions.

In `M-x ielm`, type `(define (greeting) "hello")` and press `C-j`.
Type `(greeting)` and press `C-j` again. The result appears as a Scheme
comment. In an untitled interaction buffer `C-j` runs immediately. Use
only trusted forms. In file buffers the command asks for confirmation.

Definitions in the profile, `M-:`, `ielm`, and loaded source share one
top-level environment. Redefining a helper updates commands that call
it through that binding. A closure that explicitly captured a value in
a local variable keeps that value. Re-registering an interactive command
updates all keys that refer to its name. Profile reload starts from a
fresh environment, clears transient commands, pages, keys and variables,
then reapplies mode hooks to open documents. Documents, selections, pane
layout and undo history survive. Imported compiled libraries require a
rebuild and restart.

A failed evaluation or failed reload leaves the previous registry active.
The live evaluator restores existing mutable top-level values on error.
New names, syntax definitions and mutations inside objects can survive a
failed evaluation. Reload the profile to start with fresh bindings.
Pending insertions are submitted as one edit after validation. An exception
in a native edit hook discards the proposed edit and its staged settings.
Undo covers document edits. It does not undo configuration, filesystem
writes, process launches, arbitrary Scheme mutation or an operation already
submitted through the low-level context. Keep effects at the end of a
command and keep mode hooks small.

`command-hook!` and `file-hook!` are available from `(cf extensions)`,
including in a package loaded after startup. Hooks run in registration
order with the evaluation budget. A hook belongs to the package or
extension that registered it, as do the local settings and keys it
installs. Unloading an owner skips its remaining hooks in the current
notification. Additions run on the next notification. An unscoped live
registration lasts until a successful profile reload.

For example, a local package can enforce a save rule without redefining
the save command. Replace an Elisp buffer-local `before-save-hook` with
an explicit mode or buffer guard in the callback.

```scheme
(file-hook! 'before-save
  (lambda (path text)
    (when (and (eq? (current-major-mode) 'scheme)
               (positive? (string-length text))
               (not (char=? #\newline (string-ref text (- (string-length text) 1)))))
      (error 'source "Add a final newline before saving"))))
```

To port a `before-save-hook` that calls `delete-trailing-whitespace`,
enable the built-in mode for the relevant languages. These settings
also keep extra blank lines at the end of Scheme files.

```scheme
(import (only (cf extensions) mode-default!))
(mode-default! 'scheme 'delete-trailing-whitespace-mode #t)
(mode-default! 'scheme 'delete-trailing-lines #f)
```

Save hooks receive the proposed text after formatting and cleanup.
Raising an error rejects the edits for the entire save batch.

## Major modes

Each mode declared with `editor-mode!` or `editor-file-mode!` in the
startup profile gets an interactive command. For example, add the
following after `(editor-defaults!)`, reload with `C-c , R`, and run
`M-x demo-mode`.

```scheme
(import (cf hooks) (cf extensions))
(editor-mode! 'demo '(".demo") "//" 2)
(mode-hook! 'demo
  (lambda (path) (set-local! 'display-line-numbers #t)))
(mode-hook! 'cpp
  (lambda (path) (set-local! 'display-line-numbers 'relative)))
```

Use the Scheme symbol in hooks and mode maps. For example, translate
`c++-mode-hook` to `(mode-hook! 'cpp ...)` and `org-mode-hook` to
`(mode-hook! 'org ...)`. Keep `(org-commands)` in the package list for
Org editing. `M-x emacs-lisp-mode` selects the `elisp` editing rules.
Extensions run in Chez Scheme.

Selecting a major mode clears the old local settings, keys and display
ranges before running the new hooks. If a hook fails, the previous
mode and settings remain active. A file hook for `mode-activated`
receives `'change` for an explicit mode switch. Use `(current-major-mode)`
for the active symbol and `(mode-for-file path)` for automatic selection.

An optional fifth argument to `editor-file-mode!` can refine a path
match using the first 65,536 characters of an open document. It runs
only after the path predicate matches. A path-only lookup skips rules
that need document text. Later declarations still take precedence.

The bundled profile recognizes interpreter lines before file names.
To replace the built-in mapping, call `editor-interpreter!` after
`editor-defaults!` with a procedure taking the first line after `#!`
and returning a registered mode symbol or `#f` for ordinary file rules.
For Python, the buffer-local `python-indent-offset` and `indent-tabs-mode`
are ready when mode hooks run. Set `python-indent-guess-indent-offset`
to `#f` to disable detection.

For the equivalent of enabling `subword-mode` from a mode hook, use
`(mode-default! 'cpp 'subword-mode #t)`. To move by whole identifiers
in Scheme, use `(mode-default! 'scheme 'superword-mode #t)`. You can also
change a single buffer with `(set-mode! 'subword-mode #t)`. The commands
`global-subword-mode` and `global-superword-mode` set a default, leaving
more specific choices intact.

### Uniquify

The global `uniquify-buffer-name-style` controls names in the switcher,
Ibuffer and the mode line. File paths and recovery keys stay unchanged.
Use `set-default!` in your profile in place of Elisp `setq`. Reload
the profile or call `M-x uniquify-all-buffers` after a live change.

| Scheme value | Example with a shared `src` directory name |
| --- | --- |
| `'post-forward-angle-brackets` (default) | `main.ml<one/src>` |
| `'forward` | `one/src/main.ml` |
| `'post-forward` | `main.ml\|one/src` |
| `'reverse` | `main.ml\src\one` |
| `#f` | `main.ml`, `main.ml<2>` |

A custom formatter receives a basename and a list of directory
components in path order. Return one display name.

```scheme
(import (only (cf extensions) set-default!))
(set-default! 'uniquify-buffer-name-style
  (lambda (base dirs)
    (format "~a (~a)" base (car dirs))))
```

### Imenu indexes

`M-x imenu` and `M-g i` search the accessible part of the buffer.
When the profile includes `(consult-commands)`, `M-g i` uses Consult's
picker and `M-g I` searches all open buffers. The line and column in a
candidate start at one. `M-,` returns to the previous location.

For a browsable outline, press Return on **imenu-list** in
`M-x list-packages`, then run `M-x imenu-list` in your source buffer.
Use `n` and `p` to choose a definition, `o` to show it in another pane
and Return to visit it. The outline keeps the keyboard focus after
`o`. Use `C-x o` to edit the source and again to return. Press `g` to
refresh after edits and `q` to close the outline. It follows the same
buffer across switches, includes only accessible text and refuses
stale links. A closed buffer cannot be silently replaced by another
file with the same name.

Existing profiles keep their Imenu bindings. To replace an Elisp
`imenu-list` shortcut, put this after `(editor-defaults!)` in
`init.scm` and reload with `C-c , R`. Choose an unused key.

~~~scheme
(import (cf extensions))
(register-bundled-package! 'imenu-list)
(global-set-key! "C-c i" 'imenu-list)
~~~

Port an Elisp `imenu-generic-expression` to a list of group labels,
Emacs-style regular expressions and capture numbers (0 through 9).
Use `#f` for an ungrouped entry. In a Scheme string double the backslashes
that introduce capture groups.

```scheme
(import (only (cf runtime) mode-default!))
(mode-default! 'text 'imenu-generic-expression
  '(("Part" "^Section: \\([^\r\n]+\\)" 1)
    (#f "^Task: \\([^\r\n]+\\)" 1)))
```

For structured input, a buffer-local `imenu-create-index-function`
takes precedence. It receives one string containing the accessible text.
Return a list of `(offset . name)` pairs, using zero-based Unicode scalar
offsets relative to that string. When porting Elisp subtract `point-min`
from each position and put the offset first. For example, to provide
two fixed destinations use the following in a profile.

```scheme
(mode-default! 'text 'imenu-create-index-function
  (lambda (text)
    (list (cons 0 "Start") (cons (string-length text) "End"))))
```

### ElDoc

ElDoc is on by default in Scheme, Racket and OCaml. To port an Elisp
mode hook that calls `eldoc-mode`, give the major mode a default in
`init.scm`. A local toggle overrides that default.

```scheme
(import (only (cf extensions) set-default! mode-default!))
(mode-default! 'racket 'eldoc-mode #t)
(mode-default! 'scheme 'eldoc-idle-delay 0.25)
(mode-default! 'ocaml 'eldoc-print-after-edit #t)
```

The delay is in seconds and defaults to 0.5. Automatic lookup skips
buffers larger than 1,048,576 accessible characters. Set
`eldoc-max-buffer-size` to zero to remove this limit. The explicit
[ElDoc commands](DAILY.md#eldoc) can inspect larger buffers.

Replace Elisp callback providers in `eldoc-documentation-functions`
with synchronous Scheme procedures. Each receives a mode symbol, the
immutable accessible text and a zero-based character offset. Return
`#f` to pass, or a string whose first line fits in the echo area.
Keep providers quick and free of side effects. The following example
also enables idle documentation in Text mode.

```scheme
(mode-default! 'text 'eldoc-documentation-functions
  (list (lambda (mode text point)
          (and (< point (string-length text))
               (format "U+~4,'0X" (char->integer (string-ref text point)))))))
```

The default `eldoc-documentation-strategy` is `first`. Profile
procedures run in list order before the built-in provider and share
one evaluation budget. Use `'compose` to collect answers in the
documentation buffer, up to 32,768 characters in total.
Inside an interactive extension, `(eldoc-current-documentation)`
returns the text or `#f`.

### Which Function

Use the Scheme mode symbols from `editor-mode!` when porting
`which-func-modes`. For example, translate `scheme-mode` to `scheme`
and `tuareg-mode` to `ocaml`. A value of `#t` covers all supported modes.

```scheme
(import (only (cf extensions) set-default! which-function))
(set-default! 'which-function-mode #t)
(set-default! 'which-func-modes '(scheme racket ocaml markdown org))
(set-default! 'which-func-display 'mode-and-header)
```

Inside an interactive command, `(which-function)` returns the current
name as a string, or `#f` outside a definition. Scheme and Racket track
the enclosing defining form. Other modes use the current or preceding
Imenu entry. The `which-func` field in a custom mode line shows this
name with brackets. Set `which-func-unknown` to change the empty label.

Automatic indexing is limited to 262144 accessible characters. Set
`which-func-maxout` to zero to lift that limit. An explicit `M-x
which-function` can index larger buffers. A custom Imenu procedure
runs only on explicit requests. After an edit, run `M-x imenu` or
`M-x which-function` to refresh its cached result.

## Commands and keymaps

- Define an interactive procedure with define-interactive or call
  (editor-command! 'name "Title" (lambda (ctx) ...)). It appears in M-x,
  Help and the Cocoa Scheme menu. Use distinct names for new commands.
  Existing profile and editor command names are reserved. Rebind their keys
  to change behavior.
- Keys in the default command list must be unambiguous. If a profile
  reload reports `Conflicting prefix C-x p in C-x p f`, keep the longer
  project binding and give the custom command an unused key, for example
  `(keys "C-c j j")` in its `define-command` form in `init.scm`. The
  previous working profile remains active after a failed reload.
- Bindings resolve in the order local-set-key!, active minor-mode-set-key!
  maps (most recently declared first), mode-set-key!, global-set-key! and
  profile defaults. All take a key string and a symbol or command name.
  Mode maps also take the mode symbol first. Pass #f to remove an override.
  A higher-priority key can shadow a prefix or turn a key into a prefix.
  The latest assignment wins within a map. Unknown targets fail validation.
- Use C-c followed by a letter for a portable key. Control and Option
  prefixes can override native Cocoa editing while a map is active.
  Unclaimed text, marked IME input, native Command shortcuts, terminal
  escape handling and minibuffer input follow host-specific rules.
  C-g and M-x are reserved. Some terminals send Backspace for C-h.
  Use F1 k, M-x describe-key or an explicit CSI-u Control-h on those terminals.
- Function keys are named `F1` through `F12` in Scheme. For example,
  replace an Elisp binding for `<f12>` with
  `(global-set-key! "F12" 'imenu)`. Use `"C-S-F12"` for Control-Shift-F12.
  The desktop or terminal may reserve some combinations. In a terminal
  buffer's char mode, function keys go to the child process.
- Help (`C-h k`, `C-h f`, `C-h v`, `C-h m`, `C-h w`, `C-h a`) now opens a real
  read-only `*Help*` buffer (`special` major mode) with `g` to refresh against
  the inspected buffer and `q` to return, so `C-s`, `C-x 2`, `C-x b` and `M-w`
  work natively. C-h f describes registered commands, not arbitrary Scheme procedures.
- Use (point), (mark), (buffer-substring a b), (region-string),
  (insert! text ...) and (replace-region! text) during interactive calls.
  Positions count Unicode scalars from zero relative to accessible text.
  Insertions accumulate at the original point or replace the original
  selection. Queries read the original text until the command returns.
  replace-region! requires an active region.
- The ctx procedure is valid only during the call. Query (ctx 'path),
  (ctx 'mode), (ctx 'selection) for two values, (ctx 'commands) for
  descriptors or (ctx 'prompt "Label") for text. Use (ctx 'read-file
  "Label") for path completion. See [interactive.scm](cf/interactive.scm)
  for the single-submission interface and [DAILY.md](DAILY.md) for
  asynchronous work and file hooks. Never store a live ctx for later.

## Keyboard macros

To keep a recorded sequence, put point in `init.scm` after your profile
setup and run `M-x insert-kbd-macro`. Enter a new command name for the
latest recording, or the name of a macro saved with `C-x C-k n`. The
editor asks before inserting recorded prompt answers or search text.
Check for private data before sharing the file. Undo removes the whole
definition in one step. Save and reload with `C-c , R`.

For an Elisp keyboard macro, write down the commands and text it sends
or record the sequence again. A Scheme definition looks like this.

```scheme
(import (only (cf extensions) define-keyboard-macro!))
(define-keyboard-macro! "insert-label"
  '((type "# ") ("move-end-of-line") (paste "!") ("next-line" 2)))
```

Run it with `M-x insert-label`. A command step accepts an optional prefix
count. `type` follows the mode's typing rules and `paste` inserts literal
text. File confirmations always require fresh input. Existing profiles
need no changes. Macros declared by an extension go away when it unloads.

## Local projects

In `M-:` and interactive commands, `(project-current)` returns the
absolute local root or `#f` outside a recognized project. Keep this
string to query the same project after switching buffers. The following
queries take that string, or use the current project when omitted.

```scheme
(let ((p (project-current)))
  (and p (list (project-name p) (project-root p)
               (project-buffers p) (length (project-files p)))))
```

`project-buffers` returns live buffer names in most-recent-first order.
`project-files` returns sorted absolute paths using the same ignore
rules as project search. It reports an error if the scan is incomplete.
`(project-known-project-roots)` lists the available roots.
`(default-directory)` is the working directory for `run-process!`.
Named buffers inherit it from their creator. `C-x p o` temporarily sets
it to the project root for one command.

## Local variables and display

`buffer-value` checks dynamic bindings, buffer locals, file settings,
major mode defaults, global defaults and the installed profile in order.
Use `set-local!`, `mode-default!`, `set-default!`, `local-variable?` and
`kill-local-variable!` with a symbol. Values can include your own names.
Elisp's `(default-value 'fill-column)` keeps the same spelling in
`(cf extensions)`. It reads the global default or the installed value,
even when the current buffer overrides it. Use `default-bound?` for
`default-boundp`, or pass a fallback as the second argument to
`default-value`. An explicit `#f` still counts as a binding.

Mode hooks receive the path on open, Save As and reload. A local override
belongs to the document identity across renames, splits and tab changes.
Closing the document releases its local map.

| Variable | Supported values |
| --- | --- |
| display-line-numbers | #f, #t, 'absolute, 'relative or 'code |
| display-line-numbers-width | Minimum digit width, 1 through 12 |
| syntax-highlighting | #t or #f, subject to language and size limits |
| electric-pair-mode, electric-indent-mode | Boolean, both enabled by default |
| indent-tabs-mode | Boolean, initially #f. Controls plain text tab stops |
| delete-trailing-whitespace-mode | Trim line ends on save. Initially #f |
| delete-trailing-lines | Delete extra blank lines at the end during whole-buffer cleanup. Initially #t |
| buffer-read-only | Boolean, initially #f except in special mode. Also protects undo and redo |
| bind-printable-keys | Give bound printable keys priority over self-insertion in an editable buffer. Defaults to `#f`. Read-only buffers already use bindings. |
| ns-option-modifier | `'meta` (default) or `'none` for native Option text input |
| mode-line-format | `'auto` or a list of field names and literal strings |
| variable-pitch-font | Cocoa interface family, follows the main font unless explicitly set |
| cursor-type | `'bar`, `'box` or `'hbar` in the direct Metal editor and embedded Cocoa terminal |
| cocoa-renderer | Window-wide default of `'auto`, `'metal`, `'appkit` or `'verify` |
| A declared minor mode | #t or #f, also controlled with set-mode! |

C-c ; n toggles display-line-numbers-mode for one buffer. C-c ; R
switches between relative and absolute numbers. The current line stays
absolute. Each pane computes offsets from its own point. M-x
reset-line-numbers restores inheritance. C-c ; s toggles syntax colors
locally. Cocoa draws an NSRulerView and the terminal draws its own gutter.
The Scheme display policy selects the style and width for both.

### Type and mode line

Use these forms after loading `(cf extensions)` in a profile. Try one
with M-: to see the change before saving your profile. A profile reload
replaces live settings, including buffer-local ones made interactively.

```scheme
(set-default! 'variable-pitch-font "IBM Plex Sans")
(mode-default! 'org 'cursor-type 'box)
(set-default! 'mode-line-format
  '(modified buffer mode which-func scope position percent selection tabs buffers))
```

The same list works in Cocoa and Terminal. Use `path` for the full path,
`buffer` for its last component and `encoding` for UTF-8. Empty fields
collapse. Position counts lines and Unicode scalars from one. The
selection field counts selected scalars. Fixed strings are printed
literally. Evaluation during redisplay is disabled. For example, try
`(set-local! 'mode-line-format '(modified "Notes" buffer position))`.
Use `(kill-local-variable! 'mode-line-format)` to restore inheritance.
The `auto` default keeps the terminal's compact path display. Read-only
pages show the page name and selected entry. A long command message
temporarily occupies the Cocoa mode line.

Keep `editor-display!` for the main font, point size and Han fallback.
Its first argument also accepts `'solarized-light` or `'solarized-dark`.
The main font and the Han fallback both default to `'regular`. Set `font-weight` and `han-font-weight` independently with
`set-default!`. Both accept `'regular`, `'medium`, `'semibold` and
`'bold`. The line number face follows the main size and weight.
Page headings, hints, messages, the sidebar and Workbench labels and paths
follow the main font. Set `variable-pitch-font` as above to opt into a separate
family. Remove that setting to follow changes from `M-x set-frame-font` again.
Dired file names, the prompt, input and matches use the fixed family.
Install the requested fonts locally. Missing faces use the system family
for that role. TextKit resolves CJK, symbols and emoji per run. The
Metal cursor is steady and hides when focus leaves the editing pane.
If a character shows a missing-glyph box, move point just before it and
press `C-x =`. Both front ends report the Unicode scalar, general
category and UTF-8 length. Cocoa also asks Core Text for the font names
of the entire composed character. A LastResort font means the current
font cascade lacks coverage. Terminal fonts belong to the terminal app.
See [renderer controls and measurement](METAL.md).

## Read-only buffers and Workbench

Use show-page! with a *Name* and a renderer that accepts a fresh query
context. Return a list of page-heading, page-text, page-action and page-link
rows. Each button carries a registered session command name and optional
detail and payload. Retrieve a string, fixnum or page location through
`(ctx 'page-value)`. Actions can query, prompt, navigate and open pages.
The restricted page context rejects edits to the covered document.
A page never participates in save-all, undo, language servers or replacement.

For a link to an open buffer, replace a saved slot number with
`(page-location view slot point)`. On activation, pass the payload to
`(page-location-slot ctx location)` to resolve the current slot. A closed
target raises an error even if its slot has been reused. A scalar point
also checks the revision and narrowing before a jump. Use
`(page-location-point location)` for that offset or supply `#f` when building
a link that follows the buffer across edits. See [review.scm](review.scm).

A page action can call `(ctx 'page 'preview)` for the selected
revision-checked location. This moves point in a visible source pane
or opens a new one without changing the page's keyboard focus. The
point in the link is relative to the accessible text. See
[imenu-list.scm](imenu-list.scm) for an example.

Pass optional character bindings and a hint to show-page!. Use arrows,
n/p, Tab, g to refresh, b to switch, q to hide or C-x k to forget the page.
Use (workbench-action! #\u "Unsaved" 'review-unsaved) to add a button
and a shortcut together. Pass #f instead of the command to restore the
default. Workbench reserves g, q, b and /. Failed reload preserves old
renderers. Successful reload drops them.

For a listing that should behave like a real buffer, with motion, search
and split panes, use an auxiliary buffer as [Dired](cf/dired.scm) and
Ibuffer do: `(ctx 'make-auxiliary name text state keys #t point 'mode)`
creates it, `(ctx 'auxiliary)` returns `state` in later commands and
`(ctx 'refresh-output state text point)` replaces its text in place.
Parameterize `auxiliary-directory` from `(cf interactive)` to choose
its default directory.

### Migrating Dired extensions

Dired is no longer a page. Its buffer has the `dired` major mode and
buffer-local keys, so `C-x b`, `C-x 2`, `C-s` and `M-w` work in it.

- `(ctx 'page 'directory-key #\m)` is gone. Call the command instead,
  for example `(ctx 'call "dired-mark")`. `directory-key` is no longer
  exported from `(cf directory-edit)`.
- `(ctx 'directory-selection)` returns the marked files, or the file at
  point, of the focused Dired buffer as `(path . stamp)` pairs.
- Pages no longer list Dired directories. `(ctx 'page-list)` has only
  `*Workbench*` and `*Special*` pages. Find Dired buffers with
  `(ctx 'count)` and `(ctx 'buffer-mode i)`, which returns `dired`.
- `q` in Dired runs `quit-window` and keeps the buffer. Close it with
  `C-x k`. `C-x C-s` reports that nothing needs saving.

## Indentation guides

`M-x indent-bars-mode` toggles guides in the current buffer. An existing
profile stays unchanged. To replace an Elisp `indent-bars-mode` hook
in `init.scm`, enable the mode after `(editor-defaults!)`.

~~~scheme
(import (cf extensions))
(mode-default! 'cpp 'indent-bars-mode #t)
(mode-default! 'python 'indent-bars-mode #t)
(mode-default! 'text 'indent-bars-spacing 2)
~~~

`indent-bars-spacing` accepts an integer from 1 to 16, or `#f` to
follow the mode and project indentation settings. A mode without an
indentation width uses four columns. Spacing affects display only.

## Whitespace mode

Replace `(setq-default show-trailing-whitespace t)` in Elisp with
`(set-default! 'show-trailing-whitespace #t)` in a Scheme profile.
For detailed highlighting in individual modes, use

```scheme
(import (cf extensions))
(mode-default! 'ocaml 'whitespace-mode #t)
(mode-default! 'ocaml 'whitespace-style
  '(face tabs trailing space-before-tab lines-tail missing-newline-at-eof))
(mode-default! 'ocaml 'whitespace-line-column #f)
(define-face! 'whitespace-trailing 'hi-pink)
```

`face` enables colored spans. Choose `spaces` (including nonbreaking
spaces), `tabs`, `trailing`, `space-before-tab`, `space-after-tab` and
`big-indent` (four consecutive tabs or 32 consecutive spaces).
`lines` marks the entire long line, `lines-tail` only the overflowing
part. The limit is 80 display columns by default. Set it to `#f` to
follow `fill-column`. `missing-newline-at-eof` marks the final
character if the buffer ends without a newline.

`space-mark`, `tab-mark` and `newline-mark` work independently of
`face`. The default style includes `tab-mark`. Replace an Elisp
`whitespace-style` set with a list of symbols in the profile.

```scheme
(mode-default! 'text 'whitespace-mode #t)
(mode-default! 'text 'whitespace-style '(space-mark tab-mark newline-mark))
```

## Show Paren

Show Paren is enabled by default in editing buffers. Put point just
before an opening delimiter or just after a closing one. Matching
delimiters use the `show-paren-match` face. A mismatched pair or an
unpaired delimiter uses `show-paren-mismatch`. Toggle the default with
`M-x show-paren-mode` or set a buffer override with
`M-x show-paren-local-mode`. A local setting survives a global toggle.
Use `(kill-local-variable! 'show-paren-mode)` to inherit the default.

For the equivalent of Elisp Show Paren customizations, put the following
in `init.scm` after `(editor-defaults!)`.

```scheme
(import (cf extensions))
(set-default! 'show-paren-style 'mixed)
(set-default! 'show-paren-when-point-inside-paren #t)
(mode-default! 'scheme 'show-paren-not-in-comments-or-strings 'all)
(mode-default! 'ocaml 'show-paren-when-point-in-periphery #t)
(mode-default! 'text 'show-paren-mode #f)
```

The default style is `parenthesis`. Use `expression` to color the interior
with `show-paren-match-expression`, or `mixed` to do so when the mate is
outside the visible rows. Set `show-paren-highlight-openparen` to `#f`
to omit the opener under point. The periphery option checks indentation
and end-of-line whitespace. Strings and comments have their own pairs.
Use `on-mismatch` to suppress mismatches there, `all` to skip both, or
`#f` to show both. Character literals such as `#\)` are skipped.

Matching respects narrowing and runs independently of syntax colors.
`show-paren-distance` defaults to 102400 Unicode characters and accepts
1 through 1048576. If a delimiter is too far away to check, the editor
leaves it unmarked. Scans also skip exceptionally long lines that extend
more than 262144 characters beyond the requested range.

## Hi Lock

Use `M-s h r` to highlight a buffer regexp. Enter a face name or press
`RET` for the next color. A numeric prefix selects capture 1 through 9.
For example, type `C-u 1 M-s h r`, enter `id=\([0-9]+\)`, then accept
the suggested face to highlight the number alone. `M-s h l` colors the
whole matching line. `M-s h p` accepts flexible whitespace and allows
lowercase initials to match capitals.

`M-s h .` uses the symbol at point and picks a face automatically.
Names are case-sensitive and follow the current language's identifier
rules, including Scheme predicates and primed OCaml names. `M-s h u`
removes a selected rule. Use `C-u M-s h u` to remove all of them.
`M-x hi-lock-mode` suspends or resumes this buffer's rules. Use
`M-x global-hi-lock-mode` to change the default.

To migrate a Hi Lock hook to `init.scm`, set the mode defaults after
`(editor-defaults!)`. Each row gives the match kind, pattern, face and
optional capture number. Use two backslashes for a regexp escape in
a Scheme string. Set `hi-lock-auto-select-face` to skip the face prompt.

```scheme
(import (cf extensions))
(set-default! 'hi-lock-auto-select-face #t)
(mode-default! 'scheme 'hi-lock-mode #t)
(mode-default! 'scheme 'hi-lock-patterns
  '((symbol "call/cc" hi-yellow)
    (lines "FIXME" hi-pink)
    (regexp "id=\\([0-9]+\\)" hi-green 1)
    (phrase "check this" hi-blue)))
```

Use `M-s h w` (`hi-lock-write-interactive-patterns`, also `C-x w b`)
to insert your current patterns as comments above the current line.
The command leaves a leading shebang, language or XML declaration
and Markdown metadata in place. Save the buffer as usual.
To migrate an Elisp Hi Lock comment,
write a JSON array with the kind, pattern, face and capture number.
Use 0 for the whole match. For example, in Scheme or Racket write

```scheme
;; Hi-lock: ["regexp","id=\\([0-9]+\\)","hi-green",1]
```

`M-s h f` (`hi-lock-find-patterns`, also `C-x w i`) explicitly reads
the comments in the accessible text. The editor never evaluates them
or loads them on file visits. It replaces `hi-lock-file-patterns` only
if every rule is valid. Imported rules are omitted on write. Set
`(set-default! 'hi-lock-exclude-modes '(text markdown))` to disable
reading comments in selected modes.

The first rule wins at an overlap. Up to 32 interactive and profile
rules take precedence over up to 32 file rules. Matches follow edits, undo and
narrowing, including when syntax highlighting is off. In large files
redisplay matches a window around the visible lines. A match must fit
within a scan window. Lines over 65,536 characters are skipped there.
Custom faces work too. Explicit overlays and diagnostics take precedence.

## Faces and overlays

In a document, evaluate the following with M-:. Select text
and run M-x review-region. Use C-g to clear the selection. Run M-x
clear-overlays to remove all user highlights from that buffer.

~~~scheme
(begin
  (define-face! 'review 'warning 'underline 'background)
  (define-interactive (review-region ctx) "Mark text for review"
    (let ((a (point)) (b (mark)))
      (unless b (error 'review "Select a region"))
      (overlay-put! 'review-note (min a b) (max a b) 'review))))
~~~

Use `(overlay-put! name from to face)` to create or replace one named
overlay over a nonempty half-open interval in Unicode scalars. The newest
overlay wins. Built-in faces include keyword, string, comment, warning,
success, link, error, underline, match and highlight. A custom face
combines a built-in palette entry with underline or background effects.
The face is resolved when you put the overlay. Run `(overlays-at-point)`
to inspect live marks or `(overlay-delete! 'review-note)` to remove one.
Use `(overlay-put-ranges! 'hits '((0 . 4) (10 . 13)) 'warning)` to
replace all ranges named `hits` together. An empty list clears that group.

These ephemeral ranges are buffer-local, shared by its panes and scoped
to an accessible text revision. They do not change the file, modified
flag or undo stack. A splice before a range moves it. Editing through the
range invalidates it. For batch edits the enclosing changed span counts
as one splice. Undoing a text edit cannot recover invalidated decorations.
After a local or remote reload replaces text, even overlays outside the
changed part expire. Recompute positions against the new text before
calling `overlay-put!` again. Existing key bindings continue to work.
Up to 4,096 user overlays can be active. Successful profile reload clears
them. A failed command discards staged changes. Org folds and language
diagnostics use their own layers and do not appear in overlays-at-point.

### Character properties

Use character properties to associate Scheme values with the text a
command inspected. Positions count Unicode scalars from zero in the
accessible buffer. Ranges include the start and exclude the end.

~~~scheme
(import (cf extensions))
(define-interactive (tag-review ctx) "Tag the selection for review"
  (let ((a (point)) (b (mark)))
    (unless (and b (not (= a b))) (error 'review "Select some text"))
    (put-text-property! (min a b) (max a b) 'review 'pending)
    "Marked for review"))
~~~

* `(get-text-property p 'review)` returns the effective value on the
  character at `p`, or `#f`. `(text-properties-at p)` returns an alist.
  Both accept the end of the buffer, where there is no character.
* `(next-single-property-change p 'review)` and
  `(previous-single-property-change p 'review)` find the next boundary
  strictly beyond `p` in the chosen direction. The backward search
  starts with the character just before `p`. Pass an optional final
  limit to stop there. With no change they return that limit or `#f`.
* `(remove-text-property! a b 'review)` and setting `#f` remove this
  owner's assignment. The latest assignment wins. Unloading a package
  reveals any surviving assignment it covered. Failed commands and
  failed package replacements roll back these changes.

Properties are session metadata local to a buffer. Panes share them.
An indirect buffer has its own table. Narrowing hides the inaccessible
intervals. Inserted text has no properties, as with GNU `insert`.
Surviving characters keep theirs across replacements, disjoint edits,
undo and redo. Replacing a character with an identical one still drops
its properties. Metadata never enters a file, the kill ring or undo
history. Undo cannot recover properties on deleted characters.

Use overlays for visual styles. Keys such as `face`, `read-only` and
`keymap` have no implicit behavior. Properties alone do not mark a file
modified or change its revision. A successful profile reload clears them.
Rebuild the native library and Scheme bundle together to use this API.

## Asynchronous extension commands

Import `(cf extensions)` in a trusted Scheme profile or evaluate this example
live. Select text in a local buffer, run `M-x uppercase-selection`, then use
`C-x u` to undo the replacement.

~~~scheme
(define-interactive (uppercase-selection ctx) "Uppercase the selected text"
  (run-process! '("tr" "a-z" "A-Z") (region-string)
    (lambda (output)
      (replace-region! output)
      "Uppercased ASCII letters")))
~~~

`(run-process! argv input finish [timeout-ms [output-byte-limit]])` starts
one local program with a list of literal string arguments. Its working
directory is the local buffer's parent. SSH buffers are rejected. The
program receives UTF-8 input on stdin. Only a successful exit with valid
UTF-8 stdout and no NUL bytes delivers the text to `finish`. Stderr is
discarded. Defaults are 10 seconds and 4 MiB of output. Maximums are
120 seconds and 16 MiB each for input and output.

Launch is deferred until the command returns and its bindings validate.
Schedule one process per command and put edits in the callback. The
callback runs during an idle turn with a fresh editor context. It can
read point, mark and buffer locals, and its insertions form one undo
group. A callback failure discards its staged text and settings. Never
save the launching command's `ctx` for later.
An existing `(lambda (output) ...)` callback keeps receiving just the
text. To open a results page, declare exactly two required arguments
`(lambda (fresh output) (show-page! fresh ...))`. If a procedure supports
both arities, the one-argument form wins.

The buffer identity, path, revision, narrowing, point and mark must
still match at delivery. Otherwise the editor drops the result.
`C-g` uses the editor's existing cancellation order, including the most
recent pending local tool. A successful profile reload stops pending
tasks. Undo and cancellation cannot reverse external side effects.

## Model connections

Existing profiles keep working. Run `M-x edit-user-init-file` and add
the following after `(editor-defaults!)`. Replace the example model
names and URLs. Reload with `C-c , R`. The functions are in `(cf hooks)`.

```scheme
(editor-agent-model! '(chat plan) 'anthropic
  "https://api.anthropic.com/v1" "YOUR_PLANNER"
  (lambda () (getenv "REV_PLANNER_KEY")))
(editor-agent-model! 'execute 'openai
  "https://api.openai.com/v1" "YOUR_EXECUTOR"
  (lambda () (getenv "REV_EXECUTOR_KEY")))
```

Use `'(chat plan execute)` to share a single model, or configure each
role separately. The last declaration for each role wins, including
external adapters registered with `editor-agent-tool!`. `chat` is for
`M-x agent-chat`. In an agent plan, `C-c C-p` uses `plan` and `C-c C-c`
uses `execute`. You can skip planning and paste a plan with `C-y`.

Model registrations stay unchanged. `M-x agent` resumes the last role
for this project in the running editor. If your `init.scm` binds the
former `ask-agent` alias, change that binding to `agent-ask` to prompt
immediately, or to `agent` to resume. Existing `agent-ask` bindings now
prompt for a question. Bind `agent-select-ask` to keep the previous
behavior of opening Ask without a prompt. In the same project conversation,
`M-x agent-ask` uses `chat`, `M-x agent-plan` uses `plan` and
`M-x agent-act` uses `execute`. A role without an HTTP model falls
back to `chat`. External programs remain scoped to region workflows.
The three runtime roles use the chat transport with a fresh, limited
[source snapshot](DAILY.md#ask-about-the-running-editor). Roles sharing
one model registration can continue the same exchange. Across separate
registrations, press `d` to review a handoff before sending it.

To bind the project conversation in a personal `init.scm`, add the following after
`(editor-defaults!)`. The same binding also works in live Scheme.

```scheme
(import (cf extensions))
(global-set-key! "C-c I" 'agent)
```

Only Agent replies are parsed as proposals. For example,
`{"message":"Use relative line numbers","changes":{"display-line-numbers":"relative"}}`
or `{"message":"Split below","changes":{"window":"split-below"}}`.
The other window values are `split-right` and `balance`. Unknown or
duplicate fields, invalid values and mixed window and setting edits
invalidate the entire proposal. Only an explicit review can apply it.

See [Agent capabilities](#agent-capabilities) for custom actions and
[Scheme review](DAILY.md#review-scheme-or-invoke-a-registered-capability)
for a one-off draft. Plain chat is unchanged.

| API style | Suffix added to the base URL | Authentication |
| --- | --- | --- |
| `'openai` | `/chat/completions` | Bearer |
| `'openai-responses` | `/responses` | Bearer |
| `'anthropic` | `/messages` | x-api-key and anthropic-version 2023-06-01 |

The URL can also be the full endpoint. A bare host defaults to `/v1`.
Use HTTPS, or HTTP on localhost, 127.0.0.1 or ::1 for local testing.
Redirects, URL credentials, fragments and queries are disabled. The
last argument is a string or a zero-argument procedure called at send
time. Use an empty string to omit authentication for a local model.
A missing environment variable stops the request. Apps opened from
Finder may lack shell variables. Launch from the configured shell or
provide a trusted key reader. Keep keys out of versioned profiles.

Python 3 on PATH is required for the bundled adapters. Model requests
use its standard library. Rev sends the key through stdin, never in
arguments. Child processes inherit the editor's environment. Chat uses
text streaming and accepts ordinary JSON replies. Region planning and execution use
non-streaming responses and instruct the model to return exactly the
JSON object described below. Review the diff before applying any change.

### Agent capabilities

Add trusted handlers after `(editor-defaults!)` in `init.scm` or
evaluate these forms with `M-:`. Existing profiles need no migration.

```scheme
(import (cf extensions))

(define-agent-capability! 'indent-guides
  "Enable indent guides in this buffer at a spacing of 1 to 16 columns."
  'integer
  (lambda (n)
    (unless (<= 1 n 16) (error 'indent-guides "Choose 1 to 16 columns"))
    (set-local! 'indent-bars-spacing n)
    (set-mode! 'indent-bars-mode #t)
    "Indent guides enabled"))

(define-agent-capability! 'hide-guides
  "Hide indent guides in this buffer."
  (lambda () (set-mode! 'indent-bars-mode #f)))
```

Use `M-x agent-act`, press `i` to inspect registered actions and ask
“Use indent-guides with spacing 4.” A provider can propose
`{"message":"Show guides","changes":{"capability":{"name":"indent-guides","argument":4}}}`.
The user sees the registered name, argument and description before
`y` invokes the procedure with the source buffer current. Only one
capability may be proposed per turn. No callback runs during planning.

The argument types are `'boolean`, `'integer` (signed 32-bit) and
`'string` (up to 256 printable characters). Omit the type for a
zero-argument handler. Its wire argument is `null`. Register inside
`define-extension!` to tie a handler to the extension's lifetime.
Re-registration or unloading invalidates outstanding proposals.

Names, descriptions and argument types go to the provider. Keep private
data out of descriptions. Validate arguments for your action, especially
paths and ranges. Treat strings as data. Handlers have the privileges
of interactive Scheme commands. Agent undo covers only built-in settings
and window actions.

### Confirming source text

`M-x agent-ask` prompts in the minibuffer and attaches the active
selection or the accessible buffer, including unsaved edits. The prompt
names the source and model. To send on `RET` without typing `yes`, put
these forms in `init.scm` after `(editor-defaults!)`, or in the
`custom.scm` loaded by that profile. Reload with `C-c , R`.

```scheme
(import (cf extensions))
(set-default! 'agent-confirm-send #f)
```

| Value | When Rev asks before sending text |
| --- | --- |
| `#t` (default) | Every nonempty attachment |
| `'buffer` | When there is no active selection, including a narrowed buffer |
| `#f` | Never. Pressing `RET` submits the question and text together |

For a temporary exception, evaluate `(set-local! 'agent-confirm-send #f)`
with `M-:` in the source. Rev reads this setting in the source buffer
for direct questions, chat messages and message drafts. With `#f`, take
care to exclude credentials and other private text. For a state-only
message, use `M-x agent`, choose Ask, toggle `t` to “State only” and
press `RET`. The toggle does not change the direct `agent-ask` command.
This preference leaves proposal review, Scheme execution confirmation
and the separate region editing workflow unchanged.

### Codex connections

`M-x codex` uses the Codex app-server protocol and its own account,
provider and model configuration. The registrations above are independent.
The default `(editor-codex-connection! 'auto)` checks the standard local
Unix socket and can start a private server if the socket is unavailable.
Use `'shared` to require that socket, or `'private` to skip detection.
A custom `editor-codex-server!` command always takes precedence and
must speak JSON Lines on stdio. A connected server's policy rejection
never triggers a fallback or resubmission.

## Region proposal adapters

[Codex and region proposals](DAILY.md#codex-and-region-proposals) are
independent. Existing profiles need no changes. To migrate an Elisp
`global-set-key` or a custom program path, use the following forms in
`init.scm` after `(editor-defaults!)`. Choose free keys. The last form is
only needed when the desktop cannot find the regular Codex executable.

```scheme
(import (cf hooks) (cf extensions))
(global-set-key! "C-c J" 'codex-other-window)
(minor-mode-set-key! 'agent-mode "C-c j" 'agent-plan-region)
;; (editor-codex-server! "/path/to/codex" "app-server" "--stdio")
```

`M-x codex-mode` changes the major mode only. Use `M-x codex` to start
the client. The program must speak the app-server protocol on standard
input and output. A launcher script may also need its runtime on PATH.

For a local experiment with no account or model, add these two adapters
to the profile and reload with `C-c , R`. Try a lowercase selection.
Ask for a plan with `C-c C-p`, then request the proposal with `C-c C-c`.
After confirmation, the first program drafts an instruction. The second
uppercases the selection when the plan contains `uppercase`.

```scheme
(editor-agent-tool! 'plan "python3" "-I" "-c"
  "import json, sys
x = json.load(sys.stdin)
print(json.dumps(dict(plan='uppercase ' + x['instruction'])))")
(editor-agent-tool! 'execute "python3" "-I" "-c"
  "import json, sys
x = json.load(sys.stdin)
s = x['context']['text']
print(json.dumps(dict(replacement=s.upper() if 'uppercase' in x['plan'] else s)))")
```

Each registration takes a program and literal arguments. Replace either
program independently, or omit the planner and write the plan yourself.
Each invocation reads one UTF-8 JSON object on stdin through EOF and
writes one UTF-8 JSON object to stdout. Keep diagnostics off stdout.

| Stage | Request | Only accepted response |
| --- | --- | --- |
| `plan` | `{"stage":"plan","instruction":"shorten","context":…}` | `{"plan":"Keep the first sentence."}` |
| `execute` | `{"stage":"execute","plan":"Keep the first sentence.","context":…}` | `{"replacement":"Hello."}` |

For example, `context` can be
`{"mode":"text","point":9,"modified":false,"text":"Hello. Hi"}`.
Point counts Unicode scalars from the start of the selection. Both stages
use the same snapshot. The draft and response strings are limited to
65536 characters, stdout to 512 KiB and each invocation to 120 seconds.
An empty replacement proposes deletion. A new plan in the same source
or switching off `agent-mode` revokes a pending plan. Changes to the
source, its on-disk version or a pending draft invalidate results.

**Trust the executable before configuring it.** It runs in the buffer
directory with the user's process permissions and inherited environment.
The protocol limits what Rev sends and accepts. It cannot confine the
program's own file access or network traffic. Keep credentials out of
the draft, output and command line. The editor supplies the target
identity and offsets, rejects extra response fields and never evaluates
returned code. Applying an already opened review is a separate user action.

## Typed model API

New extensions should prefer the typed records exported from `(cf extensions)`
(backed by `(cf model)`): `document`, `selection`, immutable `view`, and
`transaction`. Use `define-editor-command` to receive a snapshot `v` and an
uncommitted transaction `tx` (automatically protected by the engine budget and
`define-extension!` scope cleanup):

~~~scheme
(define-editor-command (wrap-brackets v tx) "Wrap selection in []"
  (let ((sel (view-selection v)))
    (when (selection-empty? sel) (error 'wrap "Select text first"))
    (let ((a (selection-start sel)) (b (selection-end sel)))
      (transaction-insert! tx b "]")
      (transaction-insert! tx a "[")
      (transaction-select! tx (+ b 2))
      (transaction-commit! tx)
      "Wrapped")))
~~~

| Legacy `ctx` dispatch | Typed API |
| --- | --- |
| `(ctx 'view 'read a b)` | `(view-read v a b)` |
| `(ctx 'view 'visible)` | `(view-string v)` |
| `(ctx 'view 'size)` | `(view-size v)` |
| `(ctx 'view 'line-at p)` | `(view-line-at v p)` |
| `(ctx 'view 'line-range n)` | `(view-line-range v n)` |
| `(ctx 'selection)` | `(view-selection v)` / `(current-selection)` |
| `(ctx 'apply ...)` | `(transaction-replace! tx a b s)` + `(transaction-commit! tx)` |

Views retain the original visible text, line coordinates, selection and
revision even if the command edits the buffer, widens it or closes it.
The text shares storage with the document until it changes. Keep only
views you need, since retaining old views keeps their text alive. Query
a new `(current-view)` to see edits made after taking the snapshot.

`transaction-commit!` checks the originating command, buffer, `stamp` and
`scope`. Non-overlapping replacements use the original coordinates and
one undo step. A view saved for later reading grants no write access to
a later command, even after undo. For a `run-process!` callback, compare
the saved view with a fresh one and start a new transaction on the fresh
view. The callback already checks document identity, revision, restriction
and selection before invocation.

An insertion at the start or end of a replacement goes before or after
the new text, respectively. You may register these edits in any order.
Two inserts at one offset are ambiguous, so concatenate them first.
An insert strictly inside a replacement is also an error. Inspecting
`(transaction-edits tx)` returns a separate list of vectors. Use the
edit procedures to build the plan. After submitting it, check
`(transaction-committed? tx)` for success. A failed submission uses up
the command's single edit attempt.

## Advising an interactive Scheme command

Register the target first with `define-interactive`, `editor-command!` or
an autoload entry. The example wraps a command from another package
without changing its key map. Use `C-h f` to see the active advice and
its owner.

```scheme
(define-interactive (stamp ctx) "Stamp the selection" (insert! "OK"))
(define-extension! 'review-format
  (lambda ()
    (advice-add! 'stamp 'around 'brackets
      (lambda (next ctx)
        (insert! "[")
        (let ((answer (next))) (insert! "]") answer)))))
(advice-list 'stamp)                   ; ((brackets around review-format))
(advice-member? 'stamp 'brackets)      ; #t
```

Translate Elisp `:before` and `:after` to `'before` and `'after` with
a one-argument `(lambda (ctx) ...)`. Both preserve the wrapped result.
`'after` runs on successful return. Translate `:around` to `'around`
with `(lambda (next ctx) ...)`. Call `(next)` once to continue with the
same context and prefix, or omit it to replace the inner action. The
continuation expires on return. A failed inner action cancels its queued
edits even if an outer wrapper catches the exception.

The newest registration is outermost. Reusing an identifier replaces
its entry. `(advice-remove! 'stamp 'brackets)` removes it, while
`(unload-extension! 'review-format)` releases all resources of that owner.
Advice follows the command name across redefinition and lazy loading.
The chain is selected once per invocation. Pending `insert!` calls share
one undo step and the command's evaluation budget. Explicit low-level
commits, external writes and asynchronous results have their own lifetime.
For the native edit pipeline use `command-hook!` with a command-name guard.
General Scheme procedures and built-in session actions have no advice API.

## Scoped extensions and unloading

Wrap commands, minor modes, keys, hooks, faces, overlays and Workbench
actions in `define-extension!` so they share one lifecycle scope. Reloading
with the same name unloads the previous version inside the same transaction.
If the new body raises, the previous working extension stays active.

~~~scheme
(define-extension! 'my-review
  (lambda ()
    (define-interactive (review-stamp ctx) "Insert marker" (insert! "[R]"))
    (define-minor-mode! 'my-review-mode "Toggle review" #f)
    (minor-mode-set-key! 'my-review-mode "C-c j" 'review-stamp)
    (define-face! 'my-review-face 'warning 'underline)
    (on-unload! (lambda () (void)))))
~~~

Use `loaded-extensions`, `unload-extension!`, `M-x list-extensions` or
`M-x unload-extension` to inspect and cleanly remove scoped extensions.
`on-unload!` registers a zero-argument cleanup thunk. Thunks run in reverse
registration order after the enclosing unload, reload or profile replacement
succeeds. Failed reloads leave the old handlers and jobs live. Cleanup errors
go to stderr. Keep cleanup for external resources such as open ports.

Commands, mode hooks and asynchronous callbacks retain the scope that
created them. Removing the scope drops its local keys, settings, snippets,
overlays and page renderers and cancels its pending jobs. For keys and
settings shared by multiple extensions the next live binding becomes visible.
A later manual assignment survives unloading.

Two extensions can use the same process session name in the same
buffer. Each owns its own worker. A successful reload retires the old
worker and its pending replies on the next poll. If loading fails,
the previous version can still receive its replies. Profiles need no
changes. If two commands in `init.scm` should share a worker, register
them in the same `define-extension!` body.

## Local Scheme packages

Use `M-x check-health` from the file you are working on. Press `l` to
manage packages. In `*Packages*`, press `h` to check the environment
again or `g` to refresh the list. The report checks registered sources,
exact dependency versions and bundled files without evaluating them.
It lists executable locations for the current mode and project. A
configured remote server is shown without connecting to it.

Your existing profile needs no changes. A missing Scheme source can be
restored at the path named in `register-package!`. If a package is
present but a command such as `magit-status` is absent, check whether
the optional command groups in `init.scm` are enabled. For a missing
formatter or server, see [tool configuration](DAILY.md#tool-configuration).

Try `M-x list-packages` and press Return on **review**, **todo-notes**,
**imenu-list** or [**nxml-tools**](DAILY.md#xml-elements) to load a package
for this session. You can also use `M-x load-bundled-package`. Both
commands use the editor's resources.
No download or manual copying is needed. A package with a name or
command already in use is omitted from the bundled choices.

To keep the commands available after restart, put these registrations
after `(editor-defaults!)` in `init.scm` and reload with `C-c , R`.

~~~scheme
(import (cf extensions))
(register-bundled-package! 'review)
(register-bundled-package! 'todo-notes)
(global-set-key! "C-c U" 'review-unsaved)
~~~

`C-c U` loads the review command on first use. `M-x todo-notes-mode`
enables `C-c j` locally. It scans the accessible text with local `awk`
when available, otherwise with the editor's built-in regexp engine.
It marks the first 300 lines containing `TODO:` or `FIXME:` and opens
`*Code Notes*`. Press Return or `v` to visit a hit. In the buffer,
`C-c M-n` and `C-c M-p` visit the next or preceding intact tag from
that scan. They use the `todo-notes-tag` character property on the
first tag per matching line, so editing before a note moves its target.
Run `C-c j` again to discover new tags or refresh the results page.
Neither example is enabled by default. Existing personal copies and
`register-package!` declarations keep working. To follow bundled updates,
replace earlier declarations or direct loads of these files with the
registrations above. Keep using `register-package!` for modified copies.

| Elisp configuration | Scheme in this fork |
| --- | --- |
| `use-package :commands` | List command symbols in the last argument of `register-package!`. The source must define all of them. |
| `:bind` | Bind an autoloaded name with `global-set-key!` or `mode-set-key!`. |
| `:after` | Declare exact dependencies in the fourth argument, e.g. `'((review "1"))`. These load before the dependent package. |
| `:demand t` | Call `(load-package! 'review)` after registering dependencies. |
| `:hook` | Register a `mode-hook!` in the package. Load it before opening the files that need the hook. |

The profile is the offline manifest. Each registered UTF-8 file runs as a
fresh Scheme body, with `(chezscheme)` and `(cf extensions)` already imported.
Put imports and private definitions first. Then register commands, modes
and hooks. For example, a package exporting `insert-label` can contain

~~~scheme
(define (label) "Reviewed")
(define-interactive (insert-label ctx) "Insert the review label"
  (insert! (label)))
~~~

The loader supplies the named scope. To convert a file previously loaded
with `load`, move any late `define` forms above the first registration and
remove the surrounding `define-extension!` call, if any. Reload the package
to change its private definitions. Dependencies expose editor registrations
while lexical bindings stay in the package. Versions are exact strings supplied by
the profile. Keep the source files and manifest together in version control
to reproduce a setup. The loader does no directory scanning, downloading
or source verification. Packages have the editor's filesystem permissions.

`M-x list-packages` shows each package's version, load state, dependencies,
autoload commands and source path. Move with `n` and `p`, load with Return
or `l`, reload with `r` and unload with `u`. Use `g` to refresh and `q` to
return. You can also run `load-package`, `reload-package` or `unload-package`
from `M-x`, or call the Scheme versions with a trailing `!` and a package
symbol. Inspect `(registered-packages)` and `(loaded-packages)` in the evaluator.

If a checkout is missing, the rest of the profile can still load.
The package page flags blocked entries and explains which source,
dependency or version to fix. Restore the files or correct the profile,
then refresh with `g` or reload the profile as appropriate.
`(package-problems)` returns an association list of package names and
diagnostic strings without evaluating any package. It checks file presence
and dependency declarations. A reload also reads the pending sources
before evaluating any of them. A loaded package stays usable if its
source disappears.

Only the declaring package can define its autoload commands. A command
already in use cannot be reserved. Missing or mismatched dependencies,
cycles and failed definitions roll back the registry changes from that
load. A failed reload keeps the last working version. Unload dependents
first. Unloading restores the original autoload commands. External effects
of package code cannot be undone.

## Completion sources

Use `define-completion-source!` for a mode's
`completion-at-point-functions`. This example replaces `@du` with a date
tag, even after an emoji. Try `C-c l TAB` or `C-u C-c l TAB` for preview.

~~~scheme
(import (cf extensions))
(define-completion-source! 'org 'dates
  (lambda (v)
    (let ((p (selection-point (view-selection v))))
      (and (>= p 3) (string=? (view-read v (- p 3) p) "@du")
           (list (completion-candidate (- p 3) p "@due-date"
                                       "Date" "calendar" "Insert deadline tag"))))))
~~~

Return `#f`, an empty list, or a list of candidates. The first three
arguments are start, end and replacement. Optional arguments are the
label (defaults to the replacement), detail and documentation. The
half-open range uses scalar positions in the visible snapshot. It must
include point or end there, on the same line. Use a separate single-line
label for multiline text. Replacement, label, detail and documentation
are limited to 8192, 1024, 160 and 1024 characters respectively.

Only explicit combined completion consults these synchronous providers.
They share a snapshot, one evaluation budget and a limit of 20,000
candidates. Keep queries local and fast. Use the supplied view for reads.
Editor edits are disabled during collection. Errors cancel the request.
Ordinary identical replacements prefer the server, then package sources
in most recently registered order, then buffer words. Inspect
`(completion-source-names 'org)`. Pass `#f` in place of the procedure to
remove a source. Unloading a package restores any source it shadowed.

## Completion snippets

Register a mode, trigger, template and picker description in the profile
or in a local package. Type `pai` in a C buffer and press `C-c l TAB`.

~~~scheme
(define-snippet! 'c "pair" "pair(${1:left}, ${2|right,other|}, $1)$0;"
                 "Create a pair with a repeated field")
~~~

Numbered fields are prompted in numeric order. Return accepts a default.
Repeated numbers reuse the answer. `$0` sets the final point. Escape a
literal dollar as `\\$` in a Scheme string. `C-g` cancels before insertion
and one undo reverses the expansion. The same data-only syntax works for
server snippets. Templates allow up to 32 fields, 8,192 input characters
and 65,536 expanded characters. Nested fields, variable evaluation, shell
substitution and regular-expression transforms are unsupported.

## Porting a personal setup

Import `(cf extensions)` in your trusted `init.scm` and put the overrides
after `(editor-defaults!)`. Reload with `C-c , R`.

```scheme
(import (cf extensions))
;; Optional. Leave Option available for native macOS symbols.
(set-default! 'ns-option-modifier 'none)
(mode-hook! 'cpp
  (lambda (path) (set-local! 'electric-pair-mode #f)))
(mode-hook! 'org
  (lambda (path) (set-local! 'display-line-numbers 'relative)))
```

By default both Option keys supply Meta. To use only right Option for
native symbols, set `(set-default! 'ns-right-option-modifier 'none)`.
To use only right Option for Meta, set `ns-option-modifier` to `'none`
and `ns-right-option-modifier` to `'meta`. Its default `'inherit` follows
`ns-option-modifier`. With Meta disabled, use ⌘⇧P for commands. Explicit Scheme
key bindings take priority. In keyboard tests and macros that expect a
selected search result, replace `C-s text RET` with `C-s text C-j`.
To repeat a search in a macro, use `C-s C-s RET`. The old `C-s RET`
sequence now reads a complete search string in the minibuffer.
Interactive narrowing preserves the selection. Add `C-g` after `C-x n n`
when a macro should insert at point instead of replacing the region.
To override Org's handling of Return, use
`(mode-set-key! 'org "RET" 'newline-indent)` for ordinary newlines.
For changes to subtree and table command names, see [Org](ORG.md).

| Older Elisp idiom | Chez equivalent in this fork |
| --- | --- |
| defun with interactive | define-interactive and ctx queries |
| commandp / call-interactively | `(commandp 'forward-char)` / `(call-interactively 'forward-char -2)` |
| project-current / project-root | `(project-current)` returns a root path or `#f`, `(project-root)` uses the current project |
| xref-find-references-and-replace | `(call-interactively 'xref-find-references-and-replace)` for indexed names in local sources |
| compilation-error-screen-columns | `(set-default! 'compilation-column-unit 'display)` for terminal cells, `'scalar` for characters, `'utf-8` or `'utf-16` for encoded units |
| org-capture-templates | `(set-default! 'org-capture-templates ...)` with [Scheme templates](WORKBENCH.md) |
| global-set-key / local-set-key | global-set-key! / local-set-key! |
| define-key on a mode map | mode-set-key! or minor-mode-set-key! |
| setq-default / setq-local | set-default! / set-local! |
| add-hook for a major mode | mode-hook! with a path argument |
| define-minor-mode | define-minor-mode! with a boolean default and scoped map |
| special-mode report with buttons | show-page! with a renderer and page-link |
| make-overlay and a face | overlay-put! and define-face! |
| start-process with a sentinel | run-process! and a completion procedure |
| GUD source debugging setup | [editor-debug-adapter! per major mode](DAILY.md#debugging-a-local-executable) |
| eval-expression / load-file | M-: / C-c z L with trusted Scheme |
| Multi-file patch review | `M-x review-proposal-file` (JSON) or `(review-proposal! title file-specs)` opens `*Proposal*` (`SPC`/`t` toggle hunk, `a` select independent changes, `u` clear, `n`/`p` move, `g` [refresh shared proposals](DAILY.md#local-clients), `C-c C-c` apply with one undo step, `q` cancel) |

Existing profiles need no changes. For JSON or RPC proposals with
`base_text`, press `g` to refresh or `A` (`proposal-add-file`) to merge
another batch into the current review. `TAB` (`proposal-next-pending`)
and `S-TAB` (`proposal-previous-pending`) cycle through pending ranges.
Use `k` (`proposal-keep-current`) to keep your text and advance.
Scheme `review-proposal!` and formatter previews still require the
original revision. To add a personal shortcut in `init.scm`, import
`(cf extensions)` and use `(global-set-key! "C-c J" 'proposal-next-pending)`
if that key is free. Substitute `proposal-refresh` or `proposal-add-file`
to bind either of those commands instead.

`M-x` lists registered interactive commands, including those added
with `define-interactive`. Use `M-X` to narrow the list to a buffer's
mode and local bindings. A Scheme command can delegate once per
evaluation. The selected command runs after successful evaluation, so
keep the call separate from `insert!` and `run-process!`. The numeric
prefix defaults to `(current-prefix-argument)`.

There is no Elisp runtime or package ABI. This interface covers commands,
scoped settings, modes, hooks and navigable pages. It has no general
equivalent of sticky text properties, arbitrary function advice, recursive
editing or an Elisp debugger. Existing .el files remain editable as text.

## Local performance record

For longer trials use a daily Release build and a new output file.
Python's optional psutil module enables process RSS and idle CPU samples.

```sh
python3 test/core/interaction-bench.py --embedded out/daily/revemacs out/daily/share/chez-emacs \
  --output typing.jsonl --idle 1
python3 test/core/interaction-bench.py --summarize typing.jsonl
python3 test/core/interaction-bench.py --embedded out/daily/revemacs out/daily/share/chez-emacs \
  --output paced.jsonl --case cpp-diagnostics --duration 1800 --rate 4 --rounds 1 --idle 2 \
  --checkpoints paced-progress
```

Five rounds reverse the workload order on alternate passes. Each fresh
process opens synthetic files at 140 columns by 30 rows. Launch time
ends at the first cursor-show response. After six warmup pairs the driver
times 200 insert/backspace pairs, waiting for the expected logical column
and cursor-show marker on each key. It checks the saved bytes at the end.
Times include PTY transport and host scheduling. The log contains raw
nanoseconds, counts of unrelated frames and RSS samples every 100 pairs.
The peak is the largest sample. Only the editor process is sampled.

For timed runs, `--checkpoints` takes a new directory. Each block of
1,000 completed pairs is recorded separately with cumulative elapsed
time and extra frame count. These progress records lack the final saved
file check. `--summarize` rejects them, including after an interruption.

The synthetic language server returns 32 diagnostics on each document
sync. The driver verifies the first list. A burst can end before the
next sync, so check `diagnostic_batches` and use paced trials for ongoing
responses. This measures the terminal path up to a response, without
measuring screen presentation or a real compiler's analysis time.

Release preset on Apple Silicon, December 21, 2026. Run
EMACS_CHEZ_TTY_BENCH=1 ctest --preset daily -V -R '^core.emacs$'.
Input timing measures a PTY write through the cursor-show escape sequence
after ten warmups. Each row has 100 samples in milliseconds. Timings
exclude physical display latency and Cocoa rendering.

| Input workload | p50 | p95 |
| --- | ---: | ---: |
| 24 documents | 0.033 | 0.041 |
| 1,000,000 characters, single pane | 0.040 | 0.055 |
| 1,000,000 characters, split | 0.053 | 0.061 |
| 1,000,000 characters, narrowed | 0.041 | 0.055 |
| Scheme syntax, 1,536 forms | 2.539 | 3.553 |
| Three panes with syntax | 2.577 | 3.533 |

Warm filtering over 4,096 filenames took 1.27 ms median and 1.41 ms p95
over 20 samples. Four-term filtering over 20,000 lines took 4.06 ms median
and 4.25 ms p95. These figures describe one machine.

## Rev Emacs version queries

Import `(cf version)` in a profile, or use the same queries from
`(cf extensions)` and M-:. Existing Scheme profiles need no changes.
Replace Elisp checks of emacs-major-version or version<= with a check
against Rev's own version. Replace featurep with a capability query
when testing for a compiled interface.

~~~scheme
(import (cf version))
(require-rev-api! 1)
(rev-version)
(rev-version-at-least? "0.1.0")
(rev-build-revision)
(rev-api-version)
(rev-platform)
(rev-feature? 'metal)
~~~

Development builds sort before alpha, beta, rc and the corresponding stable
release. The minimum uses three numeric components and optionally a numbered
prerelease. Build metadata is ignored. The interface symbols tty, cocoa,
metal, win32 and gtk describe this executable, regardless of the active frame.
