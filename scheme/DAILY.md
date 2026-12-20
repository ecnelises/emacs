# Scheme editing and migration

## Daily editor

From the checkout, build the native editor with CMake 3.25+, Ninja,
C and C++23 compilers and a matching Chez development installation.
The preset uses `out/local/chezscheme/10.4.1/bin/chez` if present,
then looks for `chez` or `chezscheme` on PATH. To select another
installation add `-DEMACS_CHEZ_EXECUTABLE=/path/to/chez`. Set
`-DEMACS_CHEZ_MACHINE=/path/to/machine` if the resolved executable
does not sit beside its `scheme.h`, `libkernel.a`, `liblz4.a`,
`libz.a`, `petite.boot` and `chez.boot`. Use Python 3 for tests
and packaging. No dependency download is part of this build.

```sh
cmake --preset daily
cmake --build --preset daily
ctest --preset daily
out/daily/emacs -nw notes.txt second.txt
out/daily/emacs --gui notes.txt second.txt
```

The executable embeds Chez, its native editor primitives and, on macOS,
the Cocoa front end. It loads Scheme sources and two boot images from
`share/chez-emacs`. No Lisp tree, dump, worker, native module or separate
Chez executable is needed at runtime. Rebuild after editing the bundled
Scheme files. `make` and `make check` in an unconfigured source tree
use this preset. To install in a private prefix, run
`cmake --install out/daily --prefix "$HOME/.local/chez-editor"`
and keep `bin` and `share` together when moving it.

`scheme/run terminal` and `tty` select `-nw`. `cocoa` and `gui`
select `--gui`. `native` selects the [batch protocol](#line-oriented-host).
They use `out/daily/emacs` when present and otherwise try the module build.
The `terminal` and `cocoa` presets use the same embedded runtime in their
own directories. The `cocoa` preset starts a window by default.
Use `--` before a file name starting with a dash.

When the build finds a matching native Chez compiler it produces
`editor.fasl` with Chez's own `compile-library`. The installed CLI and
app read that file from their resource directory. Rebuild with CMake
after changing a library under `scheme/cf`. The entry scripts and
`init.ss` are loaded as source. Profile reload only replaces definitions
and settings in the profile. Configure with
`-DEMACS_CHEZ_PRECOMPILE=OFF` to use source libraries throughout.

### macOS application

```sh
cmake --build --preset daily --target package-emacs
cmake --build --preset daily --target check-emacs-package
cmake --build --preset daily --target check-emacs-gui
open "out/daily/Chez Emacs.app"
```

`out/daily/ChezEmacs.zip` contains the complete application for the
build architecture. It is locally ad hoc signed and unnotarized. Move the
whole app and customize a separate profile to keep its signature valid.
The package check rebuilds from a subset without `lisp/`, moves the
source and build directories away, verifies the extracted signature,
then runs the installed CLI and packaged editor with a fresh HOME.
The GUI test requires a logged-in desktop.

### Personal startup and migration

The editor reads `$XDG_CONFIG_HOME/emacs/init.ss`, falling back to the
configuration directory `$HOME/.config` when XDG is unset or relative.
Use a copy of [init.ss](init.ss) for a first profile. Preserve an existing
personal file. With no file it uses the bundled profile. Only load trusted
Scheme. An explicit `--scheme-init=FILE` takes precedence over
`CHEZ_EDITOR_PROFILE` and automatic discovery. `-Q` selects the bundled
profile. An automatic profile load error at interactive startup displays
a warning and uses the defaults so you can repair the file. Explicit
profiles and `--batch` report load errors. If a hook rejects opening a file,
restart with `-Q`. A failed [reload](#reloading-standalone-commands)
preserves the previous profile.

No `early-init.el`, `init.el` or `.elc` is read. Existing personal files
are left in place. Port commands as declarations in `profile-serve`,
file associations with `editor-mode!` and behavior with `command-hook!`
and `file-hook!`. The embedded editor ignores the legacy settings and
host bindings vectors. It uses the keys on each command and its own
frontend shortcuts. Workbench line editing, comment prefixes, go to
line, saved places, project lookup and project shell have direct
equivalents. Selected [Workbench packages](#workbench-packages-in-scheme)
also run in Scheme. Keep the [compatibility editor](#optional-elisp-compatibility-host)
for full Org and Consult, Eglot, Magit, themes and other Elisp packages.

### One editing session

Start without arguments for a recoverable untitled buffer. Open two
UTF-8 files with `C-x C-f` or ⌘O. Select a word with `C-s` or ⌘F.
Replace it throughout the open buffers with `C-c , r` or ⌘R, then
confirm. Inspect both using `C-x b` or ⌘]. A single `C-x u` or ⌘Z
undoes the group. Redo with `C-x r` or ⌘⇧Z and save all. The workspace
grows as files open. See [window history](#workspaces-and-window-history)
for layouts, project switching and the limits on visible panes.

| Action | Terminal | Cocoa |
| --- | --- | --- |
| New untitled buffer | C-x N | ⌘N |
| Save, prompting for an untitled path | C-x C-s | ⌘S |
| Save as a new file | C-x C-w | ⌘⇧S |
| Save all changed named files | C-x s | ⌘⌥S |
| Run a registered command | ESC x | ⌘⇧P |
| Complete an identifier | ESC / or ESC Tab | `⌘\` |
| Project shell | C-x p s or C-c t, C-c T, C-c e | ⌘4 |
| Hide the shell | C-] | ⌘4 |
| Reload personal Scheme | C-c , R | ⌘⇧R |

In the command prompt press Return to list commands, type part of a name,
or enter `2 duplicate` to pass a count. The names omit `chez-edit-`.
For a `"selection"` argument an empty response uses the active region.
Completion takes a prefix of up to 128 scalars at the end of an identifier
in a source buffer. It adds Chez exports to Scheme project definitions,
deduplicates names and inserts the chosen suffix as one undoable edit.
This is lexical completion. Imports and local scope are not resolved.

Save As requires a new destination. It retains point, history and
navigation identity. Save All checks for unnamed edits, changed disk
content and failing before-save hooks before writing. Each file is then
committed separately. A later failure reports how many files were saved.
Retry Save All to write only outstanding changes. Launch `emacs --recover`
without paths to recover an available untitled draft. See
[draft storage](#recovering-standalone-sessions) for privacy and timing.

The interactive shell starts in the current project using `$SHELL`
or `/bin/sh`. The two front ends use a PTY and the native VT grid.
Hide the session to resume editing and reopen it with the same shortcut.
Each project keeps its own shell and working directory until `exit`
or editor shutdown. Hidden PTYs continue to drain. A shell can keep a
process running while a second project uses a different shell. There
is no scrollback browser, mouse protocol or full EAT
integration. Use the separate [build commands](#compile-test-and-run-without-compileel)
for retained logs and jumping to errors.

## Workspaces and window history

Use the Workbench `C-c w` prefix or the Cocoa Window menu. Press
`C-c w ?` to filter the available suffixes and run the selected command.

| Operation | Terminal | Cocoa |
| --- | --- | --- |
| Split below with the next buffer on the first split | C-x 2 | ⌘2 |
| Mirror the active pane below | C-c w s | Split Below |
| Mirror the active pane on the right | C-c w v or C-x 3 | ⌘3 |
| Focus next pane in tree order | C-c w w or C-x o | ⌘0 or click |
| Close a pane and leave the buffer open | C-c w d or C-x 0 | Close Pane |
| Keep only this pane | C-c w o or C-x 1 | ⌘1 |
| Balance child sizes at each split | C-c w b | Balance Panes |
| Undo / redo a layout change | C-c w u / C-c w r | ⌘[ / Redo Layout |
| Switch between projects with open files | C-c w p or C-x t p | Switch Open Project |
| Save / restore the current project's layout | C-c w S / C-c w R | Save / Restore Project Layout |

With one buffer, `C-x 2` mirrors it. Further splits nest under the
active pane. Each live pane has its own point, mark and scroll position.
Selecting a visible buffer focuses its view. Text edits and undo update
the markers of other views. Replacement, save, recovery and undo count
each buffer once. Closing a buffer removes all its views. A history
frame predating a split initializes the new view from the recorded
cursor. Layout history remembers up to 32 split trees and their focused
pane. Restoring a removed view can initialize its cursor from the
buffer. Restored layouts start with equal divider proportions.

There is no fixed buffer count. Available memory, file handles and
draft locks still constrain a session. Split commands allow 128 visible
panes. If a terminal cannot fit the tree it shows the focused view alone.
Project switching remembers the departing layout in memory and leaves
other buffers open. Use Git roots or `.chez-project` markers to group files.

Saving a layout is explicit. Under `CHEZ_EDITOR_STATE` the private
`layout-*/windows` file stores absolute paths in plaintext, the split
directions and the focused pane. Scratch buffers and files without a
saved path cannot be recorded. Save files first. A saved layout omits
text, selections and divider proportions. It does not replace draft
recovery. Restoring from a file in that project reuses open buffers and
rejects missing files. With `CHEZ_EDITOR_STATE=off` use in-memory history.

## Language tools

The project index, references, completion and `M-g i` use the current
source language. Scheme retains its form scanner. C and C++ share a
lookup domain. Project-wide diagnostics and the definition list can
include multiple languages. The fallback scanner recognizes common
declarations, strings, comments and delimiter errors. Lexical matches
can be ambiguous and the scanner cannot model every language construct.

CMake detects an installed static Tree-sitter library and headers. Set
`EMACS_CHEZ_TREESITTER=OFF` at configure time to omit this integration.
To opt into trusted grammar modules, start the editor with an absolute
`CHEZ_EDITOR_GRAMMARS` directory. For example, put a compatible
`libtree-sitter-python.dylib` there on macOS or use the `.so` suffix
on Linux. Grammars execute native code. The editor never searches a
visited project for them. The last tree per language supports incremental
reparsing. Missing modules, incompatible grammars, input above 512 KiB
or more than 131,072 spans use the Scheme scanner. Check the backend for
the current buffer with `C-c l i`.

| Action | Terminal | Cocoa Code menu |
| --- | --- | --- |
| Format unsaved text as one undo group | C-c l f | ⌘= |
| Show parser, definition count and first syntax issue | C-c l i | Syntax Information |
| Connect or synchronize open project sources | C-c l s | Connect Language Server |
| Restart / disconnect | C-c l r / C-c l k | Reconnect / Stop Server |
| Show type information | C-c l h | ⌘⇧U |
| Complete a plain identifier | C-c l / | Server Completion |
| Follow a project-local definition | C-c l . | Server Definition |
| Visit a server diagnostic | C-c l n | Server Diagnostics |
| Review a symbol rename | C-c l R | Review Server Rename |
| Check project structure without a server | C-c l d | Project → Check Sources |

### Completion while typing

In a code buffer, type at least two characters at the end of an
identifier and pause. When a suggestion appears, press **Tab** to
accept it or **Shift-Tab** to cycle. Continue typing to refine the
prefix. Acceptance takes one undo. The bundled profile enables this
feature. Put `(automatic-completion! #f)` before `profile-serve` in your
personal `init.ss` and reload with `C-c , R` to switch it off.

Idle completion offers up to 24 matches from nearby text, small open
buffers of the same mode in the same directory and Chez built-ins in
Scheme mode. It reads up to 8,192 characters before point, 4,096 after
point and checks up to four neighboring buffers of at most 4,096
characters each. It skips narrowed buffers and active selections. Use
`M-/` for a project search or `C-c l /` for an explicit server request.

### Tool configuration

Copy the `editor-mode!`, `editor-formatter!` and `editor-server!`
calls from [init.ss](init.ss) to an older profile. A minimal C rule is

```scheme
(editor-mode! 'c '(".c" ".h") "//" 2)
(editor-formatter! 'c "clang-format" "--assume-filename=%f")
(editor-server! 'c "clangd" "--background-index=false" "--enable-config=false")
```

The bundled formatter rules mirror Workbench's `buffer-format.el`.
Programs receive UTF-8 on stdin and arguments directly. `%f` expands
to the absolute path, `%d` to its parent and `%b` to its basename.
Only explicit requests run the selected tool. Use tools and projects
you trust. GUI launches inherit the application environment. Supply
an absolute program path if the tool is absent from that PATH. Missing programs, timeouts, invalid output and nonzero exit
leave edits untouched. Widen first. Formatting accepts up to 2,097,152
characters and 8 MiB output. Saving remains a separate command.

### Live language server

Open a trusted source file and press `C-c l s`. One stdio connection
serves all eligible open sources under the same project root with
identical server arguments. This includes C and C++ with the bundled
profile. The nearest `.chez-project` or `.git` sets the root, falling
back to the file's directory. Untitled buffers, symlinks, narrowed
buffers and sources over 1,048,576 characters are excluded. Connecting
to another project or server replaces the connection.

Switch buffers with `C-x b` or ⌘]. Unsaved changes synchronize on idle
and before requests. The editor handles UTF-16 positions and keeps
diagnostics per document. `C-c l n` needs a server that publishes
diagnostics. Hover shows the first returned text. Definition uses the
first local location. Completion inserts a matching identifier suffix
without running snippets or server commands.

Continue editing while waiting. A new query supersedes the previous one.
Moving point or changing the text invalidates the outstanding result.
Requests time out after about 4.5 seconds. Transport failures and profile
reloads disconnect the server. Use `C-c l r` to restart it.

### Review a rename

Place point on the identifier, press `C-c l R` and enter its new name.
Check the proposed locations and file count. The default choice is
Cancel. Select **Apply** and press Return to publish all edits in one
undo group. Closed targets open as buffers. Review unsaved changes with
`C-x b` or ⌘], undo with `C-x u` or ⌘Z, or save all with `C-x s` or ⌘⌥S.

Coverage depends on the server's index. The default clangd rule disables
background indexing and may return just one file. For a trusted C or
C++ project with `compile_commands.json`, change the matching
`editor-server!` rules to `"--background-index=true"`, reload the profile
and reconnect. Allow time for indexing before reviewing the rename.

Only exact replacements of the selected identifier in local project
sources using the same server are accepted. A stale document version,
unexpected replacement, overlapping range or file operation rejects the
whole plan. The review limit is 128 files, 4,096 edits and 8,388,608
source characters. The editor never accepts unsolicited workspace edits.

## Display and input

The bundled `(editor-display! 'light 'code #t "IBM Plex Mono" 17 "PingFang SC")`
selects the Lacold Blue light palette, source gutters, syntax colors,
Cocoa font, size and CJK fallback. The native monospaced font is used
when the named font is absent. Use `'dark` or `'system` for other
palettes and `#t` or `#f` instead of `'code` for all or no gutters.
The terminal uses its own fonts and background, with matching indexed
foreground colors. Cocoa uses temporary attributes for syntax. The
first structural issue gets a gutter indicator. Automatic highlighting
covers accessible source buffers up to 65,536 scalars. Narrow larger
files to highlight a region. Plain text and larger files remain editable.

Use `C-c ; t` for palette selection, `C-c ; T` to toggle, `C-c ; n` for
numbers and `C-c ; s` for syntax. Terminals sending CSI-u or modifyOtherKeys
for Control-semicolon can use `C-;` as the prefix. Cocoa exposes View
menu actions and ⌘⇧L. Interactive preferences reset on profile reload.

## Workbench packages in Scheme

Try `out/daily/emacs -Q -nw tasks.org notes.ss` or replace `-nw` with
`--gui`. The bundled profile enables the following commands. Only files
you open participate in task and line searches. The editor does not read
an Org directory, the Elisp recent file list or a capture template.

| Scheme command | Terminal | Cocoa |
| --- | --- | --- |
| `workbench-open-workbench` for actions, projects, buffers and history | C-c W | ⌘⇧W |
| `workbench-project-find-file` for ranked paths | C-c f or C-x p f | ⌘P |
| `dired-jump` for local directory browsing | C-x C-j | ⌘⇧J |
| `workbench-directory-search` from this file's directory | C-x p G | ⌘⇧D |
| `workbench-git-status` to inspect disk changes | C-c g | ⌘⇧M |
| `workbench-open-notes` when configured | C-c n | ⌘⇧H |
| `consult-yank-pop` for session text history | M-y or C-c y | ⌘⇧V |
| `consult-line` in the current buffer | M-s l | ⌘⇧F |
| `consult-line-multi` across open buffers | M-s L | ⌘⇧G |
| `consult-imenu` for source definitions and Org headings | M-g i | ⌘⇧I |
| `consult-buffer` for open buffers and recent files | C-c b | ⌘⇧B |
| `consult-recent-file` for closed files | C-x C-r | ⌘⇧O |
| `consult-org-agenda` for open TODOs | C-c a | ⌘⇧Y |
| `org-ctrl-c-ctrl-c` on a list checkbox or heading | C-c C-c | ⌘Return |
| `org-todo` on the enclosing heading | C-c C-t | ⌘⇧T |
| `org-mark-subtree` including descendants | C-c , m | Scheme menu |
| `org-capture` to append a TODO in this file | C-c o | ⌘⇧N |
| `org-archive-subtree-by-month` | C-c $ or C-c C-x C-s | ⌘⇧A |

### One Workbench for both front ends

Press C-c W, type `action project file`, then Return. In the next picker
try `ctlgss !test` for a path like `src/catalog.ss`. Each positive term
can match a subsequence. An exact basename ranks ahead of a basename
prefix, a path fragment and a scattered match. Exclusions stay literal.
The picker scans up to 100,000 project paths with a soft 1.5 second
budget. The first 200 displayed rows are chosen after filtering. A
partial listing is labelled. Reopening the picker reads the tree again.

The Workbench opens on demand. It derives up to eight project roots
from open files and the editor's existing recent paths. Selecting a
project starts its file picker. `buffer` and `recent` narrow the list to
matching entries. Use `terminal` to resume the project shell. The
action list follows the loaded commands, including profile reloads.
The default startup still accepts text immediately in a new scratch buffer.

In the directory browser type part of a name and press Return to open
a file or enter a directory. `../` goes up. Filter by `@ Options` for
name, newest, largest or extension sorting, details, hidden files and
refresh. Directories come first and dotfiles are visible initially.
Details show byte sizes and local modification times. Symlinks and special
files are skipped. The browser reads metadata without opening file contents.
It covers browsing and selection. Use the optional Dired host for marking,
bulk operations and Wdired.

These workflows use Scheme and the editor's local file primitives.
No `fzf`, `rg`, `ls`, Dired extensions or Transient installation is needed.
Use `M-s r` or `C-x p g` for a case-sensitive literal. With multiple
hits, type more terms to filter by relative path, location or snippet.
Selecting a result selects the original match for editing. Use `C-x p G`
to search recursively from the focused file's directory instead of the
project root. These commands do not interpret regular expressions or
Git ignore files. See [project limits](#navigate-a-project-from-scheme).

### Reviewing Git changes

`C-c g` runs the optional `git` executable on PATH in the nearest local
worktree. Use this on trusted repositories. It reports the branch and
the two Git status columns. Filter by a path, `modified`, `renamed`,
`deleted`, `index`, `worktree` or `untracked`. Select a file to open it,
inspect a diff or refresh. The index diff is for inspection. In the
worktree diff, filter by new text and press Return on an added or context
line to visit it. Use M-, or ⌘Y to go back.

Git sees the saved copy. A jump checks the working file, buffer and line
against the diff. Changed or divergent content blocks the jump. Deleted
files, removed lines, headers, binary files and sources over 2 MiB are
preview-only in diffs. Submodule changes are skipped. Each query has a
two-second, 2 MiB and 50,000-row limit. Queries run independently of a
build and request no optional Git locks. This view has no staging, commit
or network actions. Keep Magit or use the terminal for those operations.

### Reusing copied text

In the terminal, C-c c copies and keeps the selection. C-c x cuts,
C-c v pastes, and consecutive C-k commands collect a line and its newline
into one entry. M-w, C-w and C-y remain available. Bracketed paste also
feeds the ring. Cocoa takes the text of successful AppKit transfers in
the editor and never polls the general pasteboard.

Use M-y, C-c y or ⌘⇧V to filter entries by words. After a yank or paste,
selecting another entry replaces the pasted span in one undo step. After
moving point, switching buffers or editing, the picker uses the current
selection or insertion point. Cancellation leaves the buffer unchanged.
`M-x kill-ring-clear` forgets the session history and leaves the system
clipboard alone. The ring lives only in memory. The bundled limit is
60 distinct entries and 4,194,304 characters, with room for one oversized
copy. Set `(kill-ring-limit! 1)` for just the latest transfer.

### Finding a line or a task

Type ESC then s then l for M-s l. Try `beta 文档 !old` to require both
words in any order and exclude lines containing `old`. Matching ignores
case and treats terms literally. M-x uses the same rules on command names
after Return. Consult filters as you type. Use ↑ or ↓ to move, Return to
jump and C-g in the terminal or Escape on Cocoa to cancel. C-p, C-n and
C-u move up, move down and clear the terminal filter. Point stays put
until you choose. M-, or ⌘Y returns to the previous location.

The picker counts all matches and shows the first 200. It searches full
labels even when the display clips a long line. Line searches respect
narrowing, skip empty lines and jump to the beginning of the chosen line.
Narrow first if the total exceeds 4,194,304 characters or 100,000 nonempty
lines. Workbench aliases include `M-g g` for go to line, `M-g e` for
Scheme structural diagnostics, `M-s r` for project literal search and
`C-c d` for duplicate. Project search uses the built-in scanner.

C-s, ⌘F and `find-next` show `Match k/total` for literal matches in the
accessible text. Counts refresh after edits, undo, buffer switches and
narrowing. The counter stops at 10,000 matches and displays `10000+`
when more exist. It skips buffers with over 4,194,304 accessible characters.
Search still works past both limits.

### Editing and archiving Org tasks

Use a `.org` or `.org_archive` buffer and widen before structural edits.
Try the following text with point on a list item.

```org
* TODO Release [0/2]
- [ ] Run the tests
- [ ] Review the changes
```

Toggle a box with the keyboard or click its marker in the focused Cocoa
view. The first fraction or percentage in the heading updates with that
edit. Counts include list items up to the next heading. Parent headings
and parent checkboxes do not roll up child counts. List markers include
`-`, `+`, indented `*`, `2)` and `a.`. The scanner skips source blocks,
dynamic blocks, property drawers and logbooks. Headings cycle between
TODO and DONE. Capture appends a top-level TODO and leaves it unsaved.

Archive asks for confirmation and writes a copy to `archive.org` beside
the source. It groups entries under `* 2026` and `** 2026 March`, for
example, adjusts descendant depths and records the parent path in `PATH`.
The month comes from CLOSED, then DEADLINE, then another timestamped
property on that entry, then the current month. SCHEDULED is ignored.
Close the destination first. An outstanding draft, ambiguous destination,
identical entry in the month or an external edit during confirmation
blocks the operation.

**Save the source after archiving.** The editor validates the proposed
deletion and command hooks, writes the archive, then removes the subtree
in memory. Undo restores the source and leaves the archive copy on disk.
An interruption or a failing after-save hook may also leave both copies.
Inspect the destination before retrying.

### Upgrading an existing init.ss

Keep your own declarations. Add `(cf org)`, `(cf consult)` and `(cf workbench)` to the import
that includes `(cf hooks)`. Place these preferences before `profile-serve`.

```scheme
(recent-files! 300)
(kill-ring-limit! 60)
(anzu-mode! #t)
```

Replace the `(daily-commands prefix)` expression at the end of an older
[profile](init.ss) with the following expression, keeping any extra commands.

```scheme
(append (daily-commands prefix)
        (if (standalone-profile?)
            (append (org-commands) (consult-commands) (workbench-commands))
            '()))
```

To migrate an existing profile that already has Org and Consult, add
only the Workbench import, command list and history limit. The optional
`(workbench-commands "~/notes/work.org")` adds Open Notes and C-c n.
The path is used only on explicit request. No notes path is assumed.
An absent file remains unsaved until you save it. Removing the Workbench
command list hides the extra commands. The core project shortcuts and
basic editing continue to work. Existing Elisp packages can stay in the
separate compatibility configuration. The daily editor ignores them.

Use `(org-commands "log.org")` to choose another archive. Relative paths
resolve beside the source. Absolute paths and `~/` also work. Create the
parent directory first. Replace any package call with `'()` to disable
it. Set `(anzu-mode! #f)` to hide search counts. Reload with C-c , R or ⌘⇧R.

**Recent file privacy.** Visits and saves record up to 300 absolute paths
in plaintext in `~/.chez-editor/recent/paths` or the corresponding
`CHEZ_EDITOR_STATE` directory. New files enter the list on save. Untitled
buffers, symlinks and names containing line breaks are skipped. Run
`M-x recentf-clear` and confirm to clear this editor's list. Use
`(recent-files! 0)` to disable recording and lookup without erasing existing
entries. Clear before disabling. `CHEZ_EDITOR_STATE=off` disables all state
storage, including drafts and positions.

### Writing an interactive package

Import `(cf registry)`, place the definition before `profile-serve`
and append `(list my-up)` to the standalone command list.

```scheme
(define-command my-up
  (title "Uppercase Here") (keys "C-c j j") (group "Tools")
  (run (ctx) (ctx 'call "upcase")))
```

This adds a nested terminal sequence, a Tools menu item and an M-x
entry. `C-c j ?` lists suffixes and `C-c , h` or ⌘⇧K searches registered
keys by name, documentation or sequence. Press Return to execute.
The project, Window, Code and View declarations live in
[cf/registry.sls](cf/registry.sls). Rebuild native modules and Scheme
files together. Existing project commands now come from that registry.
Remove duplicate registrations from personal Workbench copies. Duplicate
names, keys or conflicting prefixes abort the reload and keep the previous
commands. Basic text input and system shortcuts are handled by each host.

The original procedure form remains available.
Import `(cf interactive)` and add `(list append-marker)` alongside
`(org-commands)` inside the standalone branch. Define the command before
`profile-serve`.

```scheme
(define append-marker
  (session-command "append-marker" "Append a marker to the accessible text."
    '#("C-c , j")
    (lambda (ctx)
      (let ((n (ctx 'view 'size)))
        (ctx 'apply (vector (vector n n "X")) (+ n 1) #f)
        "Appended"))))
```

The context lasts for one invocation. `(ctx 'selection)` returns point and
mark as two values. Read text with `(ctx 'view 'read start end)` and ask
for input with `(ctx 'prompt "Label ")`. Use one `apply` with ordered edits,
the final point and a mark or `#f`. Offsets count Unicode scalars from the
accessible start. This enters the same validation, hook and undo path as
a text command. Keep ordinary `command` handlers for batch calls and the
Elisp bridge. Both exclude interactive session actions.

## Optional Elisp compatibility host

The compatibility presets build `emacs-elisp`. From a fresh checkout
choose `cmake --preset elisp-terminal` followed by
`cmake --build --preset elisp-terminal`, or substitute `elisp-cocoa`.
For normal Elisp startup run `out/elisp-terminal/editor/src/emacs` or
`out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs` directly.
Keep the development application in the build tree. The following
launchers select Scheme initialization inside that host.

From this checkout run one of the following commands. Substitute your own
file. The launcher uses the local Chez 10.4.1 build, or Chez on PATH.
Set `EMACS_CHEZ` to override the executable.

```sh
scheme/run elisp-terminal notes.txt
scheme/run elisp-cocoa notes.txt
```

These launch the Elisp terminal and Cocoa builds with
`--scheme-init=/absolute/path/to/scheme/init.ss`. Specify another
trusted file directly with that option to use your own profile. The
script has full user permissions. For a profile outside this directory
set its Scheme library directory to the absolute path of `scheme`.

This replaces site startup, early-init.el, init.el and automatic user
package setup for that invocation. Only the shortcuts and preferences
declared in [init.ss](init.ss) migrate. Workbench themes, completion,
EAT, project functions and other user packages remain available in
a normal startup without the option. No configuration files are changed.
Emacs still boots a Lisp dump, runs the existing command loop, and uses
host functions for prompts, modes, undo, review, file I/O and display.

Use **C-c , h** for live help. Substitute **C-c ,** for **C-c e** in
the shortcut table below. This leaves the Workbench EAT prefix free.
**C-c , i** prompts for text and replaces the selection or inserts at
point. **C-c , p** and **C-c , n** move selected lines up and down.
**C-c , R** reloads the profile. **M-x chez-edit-unload** removes its
commands and bindings, restores owned preferences and stops the worker.
Restart normally to restore personal Lisp initialization.

### Declare a new command

Add an entry to the commands passed to `profile-serve` in `init.ss`.
For example, this gives the existing insertion handler a second name
and prompt. Reload to install it, remove the entry and reload to retire it.

```scheme
(command "insert-note" "Insert a note at point."
         '#("C-c , j") '#(#("string" "Note: ")) insert-text)
```

The editor derives `M-x chez-edit-insert-note`, help and the keymap.
Profile protocol 3 carries settings, named host bindings and declarations.
The host validates duplicate names, key conflicts, parameter types and
allowed settings before switching workers. The existing v1/v2 worker
interfaces remain available. General argument types include `"count"`,
`"comment"`, a pair vector of `"string"`, `"selection"` or `"number"`
and a prompt, and a final `"review"` for a multi-buffer transaction.
The latter requests the participants and takes a prefix for direct
application. Host actions and settings have explicit allowlists in
`lisp/cf-emacs-chez-edit.el`.

## Using the Scheme runtime

### Optional module build

Build only the native Chez module and run the integration test. This
path requires Chez, CMake and C++23. The build reads repository Unicode
data. It does not bootstrap Emacs or load an Elisp evaluator or dump.

```sh
cmake -S . -B out/chez-only -DEMACS_BUILD_EDITOR=OFF -DEMACS_BUILD_CHEZ=OFF -DCMAKE_BUILD_TYPE=Release \
  -DEMACS_CHEZ_EXECUTABLE="$PWD/out/local/chezscheme/10.4.1/bin/chez"
cmake --build out/chez-only --target chez_text
ctest --test-dir out/chez-only -R '^core.chez-'
out/local/chezscheme/10.4.1/bin/chez --script scheme/tty.ss out/chez-only/libchez_text.so notes.txt
```

### Module-based macOS archive

With the repository's local Chez distribution configured as above, run

```sh
cmake --build out/chez-only --target package-chez-editor
cmake --build out/chez-only --target check-chez-package
tar -xzf out/chez-only/ChezEditor.tar.gz -C out/chez-only
out/chez-only/ChezEditor/chez-edit tty notes.txt
out/chez-only/ChezEditor/chez-edit gui notes.txt
```

Move the whole ChezEditor directory together. Use a fresh destination when
extracting. The package includes Chez, two boot images, Scheme sources,
the native modules and launchers. It targets the build machine's platform.
Use `chez-edit` in place of `scheme/run` for tty, gui and native examples.
The default profile in the package is `scheme/init.ss`. Put customizations
in a separate copy selected with CHEZ_EDITOR_PROFILE. Neither init.el nor
installed Emacs packages run here. The compatibility host and its
`--scheme-init` remain separate.

The package check builds a source subset with no Lisp tree, moves aside
its source and build directories, then runs native and PTY tests under a
fresh HOME with only system tools on PATH. The graphical workflow needs
a window session and runs separately via the check-chez-gui target.

## Editing in the terminal and Cocoa

### Navigate a project from Scheme

| Action | Terminal | Cocoa Project menu |
| --- | --- | --- |
| Find file by part of its path | C-x p f or C-c f | ⌘P |
| Find literal text | C-x p g | ⌘G |
| Check source structure | C-x p d or C-c l d | ⌘; |
| Go to definition | M-. or C-x p . | ⌘T |
| Find identifier occurrences | M-? or C-x p r | ⌘U |
| List definitions | C-x p i | ⌘I |
| Return to previous location | M-, or C-x p , | ⌘Y |

The first three bindings mirror Workbench. No project.el, xref, Flymake,
ripgrep or language server is required. Place an empty `.chez-project` in
a directory to scope recursive lookup. The nearest such marker or `.git`
above the focused file wins. Without either marker only siblings are
searched. Disk traversal skips hidden names, symlinks, nested repositories,
build, out, target, vendor and node_modules. Content scans skip disk files
over 2 MiB, NUL bytes and invalid UTF-8. In-scope open buffers take priority,
including unsaved edits. The file picker folds case. Text search is literal
and case sensitive. Project search selects matches for editing. The existing
multi-buffer replace still operates only on open buffers.

Use a selection or place point on an identifier. One match jumps directly.
Choose among multiple results with the arrows and Return or cancel with
C-g in the terminal. Jumping selects the match, so typing replaces it.
Go Back retains 64 locations and restores the selection on an unchanged
buffer. Widen before visiting a hidden location. Re-run a search if the
disk version changed during selection.

The Scheme scanner recognizes define, define-syntax, define-record-type and
define-condition-type. References include the definition and can include
unrelated bindings with the same spelling. Diagnostics report the first
structural problem per Scheme file. Datum comments are unsupported.
Scanning never runs the project's code. This is a lexical check without
macro expansion, type analysis or compiler diagnostics. Results stop at
10,000 hits (200 for identifier completion) or a soft 1.5 second budget
checked between entries. A plus sign,
time limit or skipped count means results may be incomplete. For large
trees, place a closer marker inside the project.

### Compile, test and run without compile.el

| Action | Terminal | Cocoa Project menu |
| --- | --- | --- |
| Compile | C-x p c | ⌘9 |
| Test | C-x p t | ⌘8 |
| Run saved Scheme script | C-x p e | ⌘5 |
| Show output | C-x p o | ⌘7 |
| Next error | C-x p n or C-x followed by backtick | ⌘6 |
| Stop job | C-x p k | ⌘. |

Compile and Test retain the Workbench keys and suggest commands for Make,
Cargo, npm, Bundler, Go, Python and Mix. Press Return to use the displayed
default or type a replacement shell command. The last command for each
action and project becomes the default for the rest of the session.
The nearest project root is the working directory. Otherwise the editor
uses the current file's directory. Commands run under /bin/sh with standard
input closed to interaction. They see saved files only. Save before building.
Review commands and run only trusted projects. A Makefile or test runner
can execute arbitrary code.

For a standalone .ss file, save and use Run Saved Scheme Script. Type
`yes` to run a separate process. The embedded editor invokes its own
`--script` entry. This runs the whole file on disk, including its
side effects. Changed or unsaved scripts must be reconciled first.
Use Next Error, edit, save and run again. Go Back restores the previous
position. Check Scheme Sources remains available for non-executing scans.

Each project can run one job at a time. Run builds in different projects
concurrently. Stop Job, Build Output and Next Error use the focused
project. Exiting the editor cancels its jobs. The editor merges standard
output and error.
Open Output for a snapshot, select a line to jump and reopen to refresh.
The newest 256 KiB, up to 1,000 lines and 1,024 characters per line, are
retained. A partial first line after wrap is dropped. A modal picker can
delay pipe draining. Stop or normal editor exit kills the active process
group. Detached children can outlive it. This runner does not emulate an
interactive terminal.

Locations use plain `path:line:column:`, `path:line:` or Chez's
`at line N, char M of PATH` in exception messages. Use uncolored output
and root-relative paths. Positions are one-based Unicode scalar offsets.
Some compilers use byte or display columns and Chez can point just past
the offending character. The editor rejects outside-root locations,
dirty targets and files modified after launch. The timestamp check cannot
detect a writer that restores the old modification time. The same 2 MiB
UTF-8 source limit as project search applies.

### Independent Cocoa editor on macOS

Run `out/daily/emacs --gui` with optional local UTF-8 paths.
A missing file starts empty. For the module build, add `chez_cocoa` to
the build targets and pass `gui.ss` in place of `tty.ss`.

The editor uses one AppKit window, a tree of scrolling plain-text views
and a status line. It loads the Scheme Workbench commands.
Open additional files from the File menu or with ⌘O.

| Key | Action |
| --- | --- |
| ⌘O | Open a path or visit a new file |
| ⌘2 / ⌘0 / ⌘1 | Split above and below / focus the other pane / keep only this pane |
| ⌘B | Choose an open buffer from a list with unsaved markers |
| ⌘] | Cycle through open buffers |
| ⌘S | Save the displayed buffer using the same guarded writer as the terminal |
| ⌘Z / ⌘⇧Z | Undo / redo one workspace group |
| ⌘D | Duplicate the selection or current line |
| ⌘/ | Toggle comments using the file mode or a prompted prefix |
| ⌘L | Go to a one-based line number |
| ⌘F | Select the next literal match, wrapping once |
| ⌘⇧R | Reload the Scheme profile and rebuild the Scheme menu |
| ⌘R | Enter literal search and replacement text, then confirm applying to every buffer |
| ⌘A / ⌘X / ⌘C / ⌘V | Select all, cut, copy or paste through AppKit |
| ⌘W / ⌘Q | Close the focused buffer / quit the session |

The **Scheme** menu is populated from the declarations in `init.ss`.
It also exposes moving lines, changing case, selecting a line, trimming
and inserting text. File → Reload Scheme Profile updates declarations.
For a two-buffer check, open two files containing the same word, use ⌘R
and confirm, inspect each with ⌘], then undo with ⌘Z. Use ⌘⌥S to
save all named changes. The discard prompt never saves. The standalone editor has one window,
with no live preview or syntax-aware commenting.

The Scheme loop receives completed AppKit edits and selection changes.
Marked text stays in the view during composition. A committed replacement
becomes a single workspace edit. AppKit's own undo manager is disabled.
The core translates UTF-16 ranges to scalar positions and rejects split
surrogates. Commands and undo compare snapshots, then send
the span between their unchanged prefix and suffix. Initial display, cycling to an unseen buffer,
updates to a different document in another pane and error recovery
synchronize the whole buffer. Views of the same file receive the same
incremental splice. Each NSTextView maintains a full copy for layout.

Run the opt-in test from a logged-in macOS desktop.

```sh
cmake --build --preset daily --target check-emacs-gui
```

This launches a temporary window and posts local AppKit key events.
It exercises input after emoji, simulated marked text and commit, grouped
undo and redo, duplication, selection replacement, save, live opening,
splitting, the buffer picker, profile reload, find, multi-buffer replacement,
focus after prompts, external file conflict, cancelling and confirming
a single-buffer close, completion, untitled Save As and a live shell.
It also navigates Workbench and directory search, transfers text via
private AppKit pasteboards, replaces a yank and undoes both edits.
The 117 steps include a nested three-pane layout, live theme switch,
line number and keyword attribute checks and an IME commit after splitting.
It filters lines, cancels and revisits locations, edits Org tasks
and checks checkbox clicks and undo. The mouse probe verifies the glyph
and hit view, then sends a synthetic event directly to that text view.
Events can target the test process's visible
window even when the app has no system keyboard focus. The test injects marked text directly
through NSTextInputClient. It does not operate a system IME candidate
window or measure physical keyboard latency. A local run logged an
IMKCFRunLoopWakeUpReliable port warning during the simulation. Verify
real input sources before relying on this for extended composition work.

### Full-screen terminal

`out/daily/emacs -nw` starts the editor on a POSIX terminal.
Give UTF-8 paths for any initial buffers, including new files.

| Keys | Operation |
| --- | --- |
| Arrows or C-b / C-f / C-p / C-n | Move by text cluster or logical line |
| C-a / C-e | Start or end of line |
| C-SPC, then move | Extend a selection from the mark |
| C-g / C-l | Cancel selection or prompt / repaint |
| C-s, then RET | Select the next literal match, wrapping once. An empty query repeats. |
| C-x h | Select the entire buffer |
| M-w / C-w / C-k / C-y | Copy / cut / kill to end of line / yank from the session kill ring |
| C-x C-f | Open a path or visit a new file |
| C-x 2 / C-x o / C-x 1 | Split above and below / focus the other pane / keep only this pane |
| C-x C-b | List buffers. Move with arrows or C-p / C-n, select with RET, cancel with C-g |
| C-x b | Cycle to the next buffer |
| C-_ or C-x u / C-x r | Grouped undo / redo across the workspace |
| C-c , R | Reload the Scheme profile without losing edits |
| C-c , h | Show the editing shortcuts |
| C-c , r | Replace across all open buffers after typing yes |
| C-x C-s | Save the current buffer |
| C-x k | Close the focused buffer, except the last one |
| C-x C-c | Exit. Type yes to discard outstanding changes in any buffer. |

Both hosts accept UTF-8 paths relative to the launch directory, absolute
paths and ~/ paths. A new file is created only on save. Reopening a path
focuses the existing buffer, including its unsaved edits. Directory aliases
are resolved while the final filename is kept literal. Adding buffers
preserves undo and redo. Subsequent workspace replacements include the
new buffers. A pending draft still requires
an explicit restart with --recover. Cocoa users migrating from the first
split implementation should use ⌘0 for the other pane. ⌘O now opens files.

See [workspaces](#workspaces-and-window-history) for pane commands.
Closing a buffer releases its lock and asks before discarding unsaved
edits. History retains changes to surviving buffers, including the
surviving part of grouped edits. Undo never reopens a closed buffer.
On Cocoa, ⌘W quits when only one buffer remains. Use ⌘Q to quit all.

For example, search with C-s, type a word and press RET. Cut with C-w,
switch buffers with C-x b and insert with C-y. Save both with C-x s. The asterisk marks a revision different from the last save.
Bracketed paste inserts one undoable edit, including literal control bytes.
Regular printable bytes arriving in a single read may also share one undo
step. Undo and redo retain at most 64 groups.

The viewport renders visible slices and updates changed rows. Long lines
scroll horizontally at point. Widths use the core VT scalar tables and
four-column tabs. Motion and deletion handle common combining marks and
the core emoji sequence table. Vertical movement uses display columns
with a scalar fallback beyond 8,192 columns. Unusually long clusters,
bidi and terminal-specific widths can still disagree with the display.
The terminal accepts committed IME text from the host terminal. It has
no graphical candidate window, system clipboard or review screen.
The terminal supplies one copy for duplicate and prompts for a missing comment prefix.

Save writes a temporary sibling. New paths use exclusive creation. For
existing paths the writer requires an owned, owner-writable regular file
with one link. It checks the previously loaded bytes and path identity
before renaming, preserves permissions and copies ACLs and extended
attributes on macOS. Linux rejects extended attributes. Concurrent writers
can still race between the final check and rename. Keep a separate backup
for important files. A failed save leaves the in-memory changes available.

With Python 3 available, `core.chez-tty` sends PTY input, verifies saved
bytes and checks terminal restoration. Set `EMACS_CHEZ_TTY_BENCH=1` and
run `ctest --test-dir out/chez-only -V -R '^core.chez-tty$'` to include
the input benchmark. On Apple Silicon, after ten warmups, 100 single-byte
appends gave these p50 / p95 timings in milliseconds.

| Standalone build | 16 characters | 1,000,000 characters |
| --- | --- | --- |
| Draft checkpoints | 0.031 / 0.038 | 0.033 / 0.047 |
| Profile reload | 0.025 / 0.035 | 0.026 / 0.036 |
| Live buffer management | 0.032 / 0.043 | 0.028 / 0.030 |
| Shared pane support, single view | 0.032 / 0.047 | 0.031 / 0.036 |
| Shared pane support, two views | unmeasured | 0.037 / 0.042 |
| Modes and narrowing, single view | 0.031 / 0.035 | 0.031 / 0.035 |
| Modes and narrowing, two views | unmeasured | 0.037 / 0.044 |
| Modes and narrowing, last 32 characters visible initially | unmeasured | 0.033 / 0.041 |

Runs vary with system load. This measures the PTY write
through receipt of the final cursor-show sequence at 90 by 12 cells.
These short bursts exclude draft writes, terminal rendering and display latency.

### Editing code without Elisp

Rebuild both native modules after updating this checkout. The text FFI now
separates visible reads from persistence. Existing personal profiles can
keep their command handlers. To adopt the mode rules, import `(cf hooks)`
and copy the editor-mode! declarations from scheme/init.ss before
profile-serve. The bundled profile includes Scheme, Elisp, C-family,
Python, shell, Ruby, JavaScript, Go, Rust and Swift rules among others.
The standalone hosts use file suffixes. Language servers require an
explicit [connect command](#language-tools).

| Terminal | Cocoa | Action |
| --- | --- | --- |
| C-x n n | ⌘J | Narrow this buffer to a nonempty selection |
| C-x n w | ⌘K | Widen to the entire file |
| C-c , / | ⌘/ | Toggle line comments using the mode prefix, prompting when absent |
| C-c , e | ⌘E | Select the innermost Scheme list, repeat to expand |
| C-c , w | Scheme → wrap-form | Wrap selection in parentheses or insert an empty pair |
| C-c , S | Scheme → splice-form | Remove the enclosing Scheme list delimiters |
| C-c , > or < | Scheme → shift-right or shift-left | Shift current or selected lines one level |
| TAB | TAB | In code, insert spaces to the next scalar column stop or indent selected lines |
| RET | Return | In code, copy leading whitespace and adjust for the current line |

For example, in a .ss file search for a symbol in a nested expression.
Select its enclosing form, narrow, wrap it, then insert a function name
inside the new pair. Undo and redo the change. Save while narrowed, widen
and check the surrounding code. The PTY suite runs this workflow on a
copy of the editor's own hooks library and imports it in a new process.

Narrowing affects all panes of the buffer. Point, mark, line numbers,
select-all, searches and command offsets become relative to the visible
text. Each buffer contributes only its own visible portion to a workspace
replacement. Save, save hooks and recovery drafts always see the full file.
Narrowing creates no edit and does not mark a file dirty. Repeated narrowing
restricts further. Widen restores the whole file. Undo within a restriction
keeps it. Crossing its boundary on a changed document widens the buffer.
Undo in an unrelated file keeps the current restriction. Recovery starts with the entire file visible.

Scheme form selection understands () and [], escaped strings, vertical-bar
identifiers, character literals, line comments and nested block comments.
It starts at the visible beginning. Datum comments (#;) stop a structural
operation. Quoting and vector prefixes outside delimiters are not included.
Splicing is a lexical edit and can change meaning. Review before saving.
Indentation uses a line-local heuristic, including Scheme delimiter balance
and Python colons. It cannot infer multiline lexical state, hanging
alignment or a language's complete grammar. Paste remains literal.

### Reloading standalone commands

The embedded editor discovers a personal profile automatically. For the
module build, or to select a particular copy, run

```sh
CHEZ_EDITOR_PROFILE="$HOME/.config/emacs/init.ss" scheme/run tty notes.txt
```

Keep insert-text and find-next with one string parameter each. The names
gui-edit, tty-erase and the built-in coding command names in
[cf/coding.sls](cf/coding.sls) are reserved. Edit the command declarations passed
to profile-serve. The hosts consume those commands and their key vectors.
Full Emacs preferences and the separate bindings vector are ignored.
The terminal reads nested suffixes under C-c, C-x, M-g and M-s.
R, h and z are built in. The [Workbench packages](#workbench-packages-in-scheme)
also have dedicated key sequences. Cocoa maps simple s- keys and s-RET
and lists commands in its menu.

Save the profile and use C-c , R or ⌘⇧R. The editor evaluates top-level
definitions in a fresh environment and checks command names, signatures
and argument declarations before replacing handlers. A load error keeps
the previous commands. Buffers, undo, drafts and panes survive reload.
Profiles run with your permissions. Side effects from trusted Scheme code
cannot be rolled back. Restart to pick up changes in imported libraries.

### Standalone mode rules and command hooks

Add declarations before profile-serve. Reload with C-c , R or ⌘⇧R.
These examples use the same (cf hooks) import as the file hooks below.

```scheme
(editor-mode! 'python '(".py" ".pyi") "#" 4)
(editor-mode! 'project '(".build") "//" 2)

(command-hook! 'before-command
  (lambda (name path point)
    (when (and (eq? (mode-name (current-edit-mode)) 'project)
               (equal? name "trim"))
      (error 'project "Keep significant trailing whitespace"))))
```

The last matching suffix wins, case-insensitively. Use #f to prompt for
the comment prefix and 0 to leave Return and Tab on the ordinary text
path. The allowed width is 0–16. Rules take effect in already open files.
Use mode-name, mode-comment and mode-indent on (current-edit-mode) inside
a command or file hook. A workspace command runs with the focused mode.

Both before-command and after-command receive a command name, the focused
file path and a zero-based point relative to the accessible range.
After-command observes the result point after validation but before
publication. Throwing from either hook cancels the whole command and
preserves redo. Hook side effects outside the editor cannot be undone.
One workspace command fires each hook once, regardless of buffer count.
These events cover dispatched Scheme commands. Direct host navigation,
narrowing, history and recovery do not dispatch them. File I/O has its
own events. Terminal typing uses insert-text, Cocoa input uses gui-edit.
Avoid slow work in hooks on this path. A failed profile reload keeps
the previous mode rules, commands, hooks and position preference together.

See [implementation experiments](EDITING-NOTES.md) for the range model,
failure cases and repeatable measurements.

### File hooks and remembered positions

The standalone profile imports `(cf hooks)`. For a personal copy of an
older profile, add that import and place the following declarations
before `profile-serve`. The first line enables the equivalent of the
Workbench `save-place-mode` preference. The optional check illustrates
how to reject a save without changing the buffer.

```scheme
(remember-positions! #t)
(file-hook! 'before-save
  (lambda (path text)
    (when (and (equal? (path-last path) "notes.txt")
               (zero? (string-length text)))
      (error 'notes "Refusing to save empty notes"))))
```

| Event | Second argument after path | When it runs |
| --- | --- | --- |
| visit | Disk text or #f for a new file | Once before adding a buffer, before draft recovery |
| mode-activated | `visit`, `reload` or `save-as` | Validate the destination mode using `(current-edit-mode)` before accepting it |
| before-save | Proposed text | Before the guarded file write |
| after-save | Saved text | After the file and saved revision are updated and draft cleanup succeeds |
| before-close | Boolean indicating unsaved edits | After any discard confirmation, before removing a buffer |

Hooks run synchronously in registration order. Paths and text are
immutable. Raise an error to stop a visit, save or close. An after-save
error leaves the file saved. Quitting checks all before-close hooks before
clearing drafts. Reopening a path that is already loaded only changes
focus. Hooks are per buffer, including when that buffer has two panes.
Reload replaces the complete hook list and position preference together
with the commands. A failed reload preserves the previous set. The full
Emacs and line-oriented hosts ignore these standalone registrations.

On clean buffer close or normal exit, the bundled profile stores the
focused scalar offset and the disk content digest in a private `point`
file beside the draft. Reopening restores point only for matching content.
Corrupt or inaccessible position records are ignored. Discarding edits
does not replace the previous position. Use `(remember-positions! #f)`
to stop reading and writing positions without disabling draft recovery.
Existing records remain on disk.

### Recovering standalone sessions

Both tty and gui write plaintext UTF-8 drafts under ~/.chez-editor by
default. Set CHEZ_EDITOR_STATE to an absolute private directory with
an existing parent, or to off to disable drafts, position storage, recent
files and session locking.
Use off before opening sensitive files if local plaintext copies are
unacceptable. Each path gets a private directory and an advisory lock.
Another standalone session using the same state root and path will refuse
to open it. Empty directories can remain after exit.

After a crash, start either host with the same paths. A pending draft
stops startup and prints its location. To load pending drafts as unsaved
edits, use the following command or substitute gui for tty.

```sh
scheme/run tty --recover notes.txt second.txt
```

Recovery adds one undo step per recovered buffer. Save recovered changes after review.
A changed disk version blocks restoration. Move the reported .draft file
to a separate path and open it alongside the disk file to compare.
Saving, returning to the saved revision at a checkpoint, or explicitly
discarding edits clears corresponding drafts.

Checks run on idle events at least 400 ms apart, or after about three
seconds of continuous input. Only changed revisions are serialized.
Writes are synchronous and per file. Large drafts can pause input.
An interruption can lose recent edits or leave a partial set of drafts
and temporary siblings. Modal dialogs and ongoing IME composition can
delay checkpoints. Undo history, selection and layout are not persisted.
The PTY test kills subprocesses and checks recovery, including an empty
replacement, a new file, competing opens and external changes.

### Line-oriented host

```sh
scheme/run native one.txt two.txt
```

Start with local UTF-8 files. Omit file arguments for one empty buffer.
The prompt shows the zero-based buffer slot, point and mark. Enter
one command per line. Example with two files containing `alpha` follows.

```scheme
(trim)
(duplicate 1)
(replace "alpha" "beta")
(show 1)
(undo)
(redo)
(switch 1)
(goto-line 1)
(insert-text "Title: ")
(show)
(write-new "two-edited.txt")
(write-new "one-edited.txt" 0)
(quit)
```

Use `(help)` for Scheme command names. Supply arguments explicitly,
including a literal prefix for `(comment "//")`. Replacement applies
to all open buffers immediately in memory. Save individual outputs
under unused names. Existing files are never overwritten. EOF and
`(quit)` discard unsaved edits. The line host has no live preview,
automatic recovery, graphical windows, keymap or input method.

[cf/native.sls](cf/native.sls) invokes the same handlers in process.
Each command forks private C++ buffers from shared snapshots. Every
slot must submit and the result must validate before publication.
The workspace keeps 64 grouped undo frames. Stale views and operations
after session teardown are rejected. Run on one writer thread and use
`call-with-editor` to scope all native handles. The independent adapter
implements range reads, line queries, point, edits, copies, original
source slices and submission. Window, file and process grants remain
specific to the Emacs host.

## Add Scheme to an existing Lisp session

Run this fork and use `M-x load-file` on the checkout's `scheme/daily.el`.
It loads trusted local code, starts one shared worker, and enables shortcuts
in text and programming modes. The mode line shows **Chez**. This
compatibility profile shadows Workbench EAT on C-c e in those buffers.
A trusted worker has the same OS permissions as the editor. Pick a checkout you own.

For persistent use load it **after** Workbench sets up its macOS keys.

```elisp
(load-file (expand-file-name
            "~/Developer/oss/editor/emacs/scheme/daily.el"))
```

The loader tries the checkout's local Chez 10.4.1 before PATH. Set
`cf-emacs-chez-program` to an absolute executable path before loading if
needed. Older fork builds missing the service libraries can use the
checkout's Lisp sources through this loader. Native snapshot and process
primitives are still required.

Use `M-x chez-edit-mode` for one buffer or `M-x global-chez-edit-mode`
to toggle across buffers. Disabling restores the underlying bindings.
`M-x chez-edit-stop` releases the worker. Explicit commands can start it
again. To remove the setup, delete the load form and restart.

## Elisp host keyboard workflow

| Both front ends | Cocoa | What happens |
| --- | --- | --- |
| C-c e d | ⌘D | Duplicate the active selection or logical line and follow the copy. A numeric prefix chooses 1–100 copies. |
| C-c e / | ⌘/ | Toggle the line prefix on nonblank lines touched by the selection or on this line. |
| C-c e g | ⌘L | Read a one-based logical line number or use a numeric prefix. |
| C-c e l | | Select this line including its terminator. |
| C-c e u / C-c e c | | Uppercase / lowercase the selection or this line. |
| C-c e s | | Select the next literal match, wrapping once. |
| C-c e t | | Trim trailing whitespace throughout the accessible buffer. |
| C-c e r | | Review a case-sensitive literal replacement. C-u applies immediately. |
| C-c e z | | Reverse the last unchanged workspace group from a changed buffer. |
| C-c e R | | Start a fresh worker and check its command names before switching. |

Try two text buffers containing `alpha`. In the first press **C-c e t**
then **C-c e d**. Press **C-c e r**, enter `alpha`, enter `beta`, choose
the second buffer, then press RET at the empty buffer prompt. The current
buffer always participates. Choose up to 15 more distinct text stores.
An active selection supplies the default search string. Search covers all
accessible text in each buffer, respecting narrowing. Matches do not overlap.
An empty replacement deletes matches.

The summary shows total matches and net edit spans per buffer. Adjacent
matches can merge. Use RET on a changed row to inspect, **a** in the
summary to apply all, or **q** to discard. Modified source versions
invalidate the review. No file is saved. Try **C-c e z** before any
further edits. Ordinary undo remains per buffer, and editing a member
invalidates the shared inverse. Save normally with C-x C-s or ⌘S.

## Elisp host migration and limits

Workbench's `duplicate-line`, `comment-line` and `workbench-goto-line`
keep their original definitions. ⌘L jumps within narrowing without
Consult's live preview. Keep Consult on that key if desired. For example,
after loading the mode use the following forms.

```elisp
(keymap-unset chez-edit-mode-map "s-l" t)
(add-hook 'emacs-lisp-mode-hook
          (lambda () (setq-local chez-edit-line-prefix ";;")))
```

The default prefix comes from `comment-start` for line-comment modes.
Block comments, syntax-aware commenting, IME composition, ordinary typing,
clipboard, project navigation and saving stay with Emacs. Case conversion
accepts up to 8192 characters per selection or line. The transport caps
frames at 65536 bytes. Replacement scans 8192 characters at a time and
keeps matching ranges in memory. Large or dense edits may take time.
Commands wait for completion so subsequent keys see the committed text.
C-g during the wait cancels the worker. The next command starts fresh.
`cf-emacs-chez-timeout` defaults to 15 seconds. Failed commands are never
replayed. A failed reload retains the previous worker. Reload validates
declarations. Run tests after changing handler semantics.

Existing one-argument `peer-serve` handlers and the separate
`scheme/load.el` command installer still work. Daily commands use
two-argument handlers in `cf/daily.sls`. Views carry zero-based character
offsets from the accessible start. Argument zero is the active mark or
`#f`. Remaining arguments come from the Lisp interactive wrapper. Submit
each private branch once. Return `#(point mark 0)` using final offsets
and `#()` for an inactive mark, an empty vector for normal marker behavior,
or `#(matches)` for replacement. Add a declaration in Scheme for a new shortcut.
C-c e R reloads Scheme and resets its state.

## Elisp host verification on Apple Silicon

The Elisp terminal and Cocoa builds each passed CTest groups
`core.buffer`, `core.snapshot`, `core.vt`, `core.chez-native`, `core.chez-tty`,
`editor.scheme-init`,
`editor.bytecode`, `editor.snapshot`, `editor.snapshot-edits`,
`editor.snapshot-io`, `editor.peer`, `editor.peer-pipe`, `editor.workspace`,
`editor.services` and `editor.chez`. Set `EMACS_TEST_CHEZ` to the executable
when running the legacy integration suite without a configured Chez.
Configure `EMACS_CHEZ_EXECUTABLE` to register the Chez tests.
The daily ERT workflow
uses real minibuffer input via keyboard macros, applies a two-buffer
review, and reverses it.

For keyboard smoke tests start an isolated build with `-Q --no-splash`
and absolute paths. On the terminal load `scheme/daily.el` and
`test/core/chez-keys.el`, then type C-c e d, C-c e /, C-c e g 1 RET within
ten seconds. On Cocoa also load `libcocoa_input_probe.so` first. It queues
local AppKit key events automatically. The test checks text and point
after each command and exits zero on success. Verified with PTY input
and with Workbench's macOS key mode enabled in Cocoa on v1. For
the Scheme startup test omit daily.el, use `--scheme-init` with init.ss,
and substitute C-c , for C-c e. Both builds passed with temporary
early-init.el and init.el files that would exit immediately if loaded.
These tests do not measure physical latency or subjective responsiveness.

Run the following from the checkout, substituting elisp-terminal or elisp-cocoa.

```sh
scheme/run elisp-terminal --batch \
  -l test/core/chez-daily-bench.el -f chez-daily-bench
```

Local batch measurements in milliseconds, p50 / p95. Timings include
dispatch and commit, excluding buffer setup, prompts and redisplay.

| Workload | Samples | Terminal | Release Cocoa |
| --- | ---: | ---: | ---: |
| Reload | 10 | 53.773 / 56.954 | 52.786 / 56.603 |
| Duplicate a short Unicode line | 200 | 0.142 / 0.194 | 0.144 / 0.182 |
| Replace one match after 100,000 characters | 30 | 1.235 / 5.159 | 1.243 / 5.632 |
