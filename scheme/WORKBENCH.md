# Workbench in Scheme

Use [init.scm](init.scm) as the starting point for a trusted personal profile
at `$XDG_CONFIG_HOME/revemacs/init.scm` or `~/.config/revemacs/init.scm`. Keep any
existing profile and merge the changes you want. The editor skips `init.el`
and `user-lisp/workbench`. The command implementations live in [cf/](cf/).
Use `C-c W` for the dashboard, `M-x` to find a command, `C-c , R` to
reload the profile and `-Q` at startup to load the bundled profile.

Change appearance directly on the dashboard with `M-x load-theme` or
`C-c ; T` for the paired variant. View, window, help and selected project
and package commands also work here. `M-x scratch-mode` opens a live
[Scheme scratch buffer](DAILY.md). Major mode changes and `M-x evil-local-mode`
target the document that opened Workbench. `M-x evil-mode` and
`M-x evil-mixed-mode` toggle the session default for editable documents.
[Mixed mode](EVIL.md#enabling-evil) keeps Emacs shortcuts in Insert. The dashboard remains
read-only. No profile change is needed.

Press `j` or run [M-x agent](DAILY.md#ask-about-the-running-editor) to
resume the project's last role. Use `M-x agent-ask` to type a question
directly in the minibuffer. Ask, Plan, Agent, plain model chat
and Codex use the buffer that opened the dashboard. If it was closed,
Rev opens a new buffer. The dashboard's recent files and project list
stay local. Press `v` in the chat to preview the source. The default
[confirmation policy](EXTENSIONS.md#confirming-source-text) asks before sharing text.

From Workbench, press `l` to open the [editable lesson](EXTENSIONS.md#learn-scheme)
or `i` for `edit-user-init-file`. This opens the active personal
`init.scm`, its `init.ss` fallback or an explicit external
`--scheme-init` profile. With no profile, confirm creation of a missing
configuration directory. Rev fills the buffer from the installed
defaults and waits for `C-x C-s` before creating the file. Use
`C-c z p` to try edits first. Keep any existing `custom.scm` load in
your profile if you already use one.

## Editing tutorial

Press `C-h t`, `F1 t` or `C-c W h` to practice in a temporary buffer.
You can also run `M-x help-with-tutorial`. Plan a trip in eight
exercises covering motion, typing, undo, cutting, copying, search,
named commands and split windows. Each check looks at the resulting
text or cursor position. Use any bindings you like.

Press `C-h T` (capital T) for the other language. This opens the Chinese
tutorial in an English session or the English tutorial in a Chinese
session. It leaves your language setting and the first lesson intact.
In a document buffer, `C-u C-h t` also opens the other language.

| Key | Action |
| --- | --- |
| `C-c C-c` | Check your answer and advance, or get a hint |
| `C-c C-r` | Start the current exercise over |
| `C-c C-p` / `C-c C-n` | Revisit the previous exercise or skip ahead |
| `C-c C-k` | Discard the practice buffer and return |

Changing exercises replaces the practice text and clears its undo
history. Switch to another buffer and use `C-h t` to resume in the
same session. Existing profiles need no changes. If you used an Elisp
binding for `help-with-tutorial`, import `(cf extensions)` in `init.scm`
and use, for example, `(global-set-key! "C-c H" 'help-with-tutorial)`
on a free key. Workbench `l` still opens the separate Scheme lesson.

## Language

The desktop Workbench and both tutorials default to English on every
system. To use Simplified Chinese, add these lines to your personal
`init.scm` after `(editor-defaults!)`, save and press `C-c , R`.

~~~scheme
(import (cf extensions))
(set-default! 'ui-language 'zh-CN)
~~~

Set the value to `'en` or remove the setting to restore English. Each
language has its own editable lesson buffer. Your command names, keys
and custom action labels stay as written. Existing profiles need no
changes. The [browser](WEB.md) remembers its own choice.

Use `M-x list-packages` and press Return on [review](review.scm) to add
an Unsaved button and a navigable buffer list. Load
[imenu-list](imenu-list.scm) to browse definitions and headings with
a source preview in a neighboring pane. Load [nxml-tools](nxml-tools.scm)
to [edit XML elements](DAILY.md#xml-elements) in one undo step. The
[extension guide](EXTENSIONS.md#local-scheme-packages)
covers local maps, live evaluation and Help.

## Moving a personal configuration

This fork can edit `.el` files as text. It uses Chez Scheme for local
packages and autoloads. It has no Elisp evaluator or ERT runner.
`early-init.el`, `init.el` and `custom.el`
are outside its startup path. The archived host is available at
`ebf0fa2e4ea`. Leave its configuration intact when using both editors.
The new profile can run with an empty `user-lisp` directory.

The executable looks for `init.scm` first. An old `init.ss` is a fallback
only when `init.scm` is absent. Rename it to migrate. Keep personal settings
outside the application and put reusable commands in `scheme/cf/*.scm`.
The editor supplies the `.scm` library search rule for profiles. For
a plain Chez process, use the [script setup](DAILY.md#personal-startup-and-migration).
Rebuild after changing a library. Reload after changing the profile.

Use this map to migrate individual workflows. The command names and
keys below refer to this fork. Package-specific Elisp APIs and private
variables need new Scheme code.

| Earlier configuration | Integrated workflow |
| --- | --- |
| `dired-sidebar` | `C-c ; B` toggles a project tree. Pick an entry with `C-c ; j`. |
| `magit` | `C-x g` opens status. `C-x M-g` filters Git actions. |
| `projectile` | `C-c p f` finds a file, `C-c p b` switches buffers, and `C-c p p` switches projects. |
| `startup-support`, `workbench-core`, `workbench` | `(cf profile)` installs editing and language defaults. `C-c W` opens Workbench. `/` searches the combined list. `q` returns to the document. |
| `editor-ui`, `focus-mode`, `themes/lacold-*` | `C-; t` chooses a theme, `C-; T` switches between paired variants, `C-; f` focuses text. Browse Lacold, GitHub, Xcode, Catppuccin, Gruvbox, Nord, Dracula, Monokai, Solarized and system appearance. |
| `macos-keys`, `editor-tools` | [Movement and selection](KEYS.md), `C-c d` duplicate, undo/redo, contextual help and kill history share the Scheme command table. AppKit handles native input and pasteboard operations. |
| `completion-stack`, `navigation-tools` | `M-s l` lines, `M-s r` project search, `M-g i` symbols, `M-g g` go to line, `M-g e` diagnostics. `C-.` lists context actions. `C-h B` searches bindings. |
| `file-actions`, `file-tools` | [Find file](DAILY.md#opening-files-and-directories) completes paths. `C-x d` chooses a directory. `C-x C-j` locates the current file in [Dired](#files-and-git). `C-; b` toggles the sidebar. |
| `window-layout`, `project-tools` | `C-c w` window prefix, `C-x t p` new tab, `C-c w p` switch open projects. `C-x p f/g/G/c/t/l/s` selects files, searches, builds, tests, checks and opens the terminal. `C-c e` and `C-c E` share the project terminal in the editor. |
| `language-support`, `buffer-format` | [Mode rules](cf/development.scm), indentation, completion, project commands, explicit language server connections and optional format-on-save. |
| `org-support`, `org-checkbox-click`, `org-monthly-archive` | Capture, agenda, outline edits, checkbox and progress updates, mouse toggling in AppKit and monthly archiving. |
| `workbench-github`, `workbench-freshrss`, `gnus-ui` | Explicit [GitHub and FreshRSS reads](#github-and-freshrss) and [local mail](#local-mail). No account setup or background synchronization. |

The old vendored packages are unnecessary on this path. Git, `gh`,
formatters, language servers and the optional feed helper remain separate
programs for the operations that use them. Gnus network transports, TRAMP,
Racket XP annotations and full external package
interfaces remain outside these workflows. The former ERT files still
belong to the old host. Run `core.profile`, `core.motion`, `core.palette`,
`core.actions` and `core.coding` for the integrated behavior.

### Startup and history

The bundled profile (`-Q`) starts in scratch with no arguments. For
Workbench on a clean launch, keep the `C-c W` binding in
`(workbench-commands)` and include `'start-workbench` in `editor-options!`
as below.
Explicit files open directly. A single local directory opens Dired.
A recovered edit or startup warning keeps the document visible.

`workbench-open-workbench` now opens a [read-only page](KEYS.md#navigation-pages).
Use `workbench-search` for the earlier combined picker. Rebind personal
shortcuts that should go straight to search. `workbench-find-file` uses
the same minibuffer as `C-x C-f`. The Scheme commands `dired` and
`dired-jump` share the directory page.

In a terminal, Workbench adjusts the margins, section spacing and
number of columns to the focused pane. Resizing keeps the current
shortcut selected. Tall panes put a blank line between action rows
when the history still fits. Short panes give priority to the actions.
The desktop layout, shortcuts and existing `init.scm` settings are
unchanged.

With `start-workbench` enabled, Workbench and recent-file lookups
supplement this editor's history with `recentf` and `projects.eld` from
`$XDG_CONFIG_HOME/revemacs/` or `~/.config/revemacs/`. Workbench shows project
roots from open and recent files first. The [history reader](cf/workbench-history.scm)
recognizes literal strings in the generated `recentf-list` assignment
and single-path project records. It skips missing, remote and unsafe
entries, reads at most 256 KiB per file and checks up to 256 entries
for eight usable paths per list. It neither evaluates nor updates these
files. `recentf-clear` affects only the [private list](DAILY.md#recent-file-privacy).
Omit `start-workbench` to skip both older lists and keep manual access
to Workbench. `(recent-files! 0)` or `CHEZ_EDITOR_STATE=off` disables
both sources of recent files.

### Personal settings

Add preferences after `(editor-defaults!)` and before `profile-serve`.
Add `(cf palette)` and `(cf files)` to the imports for this example.
The optional local file is trusted Scheme, reloaded in the profile's
fresh top-level environment. Keep it out of version control.

```scheme
(define config-dir (path-parent (absolute-path (car (command-line)))))
(define workbench-theme 'lacold-rainbow-light)
(let ((local (path-build config-dir "custom.scm")))
  (when (file-exists? local) (load local)))
(editor-theme! workbench-theme (path-build config-dir "theme.local"))
(focus-unit! 'sentence)  ; also 'paragraph or 'line
(editor-options! 'keep-selection 'start-workbench 'executable-scripts)
(when (and (file-regular? "/usr/bin/pbcopy") (file-regular? "/usr/bin/pbpaste"))
  (terminal-clipboard! "/usr/bin/pbcopy" "/usr/bin/pbpaste"))
```

To use adaptive Rainbow with Evil motions, Emacs Insert bindings
and ordinary Emacs keys in Org, add these forms to `custom.scm`.
They assume the `init.scm` above loads it before `editor-theme!`.

```scheme
(import (only (cf extensions) set-default! mode-default!))
(set! workbench-theme 'lacold-rainbow-auto)
(set-default! 'evil-mode #t)
(set-default! 'evil-disable-insert-state-bindings #t)
(mode-default! 'org 'evil-initial-state 'emacs)
```

Reload with `C-c , R` and use `M-x reset-theme` to clear an older
saved override. See [adaptive themes](DAILY.md#display-and-input)
for platform support. Replace `lacold-rainbow-auto` with
`lacold-green-dark` for a fixed theme. A recognized `CONFIG_THEME` overrides `theme.local`,
which overrides this default. Omit the path from `editor-theme!` to keep
interactive theme changes in memory. A modified or unsafe preference
file is protected from replacement. `M-x preview-theme` changes the
live display without saving. `M-x reset-theme` restores the configured
default and lets future changes to it take effect. See [user palettes](EXTENSIONS.md#user-palettes).

Select options in one `editor-options!` call. `keep-selection` keeps the selection
after `M-w`. Clipboard programs run on explicit terminal copy, cut
or paste. `executable-scripts` requests owner-only execute permission
for a newly saved shebang script. Drafts and existing files keep their
normal permissions. To include pages and recent files in `C-x b`, replace
`(consult-commands)` in the package list with
`(bind-command (consult-commands) "consult-buffer" "C-x b")`.
Both pickers accept new buffer names. With the bundled `switch-to-buffer`,
typing a new name and pressing Return creates a draft. With `consult-buffer`,
Return accepts the first match, including Workbench, visited Dired
directories and recent files. Use `C-j` to take the name literally or
choose **Create buffer**. Neither picker writes a file until you save.
Use `C-x C-b` for a list of documents, or for `consult-buffer` when
viewing a page. The document list uses Ibuffer. `C-c w l` brings up
the shorter picker while editing. `C-x →` and `C-x ←` cycle through documents.

### Development tools

`C-c l s` connects to the configured language server, `C-c l r`
reconnects, and `C-c l f` formats explicitly. To customize suggestions
and enable automatic formatting in an existing trusted folder only,
add rules after `(editor-defaults!)`.

```scheme
(editor-project! "Package.swift" "swift build" "swift test")
(editor-file-mode! 'ruby (lambda (path) (equal? (path-last path) "Brewfile")) "#" 2)
(editor-format-on-save! 'python (path-build (getenv "HOME") "src/trusted-project"))
```

Save, Save As and Save All share the formatting rule. On Windows both
slash styles work. Use a project directory, never a drive root. Existing
rules now take effect on Windows, so check them before saving. Removing the rule
and reloading disables automatic formatting. A formatter failure keeps
the original text. A successful group can be undone together. Disk
writes are guarded per file. If a later file conflicts, earlier writes
remain on disk. Use Git or backups to recover previously saved content.

## Notes, tasks and navigation

Replace the inner `append` that registers the five packages in `init.scm`
with the following expression. Create `~/notes` first. To disable a
package, omit its call from the list. Set `workbench-enabled?` to `#f`
to skip all five groups. Reloading a malformed template
leaves the last working commands in place.

```scheme
(append
  (org-commands "archive.org" "~/notes/work.org"
    '(("Task" . "* TODO %?\nSCHEDULED: %t")
      ("Note" . "* %?\n%U")))
  (consult-commands #t "~/notes/work.org" "~/notes/projects.org")
  (workbench-commands "~/notes/work.org")
  (action-commands)
  (service-commands))
```

| Key | Action |
| --- | --- |
| `C-c n` | Open the configured notes file. |
| `C-c o` | Choose a template and enter a title from any buffer. |
| `C-c a a` / `C-c a t` | Show the [agenda](ORG.md#agenda) or active tasks. |
| `C-c a o` | Filter TODOs by file, title, tags or the planning line. |
| `C-c C-c` | Toggle the checkbox or task at point. |
| `C-c C-t` | Cycle TODO, DONE and no keyword on the enclosing heading. |
| `C-c $` / `C-c C-x $` | Archive at the Org location / group by year and month. |
| `M-s l` / `M-s L` | Filter lines in this buffer or all open buffers. Use `C-j` for line actions and `C-j e` to export all matches to Occur. |
| `M-g i` | Choose a definition or Org heading. |
| `M-s p` | Toggle context previews for lines, definitions and agenda entries. |

With the bundled profile, `C-c c` or `M-x org-capture` offers Task, Today,
Deadline, Event, Note, Journal and Link. Press the template letter and
type in a [narrowed capture buffer](ORG.md#capture-and-refile).
It opens below the original when there is room in a single pane.
`C-c C-c` finishes and `C-c C-k` aborts. Both return to your original
windows. Captures go to the current Org buffer or `~/inbox.org` from
other modes. `C-c o` keeps quick TODO entry. In a terminal `C-c c` with
a selection still copies it.
Use `C-c a c` or `M-x org-capture` to include selected text in a template.

Finishing an interactive capture saves a previously clean local file.
Use `C-x C-s` for earlier unsaved changes or a quick title.
The archive command writes the destination
on confirmation and leaves the source edit unsaved. A relative archive
path resolves beside the source file.

For legacy label/pattern pairs, `C-c o` accepts the title with RET or
`C-c C-c`. Regular `org-capture` now opens the expanded draft at `%?`.
Use a top-level heading and one `%?` for the entered title,
`%u` or `%U` for an inactive date or date and time,
`%t` or `%T` for an active date or date and time, and `%%` for a percent.
Elisp expressions and shell commands in the old templates need a Scheme
command of their own. The template expander never evaluates input.

For editable templates, use keyed Scheme lists in the third argument
to `org-commands` or set the variable in the profile. In this form
`%?` places point, including on a new line in `"* Title\n%?"`.
Without `%?`, editing now starts at the beginning of the captured
text. To keep typing after a fixed title, append `%?` to it in
`init.scm`. `%i` inserts the region, `%a` a file link, `%f` the
file name, `%F` its path and `%n` the login name. `%^{Title|Default}`
reads a field. Add more alternatives for a picker, for example
`%^{Project|Blue|Green}`. Reuse the first text answer with `%\1`
(`"%\\1"` inside a Scheme string). Use `%\*1` to count date and time
prompts too. References count from one and follow their prompts.
Suffix a prompt with `t` or `u`
to read a date and `T` or `U` for a date with a time. Use `%<%F %R>`
for an ISO date and local time. A two-element entry starts a group
whose members extend its key. You can omit group rows. For example,
`("wpt" "Ticket" entry current "* TODO %?")` creates both `w` and `wp`
prefixes. Use `C-c c w p t` to select it. Backspace returns one level
and `C-g` cancels. Each complete key must be unique and cannot also
serve as a prefix.

```scheme
(import (cf extensions))
(set-default! 'org-capture-templates
  '(("t" "Task" entry (file+headline "~/inbox.org" "Work")
     "* TODO %?\nDEADLINE: %^{Due}t")
    ("j" "Journal" entry (file+datetree "~/journal.org")
     "* %<%H:%M> %?\n%i")
    ("n" "Notes")
    ("ns" "Shopping" checkitem (file+olp "~/inbox.org" "Home" "Shopping") "%?")))
```

Types include `entry`, `plain`, `item`, `checkitem` and `table-line`.
Other targets include `default`, `current`, `(file "…")` and
`(file+olp+datetree "…" "Heading")`. Missing headings are created.
Use `here` for insertion at point, `(id "…")` for a verified heading
or `(clock)` for the one active clock in the open buffers. A prefix
on [Org capture](ORG.md) can override a target or visit it without
expanding the body.
Date trees accept `:tree-type` followed by a list drawn from
`(year quarter month week day)`. For example, `:tree-type (year week day)`
uses ISO weeks. The symbols `month` and `week` abbreviate `(year month)`
and `(year week day)`. The default is `(year month day)`. With
`:time-prompt #t`, enter the capture date and optional time first.
New dates are inserted in chronological order. A `:tree-type` procedure
receives a Chez date and returns a list of titles or `(title compare)`
pairs. For two titles compare returns a negative, zero or positive number
for earlier, equal or later, or `#f` to skip an unrelated sibling.

A target or template can be a zero-argument Scheme procedure. Return
a target specification or a template string respectively. The procedure in
`(file+function file procedure)` takes the immutable destination text
and returns a zero-based character position. A position on a heading
selects its subtree. `(file+regexp file pattern)` finds a line by regexp.
Use `:table-line-pos "II-1"` to insert before the second separator.

```scheme
(set-default! 'org-capture-templates
  (list (list "w" "Work log" 'entry
              (lambda () '(file+olp+datetree "~/work.org" "Work"))
              (lambda () "* %U %?") ':time-prompt #t ':tree-type 'week)))
```

Only trusted profile code can provide procedures. Capture fields from
files and selected text are plain data.

Use `org-default-notes-file` to override the default destination.
`:prepend #t`, `:empty-lines 1`, `:empty-lines-before 1` and
`:empty-lines-after 1` control placement and spacing.

Existing keyed templates now narrow to the captured text, save a clean
target and return you to the original windows. To keep the old full-file
view, manual save and final location, add these options to a template
in `init.scm`. Elisp's `t` becomes `#t`.

```scheme
(import (cf extensions))
(set-default! 'org-capture-split-window #f)
(set-default! 'org-capture-templates
  '(("t" "Task" entry default "* TODO %?"
     :unnarrowed #t :no-save #t :jump-to-captured #t)))
```

You can use these options independently. `:immediate-finish #t` finishes
after expanding the template and any prompts, skipping interactive editing.

The optional first boolean in `consult-commands` controls preview at
startup and reload. It defaults to `#f`. Filter with space-separated
terms in any order, exclude a term with `!` and select with Return.
Preview shows up to three lines on each side. Return visits the match.
Choose another line to visit it, `Back to results` to search again or
`C-g` to cancel without moving point.

The agenda scans visible text in open Org buffers, including unsaved
edits. It also reads existing configured UTF-8 files up to 2 MiB each,
with a combined limit of 4M characters. Missing files are skipped.
A disk result opens only on acceptance and a changed revision requires
a fresh search. Set the capture destination and its agenda entry to the
same file. A captured task in an unlisted file can disappear from the
agenda when you close that buffer.

On Workbench use `a` for the `org-agenda` dispatcher, `o` for open TODOs,
`A` for today, `w` for the next seven days, `c` for capture and `C` to
schedule a new task for today. See [Org](ORG.md)
for folding, repeaters, table editing, links and moving a subtree.

## Planning and outline editing

| Key | Action |
| --- | --- |
| `C-c A` | Review overdue items, today's deadlines and scheduled tasks due by today |
| `C-c a w` (`C-c C-a` outside Org) | Show the next seven days and jump to the source heading |
| `C-c C-s` / `C-c C-d` | Set the schedule / deadline |
| `C-c C-q` | Replace heading tags |
| `C-c C-x c` / `C-c C-x d` | Clone with time shift / insert a drawer |
| `C-c C-x M-w` / `C-c C-x C-w` / `C-c C-x C-y` | Copy, cut or paste a subtree or table rectangle |
| `C-c C-,` / `C-c C-x T` | Insert or wrap a block from a template |
| `C-c C-x 0` / `.` / `-` | Start stopwatch, insert elapsed time or add a timed list item |
| `C-c C-x ;` / `,` / `_` | Start a countdown, pause or continue, stop |
| `C-c /` / `C-c C-r` | Sparse tree / reveal context |
| `C-c C-x n` / `C-c C-x C` | Insert a sibling TODO / a child TODO |
| `C-c C-x u` / `C-c C-x j` | Move a subtree up / down among siblings |
| `C-c C-x l` / `C-c C-x r` | Promote / demote a subtree |

Dates accept `YYYY-MM-DD`, `today`, `+N` or `-N` days. A single `-`
clears the field. Keep time, repeater and reminder suffixes by editing
only the date. Tags accept `work:review` or space-separated names. A
single `-` clears them. Filter the full agenda with `overdue`, `today`,
`pending`, `upcoming` or `undated`. Days use the local calendar.
`C-c C-x l` promotes a subtree after the parent's remaining children.
`M-x org-promote-subtree` and `M-S-left` promote in place.
Demotion nests it under its previous sibling. Each command is one undo.

## Org source blocks

In an Org buffer, put point on or inside this block and press `C-c C-v e`.

```org
#+begin_src scheme
(define (square n) (* n n))
(map square '(1 2 3))
#+end_src
#+RESULTS:
: (1 4 9)
```

Confirm only trusted code. The interpreter runs as your user in a separate
process, with the local document's parent directory as its working directory.
It has access to your files and programs. Visiting, moving, saving and
rendering blocks never run them. `C-g` stops a pending task. Side effects
outside the editor cannot be undone.

### Executing and editing blocks

`C-c C-c` in a source block requests execution. `C-c '` opens the source
in its language mode where available. In the temporary buffer, `C-x C-s`
applies to the original **buffer**, `C-c '` applies and exits, and
`C-c C-k` discards changes made since the last application. Save the Org
document separately. A changed or closed source cannot be overwritten.

`C-c '` also handles inline source, example, comment and export blocks,
fixed-width text, named footnote references, LaTeX fragments and
environments. The sub-editor protects the outer delimiters and footnote
labels by leaving them in the parent. `org-edit-src-continue` returns to
a pending edit at point. An inline source edit collapses newlines on exit.

Source and example blocks use `org-edit-src-content-indentation` (default
2) in addition to the block's own indent when writing changes back.
Use the `-i` switch on a block or set
`(set-default! 'org-src-preserve-indentation #t)` to keep literal
indentation. Execution, editing and tangling share the same margin
handling. Escape and unescape code lines with `org-escape-code-in-region`
and `org-unescape-code-in-region`. `org-babel-examplify-region` quotes
short output with colons and wraps ten or more lines in an example
block. Change the threshold with `org-babel-min-lines-for-block-output`.

Use `scheme`, `chez`, `chezscheme`, `python`, `python3`, `sh`, `shell`,
`bash` or `ruby`. Python and Ruby now default to Org's value behavior.
For print-based examples specify `:results output`. In a non-session
Python block use `return`. Shell captures stdout. Chez displays
non-void results and explicit output by default. Use `:results output`
to suppress non-void values. A new results section has a blank line
before the marker. Existing adjacent sections keep their spacing.

```org
#+name: orders
| Item  | Units |
|-------+-------|
| Paper |     4 |
| Ink   |     2 |

#+name: total
#+begin_src python :var rows=orders price=3
return sum(row[1] for row in rows) * price
#+end_src

#+RESULTS: total
: 18
```

File and subtree `header-args` properties, language-specific variants,
`#+HEADER` lines and block arguments supply defaults in that order.
Variables accept numbers, quoted strings, JSON arrays and named
tables. `:colnames no` keeps the first row when followed by a rule.
`:noweb yes` expands named blocks and `:noweb-ref` groups without executing
them. `:noweb tangle` and `:noweb eval` select a single use.
`:eval never` and `:eval no` disable execution. `:dir` may name an
existing relative directory under the local document directory.

`C-c C-v` starts the following commands.

| Key | Action |
| --- | --- |
| `n`, `p`, `u` | Next block, previous block, current block header |
| `d` | Split a block at point or around a region. Outside a block, wrap the region or insert a new block. A prefix adds a heading. |
| `g`, `r` | Select a named block or a named result |
| `I`, `j`, `v` | Inspect headers, add an argument, preview expanded code |
| `h`, `c` | Find a Babel binding or check block parameters |
| `x` | Execute the following key in the block's language mode, then return |
| `a` | Display Org's SHA-1 digest for generic block text and normalized header arguments |
| `i`, `TAB` | Import the named source blocks in a local Org file |
| `e`, `s`, `b` | Execute the current block, subtree or buffer |
| `l` | Load code into a named session without inserting results |
| `C-z`, `z` | Switch to the session console, edit the code and show its console alongside |
| `k` | Remove this block's recognized results |
| `t`, `f` | Tangle this document or another local file |

In the source editor, `C-c @` followed by a Babel key applies the
current source to its parent and runs that command at the block.
Use `C-c '` to continue after inserting results. A manual change to
the parent still requires a fresh source editor.

The digest command handles literal variables and generic expansion.
Language-specific Elisp expanders can produce different digests. The
command never evaluates a block or changes the separate Rev cache.

All executable blocks in a batch require confirmation before the first
starts. Results install in one undo group once every block succeeds.
Named results can live elsewhere in the same document. Replace is the
default. Options include `append`, `prepend`, `silent`, `verbatim`, `table`,
`list`, `drawer`, `code` and `:wrap example`. Wrapped results require
replacement. TAB on the results header folds or reveals its contents.
For non-session code, `:cache yes` checks a Rev-specific digest of the
request, working directory and headers. A prefix forces a fresh run.
Changes to external input files do not invalidate that cache.

Inline source such as `src_python[:var x=7]{return 6*x}` uses the
same confirmation and interpreter as a full block. `C-c C-c` evaluates
the code under point and replaces its adjacent `{{{results(=42=)}}}`.
`C-c C-v k` removes that result. Inline results must fit on a single
line. Use a full block for tables and structured output. Batch execution
includes inline code in document order and ignores literal examples,
links, result macros and disabled blocks.

A named block with `:var x=3 y=4` accepts positional or named
arguments in `#+call: mult(2,5)` or `call_mult(y=5)`. Inner and
outer headers can set variables and format the result. Calls use
literal values and named tables from the calling document. Nested
function applications are unsupported. The definition's `:eval never`
remains in force. Each prompt identifies an imported definition's file.

Local definitions take precedence over the Library of Babel. Import
with `C-c C-v i` to take an in-memory snapshot, including unsaved edits
if the file is open. Importing runs no code. Import the file again to
refresh its definitions or run `org-babel-lob-clear` to forget all imports.
Opening a document never imports a library automatically.

`:session NAME` keeps an interpreter for the same document, language,
directory and session name. Variables survive between blocks.
Use `M-up` in a block to load it, or `M-down` for the console.
`org-babel-initiate-session` starts it, `org-babel-stop-session` ends it.
A prefix on initiation or on `C-c C-v C-z` initializes the block's
`:var` bindings without evaluating the body. `C-c C-v z` opens the
normal `C-c '` editor next to the session. From that editor use
`C-c C-v C-z` to select it or `org-src-associate-babel-session`
to display it without leaving the editor.

The console accepts confirmed local input. Use `i` or `RET` for one line.
Press `e` for a multiline draft, or `r` to select a prior input for
editing. Submit with `C-c C-c` or discard with `C-c C-k`. Python and
Ruby display the last expression and store it in `_`. Ordinary expression
errors leave the session available. Clear the in-memory transcript
with `g`, switch to the source with `C-c C-z`, close just the console
with `q`, or stop its interpreter with `k`. The transcript retains up to
64 replies and 512 Ki characters. Input uses the same child as the
document. Programs requiring an interactive terminal or standard input
need the terminal command.

Closing the source, cancelling the request, a timeout or a child failure
ends the session. Rejecting stale results does not undo interpreter state.
The request limit is ten seconds and 256 KiB of output per block.

### Tangling

Set `:tangle yes` for a filename derived from the document and language,
or `:tangle relative/path.py` for an existing subdirectory. Review each
changed destination. All approvals and file checks precede the first
write. Each file is saved individually. An I/O failure on a later file
can leave earlier writes in place. `:padline no` suppresses blank lines
between blocks. `:comments link` adds source references. A prefix selects
the current block. With no targets, `C-c C-v t` retains single-block
extraction to a new file. `org-babel-tangle-block` always uses this route.
`org-babel-tangle-file` takes unsaved content from open buffers first.
Commented and archived subtrees are skipped. Use `:comments org` for
preceding prose, `link` for paired markers or `both` for both forms.

Inside a file tangled with links, `M-x org-babel-tangle-jump-to-org`
visits the corresponding source line. `C-c &` returns. Use
`org-babel-detangle` to review changes to the original blocks with
`n` and `p`. `C-c C-c` applies the edits to the open Org buffers as
a single undo step, while `q` cancels. Save separately. Each source
must still name this output and have one matching block. An ambiguous
link, an expanded noweb body or a change during review stops the edit.
Use `org-babel-tangle-clean` to remove matched link comments. It leaves
ordinary comments and code in place.

Document-specified interpreters, command lines, raw output, postprocessors,
automatic directory creation, executable permissions and evaluating
other blocks as arguments are outside this implementation. No program
runs during expansion, export or tangling.

## GitHub and FreshRSS

`C-c G` or `C-; g` runs `workbench-github-dispatch`. `C-; G` resolves
the current file's repository with `gh repo view` first. In a basic
terminal use `C-c ; g` or `C-c ; G`. To specify a program outside
`PATH` pass its absolute path as the third argument, for example
`(service-commands #f #f "/opt/homebrew/bin/gh")`. Pick issues or pull requests,
open or all, then select a result to read the body and comments. A PR
also offers `Show PR diff`. Lists fetch up to 50 items. You can enter
an item number directly or choose `Other repository` and enter
`owner/name`. Install and authenticate `gh` separately. It runs from the
active file's directory and handles repository selection and credentials.

`C-c r` runs `workbench-freshrss`. Set `CHEZ_EDITOR_FRESHRSS` to the
absolute path of a trusted executable, or give that path directly in
the profile for a GUI launched outside the shell.

```scheme
(service-commands (path-build (getenv "HOME") "bin/fresh-unread"))
```

The helper runs with no arguments in its own directory and handles
authentication and unread filtering. It must print a UTF-8 Google Reader
stream response on stdout. An offline helper can simply print this sample.

```sh
#!/bin/sh
printf '%s\n' '{"items":[{"title":"News","origin":{"title":"Local"},"summary":{"content":"<p>Hello &amp; welcome</p>"}}]}'
```

The reader displays plain text from `content.content` or `summary.content`
and the first alternate URL. It never opens links or marks articles read.
Both services start only on request. Each background helper call has a
10-second deadline and a 4 MiB output limit. Errors omit helper stderr.
Use `Next page` for long articles and diffs. Filter within the displayed
page, select `Back` to return or use `C-g` to leave the service.

## Local mail

`C-c m` runs `workbench-mail`. The editor has no default mail folder.
Set `CHEZ_EDITOR_MAILDIR` to the absolute path of a trusted local folder,
or pass it as the second argument. The first argument below disables the
FreshRSS helper. Replace `#f` with its path to use both services.

```scheme
(service-commands #f (path-build (getenv "HOME") "sample-mail"))
```

To try the reader offline, save this as `sample-mail/example.eml` under
your home directory, including the blank line. Press `C-c m`, type
`agenda alex` and press Return.

```text
From: Alex <alex@example.invalid>
Subject: Planning

The agenda is ready.
```

The summary searches the displayed headers and decoded text. Use
`q RET` to return from a message, then `q RET` to exit the summary.
`? RET` opens help and `C-g` exits directly. Select `Refresh mailbox`
to rebuild the in-memory list. These two views replace the Gnus summary
and article windows. Reading leaves filenames and read flags alone.
There is no mail cache, synchronization, sending or address lookup.

Only top-level `.eml` files and direct entries in `new/` and `cur/`
are candidates. The reader skips symlinks and `tmp/`. It checks metadata
for up to 4096 directory entries, then tries up to 180 recent messages by
modification time, with 512 KiB per file and 4 MiB total. `Mail (partial)`
indicates skipped or truncated input. UTF-8 plain text, HTML text previews,
quoted-printable, base64 and UTF-8 encoded header words are supported.
For mixed, alternative and related MIME messages, the first supported
inline text part wins, with up to three nested containers and 24 parts.
Other encodings and binary messages may be omitted. Attachments are
never extracted or opened.

## Files and Git

Dired is an ordinary read-only buffer named after its directory, with the
`dired` major mode. Its text is the listing, so `C-s`, `C-x 2`, `C-x b`,
`M-w` and mouse clicks work as in any buffer, and each directory keeps its
own buffer. In the focused pane, the current entry is highlighted as
you move or click. Commands such as `D` and `R` use that entry when
there are no marks. Use `n`/`p` to move between entries and
Return or `f` to visit a file or open a directory in another Dired buffer.
`o` uses the other pane, `a` replaces this listing instead. `^` or the
`../` row goes up. Tab expands or collapses a subdirectory inline. `q`
shows the previous buffer and keeps the listing. `C-x k` closes it.
Use `?` for actions.

| Key | Action |
| --- | --- |
| `/` | Move point to a listed path chosen by terms. Return then opens it. |
| `l` / `L` | Limit this listing to matching paths / clear the filter. Use `.cpp !test` to exclude test files. |
| `.` | Toggle dotfiles, initially visible. |
| `(` | Switch between compact size and exact bytes with Unix permissions. Both views show local modification time. |
| `s` | Sort by name, time or size in either direction, or by extension. Directories come first. |
| `g` | Refresh from disk. A changed mark displays `*!`. Check the change, unmark and mark again. |
| `m` / `u` | Toggle a file mark / remove it, then advance. |
| `*` / `t` | Mark all visible regular files / invert their marks. |
| `%` | Mark filenames matching a regular expression. |
| `C-x C-q` or `W` | Edit the visible filenames in Wdired. |
| `M` | Set octal permissions on selected files. |
| `Z` | Write a gzip copy or unpack a .gz file, keeping the source. |
| `d` / `x` | Flag a file, then move flagged files to .rev-trash after confirmation. |
| `D` | Move the marked files or current file to .rev-trash after confirmation. |
| `z` | Reverse a Wdired rename or trash operation in this directory. |
| `U` | Clear all marks in this Dired root, including hidden marks. |
| `C` / `R` | Copy or move. A single file accepts a new name or an existing directory. Multiple files require a directory. |
| `N` | Create an empty file. Existing entries are never overwritten. |
| `+` | Create a directory. |

Filters and marks belong to each Dired buffer and last until you close it.
Operations use visible marks. If all marks are hidden, reveal or clear
them first. With no marks, `C` and `R` use the current file. The target
path is relative to the Dired root even on an expanded row. Symlinks
are listed with `@`. Use Find file to follow a link explicitly. Dired
omits special files. Trash lives inside this directory, with a private
subdirectory per batch. It survives restarts and uses disk space until
you remove it yourself.

Wdired presents one name per row for regular files directly in the
listing root. Keep the same number of lines. Press `C-c C-c` or `C-x C-s`
to review and apply the renames, or `C-c C-k` to cancel. The editor checks
file versions again after confirmation. Staging inside the root allows
swaps. After a successful rollback you can correct the failed names in
Wdired and retry. If a session stops during a rename, trash or undo,
look for `.rev-rename-*/RECOVER.txt` in the listing root. Rev Emacs writes
this plan before moving the first file. Each row links a numbered file
to its file ID, byte size, original path and destination. Some moves
may have finished. Check all three locations before moving any remaining
files to unused paths. If another writer prevents rollback, the error
identifies the plan. Successful operations remove it automatically.
Existing profiles and key bindings need no changes.
In Dired, press `z` repeatedly to reverse successive rename or trash
batches. The session keeps up to 32 batches. A file changed outside the
batch must be reviewed again. Close affected files before renaming or
moving them to trash.

To copy a set of files, type `l`, enter terms, then press `* C`.
Choose a local directory with Tab completion and confirm with `yes`.
Each file keeps its basename. Duplicate names, existing destinations
and changed sources stop the batch before publication if detected
during review. The editor checks again after confirmation. Each file
publishes separately. If a later operation fails, completed files stay
in place and the remaining files stay marked. Check the destination
before retrying. Ordinary buffer undo does not reverse file operations.

Open `magit-status` with `C-x g`. The heading shows the branch and
tracking state. The summary counts changed paths, staged files and
conflicts. Select a file and use `s`, `u`, `d` or `RET` to stage, unstage,
inspect the diff or visit the file. The five most recent commits appear
after the change sections. Use `RET` or `d` on a commit to search its patch.
Press `g` to refresh the snapshot. Use `h` on a modified file to
review individual hunks. In the patch, `C` switches between one and
three lines of context. Use `s` or `u` to stage or unstage one hunk.

`C-c ; e` lists context actions. `copy-file` copies saved bytes,
`rename-file` moves a closed, owned, single-link file on the same
filesystem, and `make-directory` creates one
directory. Review the path before confirming. Existing destinations are
refused. `C-c g` shows local Git status and diffs. Stage and unstage
operate on files or on one reviewed text hunk. The editor checks for
changes to the selected path and index and rejects file/directory
conflicts where Git could include other paths. `git-commit` includes the
entire reviewed index. See [Git workflows](DAILY.md#reviewing-git-changes)
for branch switching, conflict resolution, stash, fetch, pull and push.
Use trusted repositories because Git hooks, filters and signing policy
still apply. Editor undo does not reverse filesystem or Git operations.

## Offline check

From the checkout, run `cmake --build --preset daily` followed by
`ctest --preset daily -R '^core[.]services$' --output-on-failure`.
The [PTY test](../test/core/service-workflow.py) uses a temporary home,
a stub `gh`, sample mail and a local feed. It checks navigation, cancellation, stale
results, undo, redo, helper failures and profile reload without accounts
or network access.
