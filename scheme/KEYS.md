# Movement and editing keys

`C-` means Control. In a terminal, `M-f` means Meta-f or Escape followed
by f. Modified arrows require a terminal that sends xterm-style sequences.
In Cocoa, either Option key acts as Meta for bound keys. Unbound
combinations still go to the input source. ⌥S and ⌥G start the `M-s` and `M-g`
prefixes. To run a named command use `M-x` (⌥X on Cocoa) or ⌘⇧P.
Use `M-X` for mode-specific commands. Pause after a prefix such as
`C-x p` for which-key hints. Press `?` to search the entire prefix.
Use `F1` in place of `C-h` for Help, including `F1 m` for the current
mode, `F1 k` to inspect a binding and `F1 i` for the Info directory.

See the [GNU key inventory](GNU-KEYS.md) for individual commands and
the [editor comparison](EDITOR-COMPARISON.md) for workflow differences.

### Win32 and GTK

Use Alt for Meta. The same program starts in a terminal with `-nw`.
See [desktop editing](DAILY.md#win32-and-gtk) for mouse and menu actions.

| Action | Win32 and GTK |
| --- | --- |
| Commands / evaluate Scheme | Alt+X / Alt+: |
| Open / save / save as | Ctrl+O / Ctrl+S / Ctrl+Shift+S |
| New buffer / close buffer | Ctrl+Shift+N / C-x k or Ctrl+W without a mark |
| Next / previous buffer | Ctrl+Tab / Ctrl+Shift+Tab |
| Find / select all | Ctrl+Shift+F / Ctrl+Shift+A |
| Undo / redo | Ctrl+Z / Ctrl+Shift+Z |
| Cut / copy / paste | Shift+Delete / Ctrl+Insert / Ctrl+V |
| Kill region / save to kill ring / yank / browse | C-w with a mark / M-w / C-y / M-y |
| Split below / right / select next pane | C-x 2 / C-x 3 / C-x o |
| Close pane / keep only current pane | C-x 0 / C-x 1 |
| Balance / undo layout / redo layout | C-c w b / C-c w u / C-c w r |
| Workbench / full-screen terminal / Scheme REPL | C-c W / C-c t / C-c z z |
| Terminal in another pane / new independent shell | C-x 4 t / C-u C-x 4 t |
| Return from a terminal buffer / redraw shell | C-c C-z / C-c C-l |
| Zoom in / out / reset | Ctrl+plus / Ctrl+minus / Ctrl+0 |

Ctrl+C copies text selected with the mouse, Shift and the arrow keys,
or Ctrl+Shift+A. Use `C-SPC` followed by motion, `C-x h` or a command
such as `markdown-mark-subtree` to keep `C-c` available as a prefix
while the region is active. Ctrl+Insert copies either kind of selection.
Ctrl+V reads the system clipboard. `C-y` reads the editor's kill ring.
Use the Edit menu for both sets of commands.

Prefix arguments work here too. Try Ctrl+U 3 A to insert three letters,
Alt+3 Alt+F to advance three words, or Ctrl+U 2 Ctrl+X U to undo twice.
Ctrl+G cancels the count. Ctrl+Shift+U still starts GTK Unicode input.

### Terminal and Cocoa

| Action | Terminal | Cocoa |
| --- | --- | --- |
| Offline manuals / editor manual | C-h i / C-h r | C-h i / C-h r |
| Contextual Org manual | C-c C-x I | C-c C-x I |
| Switch or create by name | C-x b | C-x b or ⌘B |
| Toggle macOS full screen | | ⌃⌘F or Globe-F |
| Show or hide project terminal | C-c t / C-] | ⌘4 |
| Select and copy terminal output | Host terminal selection | Drag, then ⌘C |
| Switch or create in another window | C-x 4 b | C-x 4 b |
| Clone an indirect buffer in another window | C-x 4 c | C-x 4 c |
| Revert from disk | C-x x g | C-x x g |
| Increase, decrease or reset type size | C-x + / C-x - / M-x text-scale-reset | C-x C-+ / C-x C-- / C-x C-0 |
| Return to the most recently used buffer | C-x b RET | C-x b RET |
| Cycle between buffers | C-x ← / C-x → | C-x ← / C-x → |
| Ibuffer / quick picker | C-x C-b / C-c w l | C-x C-b / C-c w l |
| Replace visited file | C-x C-v | C-x C-v |
| Choose encoding for open / reload / save | C-x RET C-f / r / f | C-x RET C-f / r / f |
| New frame / next frame | C-x 5 2 / C-x 5 o | C-x 5 2 / C-x 5 o |
| Close frame / close others | C-x 5 0 / C-x 5 1 | C-x 5 0 / C-x 5 1 |
| Visit file / buffer in a new frame | C-x 5 f / C-x 5 b | C-x 5 f / C-x 5 b |
| Finish a waiting client's file | C-x # | C-x # |
| Select a major mode | M-x org-mode, c-mode, c++-mode, etc. | ⌥X or the Modes menu |
| Restore automatic mode selection | M-x normal-mode | ⌥X normal-mode |
| Reindent C family, Scheme, Racket, Dune or OCaml lines | TAB or C-M-\ | TAB or ⌃⌥\ |
| Add or visit a comment, or toggle the exact region | M-; | ⌥; |
| [Toggle complete lines](DAILY.md#comment-commands) | C-x C-; | C-x C-; |
| Kill the comment on this line without a selection | C-u M-; | C-u ⌥; |
| Comment the region in C family modes | C-c C-c | C-c C-c |
| Move to a word start or end | M-← / M-→ or M-b / M-f | ⌥B / ⌥F or ⌥← / ⌥→ |
| Move to a paragraph start or end | M-{ / M-} or M-↑ / M-↓ | ⌥⇧[ / ⌥⇧] or ⌥↑ / ⌥↓ |
| Extend by word or paragraph | Meta + Shift + arrow | ⌥⇧ + arrow |
| Extend by character or line | Shift + arrow | ⇧ + arrow |
| Beginning or end of accessible text | M-< / M-> | ⌥⇧, / ⌥⇧. or ⌘↑ / ⌘↓ |
| Advance the mark by a word | M-@ | `mark-word` |
| Swap the moving end and anchor | C-x C-x | C-x C-x |
| Select sentence or paragraph | C-c , . / C-c , a | C-c , . / C-c , a |
| Cut forward or backward by word | M-d / M-Backspace | `kill-word` / `backward-kill-word` |
| Transpose neighboring words | M-t | `transpose-words` |
| Undo and redo | C-x u / C-M-_ | ⌘Z / ⌘⇧Z or C-x u / C-M-_ |

In ordinary documents on Cocoa, GTK, Win32 and the terminal, Home and End
move to the beginning and end of the logical line. Ctrl+Home and Ctrl+End
move to the beginning and end of accessible text, respecting narrowing.
Add Shift to extend the selection. Cocoa previously scrolled the viewport
without moving point. The Scheme key names are `home`, `end`, `S-home`,
`S-end`, `C-home`, `C-end`, `C-S-home` and `C-S-end`. A terminal must
send distinct sequences for the modified keys. Org's `org-special-ctrl-a/e`
still controls its own `C-a` and `C-e` bindings.

On Win32, GTK and terminals that send modified cursor keys, Ctrl with
Left or Right moves by word. Ctrl with Up or Down moves by paragraph.
Add Shift to extend the selection. Ctrl+Delete and Ctrl+Backspace cut a word.
Ctrl+Meta with Left or Right steps over expressions. Ctrl+Meta with
Up or Down leaves or enters a list. Major modes can override these
bindings. In Org, Ctrl+Shift with Left or Right changes TODO workflows.

## Additional GNU editing keys

| Keys | Effect |
| --- | --- |
| `C-l` | Cycle the current line through center, top and bottom without moving point. A numeric prefix specifies a row. |
| `M-g g`, `M-g M-g` | Go to a line. |
| `M-g c`, `M-g TAB` | Go to a one-based character position or a zero-based display column. Supply a prefix to skip the prompt. |
| `C-x 8 RET` | Insert a hexadecimal Unicode scalar, e.g. `U+4E2D`. A numeric prefix repeats it. |
| `M-(` | Insert parentheses, wrap the region or wrap a prefix count of expressions. |
| `C-x DEL`, `C-M-w` | Kill the previous sentence, or append the next kill to the previous one. |
| `C-x TAB` | Shift nonblank lines in the region by a signed number of columns. Supply a prefix or enter the number when prompted. |
| `C-x [`, `C-x ]` | Go to the previous or next page delimiter (form feed at the start of a line). |
| `C-x C-p`, `C-x n p`, `C-x n w` | Mark the page, narrow to it or widen. |
| `C-x 4 f`, `C-x 4 C-f`, `C-x 4 r` | Visit a file in another pane, read-only with `r`. |
| `C-x 4 d`, `C-x 4 C-j` | Open Dired in another pane or locate the current file there. |
| `C-x O`, `C-x o` | Select the previous or next pane. |
| `M-x windmove-left`, `windmove-right`, `windmove-up`, `windmove-down` | Focus the adjacent pane. In Evil Normal state use `C-w h/l/k/j`. |
| `C-x x i`, `C-x x r` | Insert another buffer's accessible text, or visit a file read-only in this pane. `C-x C-r` retains Consult recent files. |
| `M-&`, `M-\|` | Run a background shell command or send the region to a shell command. `C-u M-\|` replaces the unchanged selection with successful output. |

Existing profiles inherit the keys unless they override them. To use GNU's
read-only shortcut and document-wide Home/End in a personal `init.scm`, put
these overrides after `(editor-defaults!)` and before `profile-serve`.
This replaces the corresponding Elisp `global-set-key` calls.

```scheme
(import (only (cf extensions) global-set-key!))
(global-set-key! "C-x C-r" 'find-file-read-only)
(global-set-key! "home" 'beginning-of-buffer)
(global-set-key! "end" 'end-of-buffer)
```

## Experimental Evil mode

`M-x evil-mode` toggles modal editing across editable buffers.
`M-x evil-mixed-mode` keeps Emacs shortcuts while typing in Insert.
`M-x evil-local-mode` changes just the current buffer. `C-z` switches
to Emacs state (`[E]`) and back. The mode line shows
`[N]` Normal, `[I]` Insert, `[R]` Replace, `[V]` Visual or `[O]` Operator-Pending.
Use `R` to overwrite, `C-o` and `TAB` to retrace jumps, `i`
to type and Escape or `C-g` to return to Normal. See the [Evil guide](EVIL.md)
for key sequences, profile settings, upstream comparisons and gaps.

## Shared editing commands

| Keys | Effect |
| --- | --- |
| C-f / C-b, C-n / C-p | Move by grapheme or visible line. Cocoa tracks screen position across wraps. |
| C-a / C-e, M-m | Beginning of line, end of line, first nonblank character |
| C-v / M-v | Scroll one screen forward or backward |
| C-M-v / C-M-S-v | Scroll the other window forward or back, with a prefix by lines |
| C-u 3 C-f, M-3 M-f | Move three characters or three words |
| C-u C-u, M-- | Supply a count of sixteen or a negative argument |
| C-SPC, C-x C-x, C-u C-SPC | Set the mark, exchange point and mark, revisit an earlier mark |
| C-x h | Mark the entire accessible buffer with point at the start |
| C-x n n / C-x n w | Narrow to the selected region or widen. The selection stays active until C-g. |
| C-s / C-r | Start or repeat a forward or backward incremental search |
| C-s RET / C-r RET | Enter the whole query before starting the search |
| RET / C-j in search | Resume after the match (before it for reverse search) / keep the match selected |
| C-g in search | Remove a failing suffix, or cancel a successful search and restore folds and point |
| M-% / M-x replace-string | Confirm individual changes / replace all from point or within the active region |
| C-k, M-d, M-DEL, C-w | Kill to line end, forward word, backward word, or region. Consecutive kills combine. |
| M-x tabify, M-x untabify | Convert spaces and tabs at eight-column stops in the region or buffer |
| M-x indent-bars-mode | Toggle [indentation guides](EXTENSIONS.md#indentation-guides) in this buffer |
| M-x whitespace-mode, M-x whitespace-toggle-options | [Show whitespace or change the visible styles](DAILY.md#whitespace) |
| M-x whitespace-newline-mode | Show a return mark at each line break |
| M-x toggle-trailing-whitespace | Mark trailing spaces and tabs except at point |
| M-x whitespace-cleanup, M-x delete-trailing-whitespace | [Normalize indentation and trim line ends, or trim only](DAILY.md#whitespace) |
| Ctrl-Shift-Backspace (`C-S-DEL`) | Cut the entire visible line including its newline. Use `M-x kill-whole-line` if the terminal drops the modifiers. |
| M-w, C-y, M-y | Copy the region, yank, or browse the kill ring |
| M-u / M-l / M-c, C-x C-u / C-x C-l | Uppercase, lowercase or capitalize words, or change case in the region |
| C-o, C-t, M-SPC, C-x C-o | Open a line, transpose characters, normalize horizontal space, delete blank lines |
| C-q TAB, C-q 1 0 1 | Insert one literal tab or octal character 101 (A) |
| C-x C-q | Toggle read-only status for this buffer |

Press C-g to discard a pending count. C-u alone supplies four.
M-x accepts a leading count on commands that support it, for example
M-x 3 forward-char RET or M-x -2 forward-char RET.
Bracketed paste bypasses pairing and indentation.
In terminal prompts, filters and file names, use the mouse, arrows,
`C-a`, `C-e`, `C-b`, `C-f`, `M-b` or `M-f` to move. `C-k` cuts the rest,
`C-w` or Meta-Backspace cuts the previous word, `C-y` inserts the last
kill and `C-u` clears the field. In the file prompt, Meta-Backspace
at the end still removes a path component.
In `M-%` press `y` or Space to replace, `n` or Delete to skip, `!` for the
rest, `.` for this one and stop, or `q` to finish. Undo with `C-x u`.

**Try it.** Start at the beginning of `one two three`. Move one word
right, extend one word right, press `C-x C-x`, then extend one word left.
Typing `X` replaces the first two words and leaves `X three`. Undo once
to restore the text and selection. Clear the mark with `C-g`. Movement
and selection alone preserve the redo history.

Word commands keep combining accents with their base letters. By default
an apostrophe stays inside a word in text, Markdown and Org. An underscore
separates words except in Markdown. Han and Latin text have separate
word boundaries.

Use `M-x subword-mode` (`C-c C-w` in C-family modes) to move by parts
of `parseHTTPServer`. The mode line adds a comma. `M-x superword-mode`
adds `²` and treats `snake_case`, Scheme's `list->vector` and OCaml's
`read_file'` as whole words. Enabling either mode disables the other.
These boundaries apply to movement, selection, word kills, case changes
and transposition. Use `forward-symbol` or `backward-symbol` for a
single symbol motion. `upcase-dwim`, `downcase-dwim` and `capitalize-dwim`
act on the region when active, otherwise on words.

Paragraphs stop at blank lines, Markdown ATX headings and Org headings.
The sentence selector recognizes adjacent Chinese sentences and closing
quotes. Sentence and paragraph selection share the focus highlighter's
scan budget of 96 lines and 4,096 characters in each direction. On a
blank line or oversized block, use Shift + Meta + arrow to extend manually.

## [Live Scheme and Help](EXTENSIONS.md)

| Action | Terminal and Cocoa |
| --- | --- |
| Start or resume the [editing tutorial](WORKBENCH.md#editing-tutorial) | C-h t / F1 t / C-c W h |
| Inspect a key without executing it | C-h k followed by the key |
| Inspect modes, command, variable or command keys | C-h m / f / v / w |
| Show a signature or the [full documentation at point](DAILY.md#eldoc) | M-x eldoc-print-current-symbol-info / eldoc-doc-buffer |
| Inspect the Unicode scalar at point and its Cocoa font | C-x = or M-x describe-char |
| Evaluate trusted Scheme in this editor | M-: or C-c z : |
| Open the Scheme lesson or personal init file | C-c W l / C-c W i |
| Preview settings or recover the previous [working source](EXTENSIONS.md#learn-scheme) | C-c z p / C-c z u |
| Current definition or live interaction buffer | C-M-x or M-x ielm, then C-j |
| Last top-level form, region, accessible buffer | C-x C-e / C-c z R / C-c z B |
| Load an extension or reload the profile | C-c z L / C-c , R |
| List, load, reload or unload [local packages](EXTENSIONS.md#local-scheme-packages) | M-x list-packages / load-package / reload-package / unload-package |
| Local line numbers, relative numbers, syntax | C-c ; n / R / s |
| Close document or quit | C-x k / C-x C-c |

## Navigation pages

Use `M-x imenu` to pick a definition or heading. `M-g i` works with or
without Consult. With Consult, `M-g I` also searches other open buffers.
Load **imenu-list** from `M-x list-packages` for a file outline.
Run `M-x imenu-list`, then use `n` / `p` to move, `o` to show the source,
Return to jump, `g` to refresh or `q` to close.
See [custom indexes](EXTENSIONS.md#imenu-indexes) for profile settings.
In XML, load **nxml-tools** to [wrap, rename and select elements](DAILY.md#xml-elements).
Use `M-x which-function` to see the current name or
[`M-x which-function-mode`](EXTENSIONS.md#which-function) to keep it visible.

| Action | Terminal | Cocoa |
| --- | --- | --- |
| Toggle project tree, choose entry | C-c ; B / C-c ; j | C-; B / C-; j |
| Reveal the current file in the sidebar | C-c ; l | C-; l |
| Magit status or dispatch | C-x g / C-x M-g | C-x g / C-x M-g |
| Review hunks from Magit status | h | h |
| Stage / unstage a hunk, toggle context | s / u / C | s / u / C |
| Projectile files, buffers, projects | C-c p f / b / p | C-c p f / b / p |
| Open Workbench | C-c W or C-c ; w | ⌘⇧W or C-; w |
| [Complete a filename or directory](DAILY.md#opening-files-and-directories) | C-x C-f | C-x C-f or ⌘O |
| Choose a local or native remote directory | C-x d | C-x d |
| Locate the current file in Dired | C-x C-j | ⌘⇧J |
| Find a document, page or recent file | C-c b | ⌘⇧B |

The read-only Workbench buffer arranges shortcuts in up to four columns.
Tab and Shift-Tab move between targets in reading order, as do ↓ and ↑.
Click a target or press Return to open it. Use `b` to switch buffers and
`q` or `C-g` to return to the document. After resizing a pane, press `g`
to refresh the lists and fit the shortcuts to its new width.
In a prompt `C-g` cancels just that prompt.

- **Workbench** shows the actions enabled in your profile. Press `f`
  for Find file, `d` for Dired, `p` for project files (Find file outside
  a project), `s` to reuse or create an untitled buffer, `t` for the
  terminal or `m` for Git. Use `a` for agenda, `c` for capture and `n`
  for configured notes. Use `l` to learn Scheme and `i` to edit your profile.
  `/` searches actions, buffers, projects and history.
- **Dired** is a read-only buffer per directory. Ordinary motion and
  search work. `n`/`p` move between names, `^` lists the parent, Return
  or `f` opens, `o` opens in the other pane and Tab
  expands a local directory. `/` jumps to a match, `l` limits the listing
  and `L` clears that filter. Use `s` to sort and `(` to see permissions.
  Use `m`/`u` to mark/unmark files, `*` to mark all visible files, `t`
  to invert marks, `U` to clear. In local directories, `N` creates a file,
  `C` copies, `R` moves and `D` trashes the selection. `C-x C-q` edits
  names, `M` changes permissions, `Z` handles gzip. Use `d` then `x` to
  trash files, `z` to undo a rename batch or trash. `q` shows the previous
  buffer. `?` lists
  [directory actions](WORKBENCH.md#files-and-git).

- Terminal mouse reporting is on by default. Click to position, drag
  or Shift-click to select, and use the wheel to scroll a pane. Double-click
  for a word, triple-click for a line or middle-click to yank. Click a
  checkbox, a sidebar item, a Dired entry or a completion to activate it.
  Toggle with `M-x xterm-mouse-mode`. Many terminal emulators reserve
  Shift-drag for their own selection.
- In Org, use `C-c ^` on a heading to sort its children, on a list item
  to sort the list or inside a table column to sort between rules.
  Use `a` for alphabetic order, `n` for numbers and `t` for timestamps.
  Headings also accept `p` priority, `o` TODO order, `s` scheduled date,
  `d` deadline, `c` CREATED and `r` property. Uppercase reverses the
  order. Use a region to limit the sort or C-u for case-sensitive titles.

## Personal Workbench bindings

- In Terminal, `C-c c` copies and keeps the region active. The personal
  profile also keeps the region after `M-w`. The bundled default releases
  it. Use `C-c x` to cut, `C-c v` to paste and `C-c y` for recent copies.
  With a region active, either word cut removes that region in one edit.
- `C-/`, `C-_` and `C-x u` undo in this buffer. `C-M-_` redoes.
  `C-u 3 C-x u` undoes three edits. Use `M-x undo-redo` if the terminal
  cannot distinguish modifiers. Joint edits are undone together.
  `C-c , z` and `C-c , Z` use workspace order across all buffers.
- `C-x t p` and ⌘T create a project tab. `C-c w p` switches open projects.
  Use `C-; f` to toggle focus, `C-; b` for the sidebar and `C-; e` or
  `C-.` for actions. Use `C-c ;` in place of `C-;` in a basic terminal.
- Search registered bindings with `C-h B`, `C-c , h` or ⌘⇧K.
  When `stty erase` is `^H`, that byte remains Backspace. Control-h
  encoded as CSI-u still reaches help. See
  [Workbench](WORKBENCH.md) for optional commands and [the daily guide](DAILY.md)
  for recovery, multi-buffer editing and profile reload.

## Comparison and conflicts

| Command or prefix | Action |
| --- | --- |
| `M-x ediff-files` / `ediff-buffers` / `ediff-current-file` | [Compare files, buffers or a disk or SSH snapshot](DAILY.md#comparing-and-merging) |
| `n` / `p` / `a` / `b` in Ediff | Next / previous difference, copy A to B / B to A |
| `u` / `g` / `q` in Ediff | Restore hunk / rescan / close |
| `M-x ediff-merge-files-with-ancestor` | Merge A and B using a common ancestor |
| `C-c ^` in `smerge-mode` | `n` / `p` navigate, `u` / `l` / `b` keep upper / lower / base, `E` compare |

## Projects, Scheme and Org

| Keys | Action |
| --- | --- |
| `C-x p e` | Confirm and run a saved local Scheme, Racket or OCaml file |
| `C-c C-k` in Racket or OCaml | Run the saved file in a separate process |
| `C-c C-k` / `C-c C-t` / `C-c C-f` in [Dune](DAILY.md#dune) | Compile project / test project / format buffer |
| `C-c C-t` in Racket | Run `raco test` on the saved file |
| `C-c C-z` in Scheme, Racket or OCaml | [Open the local REPL](DAILY.md#inferior-interpreters) or return to source |
| `C-c C-l` in Scheme, Racket or OCaml | Load the saved file or enter the Racket module in that REPL |
| `C-c C-r` / `C-c C-d` | Send the region / form at point to that REPL |
| `C-c C-e` | Send the preceding Scheme or Racket expression, or the current OCaml phrase |
| `C-M-x` / `C-x C-e` in Racket or OCaml | Send the current / preceding form to the interpreter |
| `C-x p O` / `C-x p n` / `C-x p K` | Inspect output / visit the next diagnostic / stop the job |
| `C-c z z` | Open or resume this project's Chez REPL |
| `C-c z e` / `C-c z i` | Evaluate trusted Scheme and display / insert the result |
| `C-c z d` / `C-c z r` / `C-c z n` | Find the lexical binding / references / review a local rename |
| `C-c l s` / `C-c l r` / `C-c l k` | Start / restart / stop the current language server |
| `C-c l TAB` | Complete from buffers, snippets and a connected language server |
| `C-u C-c l TAB` / `C-u C-c l /` | Open the picker even for one result |
| `C-j p` / `C-j w` in completion | Preview / copy the replacement. Use `RET` to insert from the list |
| `C-c l /` / `C-c l .` / `C-c l n` | Server completion / definition / diagnostics |
| `M-/` | Complete a project name in code or cycle nearby word expansions in text and Org |
| `C-c l a` / `C-c l q` / `C-c l o` | Review code actions / quick fix / organize imports |
| `C-c l e` / `C-c l x` / `C-c l R` | Refactor / fix all / rename |
| `C-c l F` / `C-c l g` | Preview server formatting of the whole buffer / selection |
| `C-c l u` / `C-c l I` / `C-c l D` / `C-c l t` | References / implementation / declaration / type definition |
| `C-c l S` / `C-c l w` / `C-c l (` | Document / workspace symbols / signature help |
| `C-c l H` / `C-c l T` | Toggle LSP inlay hints / semantic tokens for this document |
| `C-c l c` / `C-c l C` / `C-c l y` / `C-c l Y` | Callers / callees / supertypes / subtypes |
| `C-c l L` | Inspect language server connections and events |
| `C-c l b` | Open a local executable in a debugger terminal |
| `C-c l B` / `F5` | Launch a local debug session / start or continue |
| `F9` / `F10` / `F11` / `S-F11` | Toggle breakpoint / step over / step in / step out |
| `C-x C-a C-b` / `C-t` / `C-d` | Set breakpoint (prefix for condition) / temporary / remove |
| `C-x C-a C-s` / `C-n` / `C-f` / `C-i` | Step in / over / out / by instruction |
| `C-x C-a C-r` / `C-u` / `C-c` / `q` | Continue / run to point / pause / terminate |
| `C-x C-a C-l` / `<` / `>` | Visit stop / caller / callee |
| `C-x C-a C-p` / `w` / `W` | Evaluate expression / add watch / inspect watches |
| `C-x C-a l` / `T` / `v` / `V` / `B` / `o` | Stack / threads / locals / scopes / breakpoints / output |
| `C-c l f` | Format the current buffer in the background |
| `C-c l G` | [Format selected C-family lines with clang-format](DAILY.md#format-selected-c-and-c-lines) |
| `C-x p p` / `C-x p f` | Switch project / find file |
| `C-g` during a local project file or directory scan | Cancel the scan and any pending Git query |
| `C-x p b` / `C-x p C-b` / `C-x p k` | Switch / list / close project buffers |
| `C-x p d` / `C-x p D` / `C-x p v` | Find directory / Dired at root / Git status |
| `C-x p g` / `C-x p r` / `M-s r` | Project regexp / query replace / literal search |
| `C-x p o` / `C-x p s` | M-x at root / project shell |
| `C-x p S` | Open an [SSH project](REMOTE.md) |
| `C-x p !` / `C-x p &` / `M-!` | Run at project root / background project job / run in buffer directory |
| `C-x p c` / `C-x p t` | Compile / test a local or native remote project |
| `C-x p B` | Select a running or recent local build by number, command or project |
| `C-c C-k` / `C-c C-t` / `C-c C-f` | In C and C++ buffers, compile / test / preview formatting |
| `C-x p O` / `C-x p K` / `C-x p l` | Build output / stop job / source diagnostics |
| `M-g n` / `M-g p` or `C-x p n` / `C-x p P` | Next / previous build or test diagnostic |
| `C-x p =` | Review local edits against a read-only SSH snapshot in Ediff |
| `C-x p R` | Verify or reload a remote file, with confirmation for unsaved changes |
| `C-x p W` | Save a new local copy and keep editing the SSH buffer |
| `C-x v d` / `C-x v =` / `C-x v D` | Git status / file patch / repository patch |
| `C-x v i` / `C-x v v` / `C-x v u` | Stage file / next action / restore HEAD in the buffer |
| `C-x v l` / `C-x v L` / `C-x v h` / `C-x v g` | File / repository / region history / annotate |
| `C-x v ~` / `C-x v s` / `C-x v r` | Inspect revision / create tag / check out tag or branch |
| `C-x v b c` / `C-x v b s` / `C-x v b l` / `C-x v b L` | Create / switch branch / file or repository history on another branch |
| `C-x v w w` / `C-x v m` | Visit file in another worktree / merge a local branch |
| `C-x v I` / `C-x v O` / `C-x v +` / `C-x v P` | Incoming / outgoing / fast-forward from upstream / push |
| `C-g` | Cancel the newest background request when back in the editor |
| `C-c a a` / `C-c a t` / `C-c a m` / `C-c a s` | [Agenda](ORG.md#agenda), open tasks, tags or search |
| `C-c a n` / `C-c a #` / `C-c a C-c` | Calendar with open tasks / stuck projects / custom agendas |
| `SPC` / `F` / `m` / `B` / `C-x u` in Agenda | Preview / follow / mark / bulk edit / undo an agenda edit |
| `C-x C-w` in Agenda | Export the current results |
| `C-c C-a` in Org | Manage attachments, follow `attachment:` links with `C-c C-o` |
| `C-c a o` / `C-c A` / `C-c a w` | Quick pickers for tasks, today or next seven days |
| `C-c [` / `C-c ]` | Include this Org file in the agenda / remove it |
| `C-c C-x C-i` / `C-c C-x C-o` / `C-c C-x C-j` | Start / stop / jump to a task clock |
| `C-c c` / `C-c a c` / `M-x org-capture` | Capture with templates. Use `C-c a c` for a selection. |
| `C-c o` / `C-c C-x t` | Quick TODO / capture a task for today. RET also accepts a quick title. |
| `C-c C-c` / `C-c C-k` / `C-c C-w` during capture | Finish and return / abort / refile an entry |
| `C-u C-c C-c` / `C-x n w` in a [capture](ORG.md#capture-and-refile) | Finish and jump to the entry / widen the current draft |
| `TAB` / `S-TAB` | Cycle an Org subtree / the whole outline, or move between table fields |
| M-RET / M-S-RET | Insert a heading or list item / a TODO or checkbox item |
| C-RET / C-S-RET | Insert a sibling heading / TODO after the entire subtree in Cocoa |
| C-c C-n / C-c C-p | Next / previous visible heading in Org or Outline |
| `C-c C-j` / `C-c %` / `C-c &` | Go to heading / remember position / jump back |
| `M-{` / `M-}` / `M-h` / `C-M-t` | Previous / next / mark / transpose Org elements |
| `C-c M-b` / `C-c M-f` | Previous / next block |
| `C-x n s` / `C-x n b` / `C-x n e` / `C-x n w` | Narrow to subtree / block / element / widen |
| C-c C-f / C-c C-b / C-c C-u | Next sibling / previous sibling / parent heading |
| `C-c C-c` / `C-c -` | Toggle a checkbox or align a table / insert a table separator |
| `C-c *` / `C-u C-c *` | Recalculate this table row / the whole table |
| `M-arrows` / `M-S-arrows` in a table | Move rows and columns / delete left or up, insert right or down |
| `C-c =` / `C-c '` in a table | Set a formula / edit all active formulas |
| `C-c ?` / `C-c }` / `C-c +` | Inspect a field / show coordinates / copy the column sum |
| `C-c C-x f` / `C-u C-c C-x f` | Insert or visit a footnote / open footnote actions |
| `C-c C-z` / `C-c C-x C-b` | Add a dated note / toggle a checkbox |
| `C-c C-x C-v` / `C-c C-x C-l` | Toggle Cocoa image previews / math previews |
| `C-c C-x C-t` / `C-c C-x \` | Toggle custom timestamps / Unicode entities |
| `RET` / `M-RET` in a table field | Move down in this column / split the field into the row below |
| `C-c C-t` / `C-c C-w` | Change task state / refile within this document |
| `C-u C-c C-w` / `W` in Agenda | Refile in another Org file |
| `C-c C-l` / `C-c C-o` | Insert / follow an Org link |
| `C-c C-e` | [Export](ORG.md#export) HTML, Markdown, text, LaTeX, Beamer or PDF, or publish a site with `P` |
| `C-c C-s` / `C-c C-d` / `C-c C-q` | Schedule / deadline / tags |
| `C-c C-x p` / `C-c C-x P` / `C-c C-x D` | Set a property / enter a name and value together / delete a property |
| `C-c C-x C-c` / `C-c C-x !` | [Column view](ORG.md#column-view) / set priority |
| `C-c $` / `C-c C-x C-s` / `C-c C-x C-a` | Archive at the Org location / same / use the configured method |
| `C-c C-x a` / `C-c C-x A` / `C-c C-x $` | Toggle archive tag / move to Archive sibling / archive by month |
| `C-c C-M-w` | Refile in reverse note order |
| `C-c C-x c` / `C-c C-x d` | Clone with time shift / insert a drawer |
| `C-c C-x M-w` / `C-c C-x C-w` / `C-c C-x C-y` | Copy, cut or paste a subtree or table rectangle |
| `C-c C-,` / `C-c C-x T` | Insert or wrap a block from a template |
| `C-c C-x 0` / `.` / `-` | Start stopwatch, insert elapsed time or add a timed list item |
| `C-c C-x ;` / `,` / `_` | Start a countdown, pause or continue, stop |
| `C-c /` / `C-c C-r` | Sparse tree / reveal context |
| `C-c C-x n` / `C-c C-x C` | Insert a sibling / child TODO |
| `C-c C-x u` / `C-c C-x j` | Move the subtree up / down |
| `M-up` / `M-down` on a list | Move the item, including its children |
| `M-left` / `M-right` on a list | Outdent / indent an item, add Shift for its children |
| `C-c -` / `C-c *` / `C-c C-*` | Cycle bullets or toggle items / toggle headings / make a list into a subtree |
| `C-c C-x C-r` | Select one radio checkbox among siblings |
| `C-c C-x l` / `C-c C-x r` | Promote / demote |
| `C-c '` in a source block | Edit in the block's language mode. Repeat to return, or use `C-c C-k` to abort |
| `C-c C-v e` / `C-c C-v s` / `C-c C-v b` | Execute a trusted block / subtree / document |
| `C-c C-v k` / `C-c C-v v` / `C-c C-v t` | Clear results / preview expansion / tangle files |

See [Org](ORG.md) and [source blocks](WORKBENCH.md#org-source-blocks)
before running code. See [remote files](DAILY.md#editing-an-ssh-file)
and [native workspaces](REMOTE.md) before saving over SSH. Cocoa defaults
to [Metal](METAL.md). Use `M-x renderer-status` to inspect the active
pane or `M-x metal-mode` to toggle the renderer.

## Scribble

Use these bindings in [Scribble mode](DAILY.md#scribble).

| Keys | Action |
|---|---|
| `C-c C-k` / `C-x p e` | Run the saved document and build HTML after confirmation |
| `TAB` | Cycle a heading, or indent a line or region |
| `C-M-\` / `RET` | Reindent a region / start an indented line |
| `S-TAB` / `C-c C-a` | Cycle the whole outline / reveal all text |
| `C-c C-n` / `C-c C-p` | Next / previous visible heading |
| `C-c C-f` / `C-c C-b` / `C-c C-u` | Next sibling / previous sibling / parent |
| `C-c @` | Select the current section and its subsections |
| `M-n` / `M-p` | Next / previous local section reference |
| `C-c C-o` / `M-,` | Follow a local section reference / return |
| `C-c C-s t` / `1` / `2` / `3` | Insert a title / section / subsection / subsubsection |
| `C-c C-s b` / `i` / `e` | Bold / italic / emphasis |
| `C-c C-s c` / `v` | Literal inline text / verbatim block |
| `C-c C-s r` / `R` / `s` | Racket expression / Racket block / section reference |

## Markdown and GFM

| Keys | Action |
| --- | --- |
| `RET` / `M-RET` | Continue a list or blockquote / split an item or start a list |
| `M-q` / `C-x f` | Reflow prose or a selection / set the fill column |
| `C-c C-c` / `C-c C-x C-b` | Toggle tasks on the current line or in the selection |
| `C-c \|` | Insert a table on a blank line or convert tab-separated rows |
| `C-c C-c` inside a table | Align columns to display width |
| `TAB` / `S-TAB` inside a table | Next / previous cell, skipping the delimiter row |
| `TAB` at a heading | Cycle the section between folded, children and expanded |
| `S-TAB` / `C-c C-a` | Cycle the whole outline / reveal all text |
| `RET` / `M-RET` inside a table | Move down a column / insert a row below |
| `C-c C-t r` / `k` | Insert / delete a body row |
| `C-c C-t c` / `d` | Insert a column before this one / delete a column |
| `C-c C-t` followed by an arrow | Move a row or column |
| `C-c C-t a` | Cycle default, left, center and right alignment |
| `C-c C-n` / `C-c C-p` | Next or previous visible heading |
| `C-c C-f` / `C-c C-b` / `C-c C-u` | Next sibling, previous sibling or parent |
| `C-c @` | Select the section including subheadings |
| `M-n` / `M-p` | Move to the next or previous link |
| `C-c C-o` / `M-,` | Follow a link / return to the previous position |
| `C-c C-j` | Jump between a reference and its definition |
| `M-x markdown-copy-link-at-point-as-kill` | Copy the link destination into the kill ring |
| `M-left` / `M-right` | Promote or demote a heading, move by words in prose |
| `M-S-left` / `M-S-right` | Shift the whole subtree, extend by words in prose |
| `C-c C-s 1` through `6` | Make the current line an ATX heading |
| `C-c C-s h` | Set the heading level from the numeric prefix (default 1) |
| `C-c C-s b` / `i` / `s` | Bold, italic or strikethrough |
| `C-c C-s c` / `C` | Inline code or a fenced block with an optional language |
| `C-c C-s l` / `I` | Link or image with the selection as its label |
| `C-c '` | Edit the current fenced block in its language mode |
| `C-x C-s` inside the block editor | Apply changes to Markdown and keep editing |
| `C-c '` or `C-c C-c` / `C-c C-k` | Finish the edit / discard changes since the last apply |

The task command adds checkboxes to ordinary items when there are no
tasks in the selection. A mixed selection of tasks is checked together.
Use `C-x u` once to undo the batch.

With no selection the inline commands put point between the delimiters.
Select text containing backticks and the editor picks a longer delimiter
for you. In a fenced block the language name is text only.

## Editing with the GNU prefix keys

| Key | Action |
| --- | --- |
| C-x 2 / C-c w 2 | Mirror this buffer below / use the next buffer on the first split |
| C-x s / C-u C-x s | Choose local files to save / save all |
| C-x SPC | Start rectangle selection, then move the other corner |
| C-x r k / M-w / y | After the prefix, cut, copy or yank a rectangle |
| C-x r o / d / c / t / N | Open, delete, clear, replace or number columns |
| C-x r SPC / j | Store a position in a one-character register or jump to it |
| C-x r s / r / i | Store a region, store a rectangle or insert register contents |
| C-x r n / + | Store a number from the prefix argument or increment it |
| C-x r w / f / B | Store window configuration, file or buffer, then use C-x r j |
| C-x r m / b / l | Set, visit or list named bookmarks |
| C-x ( / C-x ) / C-x e | Start, finish or play a keyboard macro |
| C-x z, then z | Repeat the last command or insertion, keeping the prefix count |
| F3 / F4 | Start or insert a counter / finish and run |
| C-x C-k r / n | Run on selected lines / name the macro for M-x |
| M-x insert-kbd-macro | Insert a named or recent recording as Scheme at point |
| C-x C-k TAB / C-c | Insert counter / set counter from a prefix |
| C-x C-k C-p / C-n | Rotate the macro ring |
| C-M-s / C-M-r / C-M-% | Forward, backward and query-replace regexp |
| M-s o | Show matching lines in *Occur* |
| M-s h r / M-s h l | Highlight matches of a regexp / entire matching lines |
| M-s h p / M-s h . | Highlight a phrase / the symbol at point |
| M-s h w / M-s h f | Write Hi Lock patterns as comments / read them back |
| M-s h u / C-u M-s h u | Remove a highlight / remove all Hi Lock patterns |
| C-M-f / b / k / t / SPC | Forward, backward, kill, transpose or mark expressions |
| C-M-n / p / d / u | Forward, backward, down or out of a list |
| C-M-a / e / h, C-x n d | Beginning, end, mark or narrow to a definition |
| C-M-q in Scheme, Racket or Dune | Reindent the enclosing expression |
| M-a / M-e / M-k | Previous sentence start, next end, kill to end |
| C-x C-t / M-^ | Transpose lines / join with previous line |
| M-q / C-x f / C-x . | Refill paragraph, set fill column or fill prefix |
| C-x a e | Expand an abbreviation |

Use ESC followed by the Control key in a basic terminal for Control-Meta
letters. Use M-x for a missing function key or a Control-Meta punctuation
key that your terminal cannot send. A macro records commands, typed text,
prefix arguments and supported prompt responses, including searches.
C-g aborts a recording. The macro ring and registers live in the current
session. To keep a macro, open your `init.scm`, run `M-x insert-kbd-macro`,
and enter a name for the last recording or a macro you already named.
Review [the generated definition](EXTENSIONS.md#keyboard-macros) before saving.
Local file bookmarks persist in the editor state directory unless state
is off. Use `bookmark-rename`, `bookmark-delete` and `list-registers` from M-x.

Buffer regexps use Emacs quoting. Try `\([a-z]+\)-\([0-9]+\)` with
`\2/\1` in `replace-regexp`. Use `\&` for the entire match and `\#` for
its zero-based index. A static PCRE2 build supports noncapturing groups.
The POSIX fallback treats them as ordinary groups. Syntax tables and
Elisp replacement expressions are outside this implementation. Project
search continues to accept POSIX extended regexps.

Use `multi-occur` for all open documents, or
`multi-occur-in-matching-buffers` to filter by buffer name. Move with
`n` and `p`, visit with RET or `o` in another window, refresh with `g`
or close with `q`. Press `e` and change just the line text. Leave the
prefixes and number of lines intact. C-c C-c applies the edits as one
undo group after checking each affected buffer. C-c C-k discards the
edits. Save the source buffers separately.

Select lines for `align-regexp`, `sort-lines`, `sort-fields`,
`sort-numeric-fields`, `reverse-region` or `delete-duplicate-lines`.
Use `keep-lines`, `flush-lines` or `how-many` to filter or count regexp
matches. `auto-fill-mode` and `abbrev-mode` act on typing. A profile can
supply the initial settings in Scheme.

```scheme
(set-default! 'fill-column 76)
(set-default! 'global-abbrev-table '(("btw" . "by the way")))
(mode-hook! 'text (lambda (path) (set-local! 'abbrev-mode #t)))
```
